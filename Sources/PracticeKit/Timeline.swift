import Foundation

// 对应安卓端 score/Timeline.kt。改动时两边一起改。

public enum Hand: String, Codable, CaseIterable, Hashable { case right = "RIGHT", left = "LEFT" }

/// 实际要弹的一个音。延音线连接的几个音符已合并成一个。时间单位为毫秒，按曲谱原速。
public final class PerfNote {
    public let index: Int, midi: Int, hand: Hand, tick: Int
    public internal(set) var endTick: Int
    public let velocity: Int, grace: Bool
    public internal(set) var finger: String?
    public let measure: Int
    /// 对应曲谱上的音符 id，延音线、两个声部同写一个音时会有多个。
    public internal(set) var ids: [String]
    public internal(set) var startMs = 0.0
    public internal(set) var endMs = 0.0
    /// 推荐的手指，由 Fingering 填入；曲谱已有标注时以标注为准。
    public var suggested: Int?
    public var shownFinger: String? { finger ?? suggested.map(String.init) }

    init(index: Int, midi: Int, hand: Hand, tick: Int, endTick: Int, velocity: Int, grace: Bool, finger: String?, measure: Int, ids: [String]) {
        self.index = index; self.midi = midi; self.hand = hand; self.tick = tick; self.endTick = endTick
        self.velocity = velocity; self.grace = grace; self.finger = finger; self.measure = measure; self.ids = ids
    }
}

/// 同一时刻要弹下的一组音。
public struct Step { public let index: Int, tick: Int, timeMs: Double, measure: Int, notes: [PerfNote] }

/// 演奏顺序中的一个小节（反复时同一小节会出现多次）。
public struct PlayedMeasure {
    public let index: Int, written: Measure, startTick: Int, startMs: Double, endMs: Double
    public var endTick: Int { startTick + written.length }
}

public struct PedalMark { public let timeMs: Double, down: Bool }
public struct Beat { public let timeMs: Double, downbeat: Bool }

public final class Timeline {
    public let measures: [PlayedMeasure], notes: [PerfNote], steps: [Step], pedals: [PedalMark], beats: [Beat]
    init(measures: [PlayedMeasure], notes: [PerfNote], steps: [Step], pedals: [PedalMark], beats: [Beat]) {
        self.measures = measures; self.notes = notes; self.steps = steps; self.pedals = pedals; self.beats = beats
    }

    public var durationMs: Double { measures.last?.endMs ?? 0 }

    /// 某时刻所在的步序号；在第一步之前返回 -1。
    public func stepAt(_ ms: Double) -> Int {
        var lo = 0, hi = steps.count - 1, ans = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if steps[mid].timeMs <= ms { ans = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return ans
    }

    private static let DEFAULT_QPM = 100.0
    private static let GRACE_MS = 90.0

    public static func of(_ score: SheetMusic) -> Timeline {
        let order = RepeatExpander.expand(score.measures)
        let tempos = score.measures.flatMap { m in m.tempos.map { (tick: m.start + $0.tick, qpm: $0.qpm) } }.stableSorted { $0.tick < $1.tick }

        // 1. 小节位置与速度
        struct Segment { let startTick: Int, startMs: Double, msPerTick: Double }
        var segments: [Segment] = []
        var played: [PlayedMeasure] = []
        var tick = 0
        var ms = 0.0
        for wi in order {
            let m = score.measures[wi]
            var qpm = tempos.last { $0.tick <= m.start }?.qpm ?? tempos.first?.qpm ?? DEFAULT_QPM
            let startMs = ms
            var pos = 0
            for (t, q) in tempos.filter({ $0.tick > m.start && $0.tick < m.end }) + [(m.end, qpm)] {
                let rel = t - m.start
                let mpt = 60000.0 / qpm / Double(TPQ)
                segments.append(Segment(startTick: tick + pos, startMs: ms, msPerTick: mpt))
                ms += Double(rel - pos) * mpt
                pos = rel
                qpm = q
            }
            played.append(PlayedMeasure(index: played.count, written: m, startTick: tick, startMs: startMs, endMs: ms))
            tick += m.length
        }
        func msAt(_ t: Int) -> Double {
            if segments.isEmpty { return 0 }
            var lo = 0, hi = segments.count - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if segments[mid].startTick <= t { lo = mid } else { hi = mid - 1 }
            }
            let s = segments[lo]
            return s.startMs + Double(t - s.startTick) * s.msPerTick
        }

        // 2. 力度：每行谱表沿用最近一次标记；只标在一行时两手共用
        let dyn = score.measures.flatMap { m in m.dynamics.map { (tick: m.start + $0.tick, staff: $0.staff, velocity: $0.velocity) } }.stableSorted { $0.tick < $1.tick }
        func velocity(_ staff: Int, _ abs: Int) -> Int {
            let own = dyn.last { $0.tick <= abs && $0.staff == staff }
            let any = dyn.last { $0.tick <= abs }
            return own?.velocity ?? any?.velocity ?? 76
        }

        // 3. 音符
        var notes: [PerfNote] = []
        var openTies: [Int: PerfNote] = [:], struck: [Int: PerfNote] = [:]
        for pm in played {
            let m = pm.written
            for e in m.events.filter({ !$0.isRest }).stableSorted(by: { $0.tick < $1.tick }) {
                let start = pm.startTick + e.tick
                let shift = score.ottavaShift(staff: e.staff, at: m.start + e.tick)
                let accent = e.artics.contains(.accent) || e.artics.contains(.marcato) ? 16 : 0
                let length = e.grace != nil ? TPQ / 8
                    : e.artics.contains(.staccatissimo) ? e.dur / 3
                    : e.artics.contains(.staccato) ? e.dur / 2
                    : e.dur
                for n in e.notes {
                    if n.silent { continue }
                    let midi = n.midi + shift
                    let key = midi * 64 + e.staff
                    let note: PerfNote
                    if n.tieStop, let tied = openTies.removeValue(forKey: key), tied.endTick == start {
                        tied.endTick = start + e.dur
                        tied.ids.append(n.id)
                        note = tied
                    } else if e.grace == nil, let same = struck[key], same.tick == start {
                        // 两个声部同时写了同一个音，实际只按一次键，按住的时间以长的为准
                        same.endTick = max(same.endTick, start + length)
                        same.finger = same.finger ?? n.finger
                        same.ids.append(n.id)
                        note = same
                    } else {
                        note = PerfNote(
                            index: notes.count, midi: midi.clamped(0, 127), hand: e.staff == 0 ? .right : .left, tick: start, endTick: start + length,
                            velocity: (velocity(e.staff, m.start + e.tick) + accent).clamped(1, 127),
                            grace: e.grace != nil, finger: n.finger, measure: pm.index, ids: [n.id])
                        notes.append(note)
                        if e.grace == nil { struck[key] = note }
                    }
                    if n.tieStart {
                        note.endTick = max(note.endTick, start + e.dur)
                        openTies[key] = note
                    }
                }
            }
        }
        for n in notes {
            n.startMs = msAt(n.tick)
            n.endMs = msAt(n.endTick)
        }
        // 倚音排在主音之前，不占用主音的时间
        for group in notes.filter({ $0.grace }).grouped(by: { [$0.tick, $0.hand == .right ? 0 : 1] }) {
            for (i, n) in group.items.enumerated() {
                n.startMs = max(n.startMs - Double(group.items.count - i) * GRACE_MS, 0)
                n.endMs = n.startMs + GRACE_MS
            }
        }

        // 4. 步
        let steps = notes.filter { !$0.grace }.groupedSorted(by: { $0.tick }).enumerated().map { i, g in
            Step(index: i, tick: g.key, timeMs: msAt(g.key), measure: g.items[0].measure, notes: g.items.stableSorted { $0.midi < $1.midi })
        }

        // 5. 踏板与节拍
        var pedals: [PedalMark] = []
        // 换踩踏板时前后两段常有重叠，前一段在后一段踩下时就结束，否则会把新踩的踏板松开
        let marks = score.spans.filter { $0.kind == .pedal }.stableSorted { $0.start < $1.start }
        let feet = marks.enumerated().map { i, s in
            (down: s.start, up: min(s.end, marks[safe: i + 1].flatMap { $0.start > s.start ? $0.start : nil } ?? s.end))
        }
        var beats: [Beat] = []
        for pm in played {
            let m = pm.written
            for (down, up) in feet {
                if up > m.start && up <= m.end { pedals.append(PedalMark(timeMs: msAt(pm.startTick + up - m.start) - 1, down: false)) }
                if down >= m.start && down < m.end { pedals.append(PedalMark(timeMs: msAt(pm.startTick + down - m.start), down: true)) }
            }
            // 弱起小节的拍点从小节末尾往回数
            let beat = max(1, m.beatTicks)
            var t = m.length < m.nominal && m.number == 0 ? m.length % beat : 0
            while t < m.length {
                beats.append(Beat(timeMs: msAt(pm.startTick + t), downbeat: t == 0 && m.length >= m.nominal))
                t += beat
            }
        }
        return Timeline(measures: played, notes: notes, steps: steps, pedals: pedals.stableSorted { $0.timeMs < $1.timeMs }, beats: beats)
    }
}

/// 把反复、房子、D.C. / D.S. / Coda 展开成实际演奏的小节顺序。
public enum RepeatExpander {
    public static func expand(_ ms: [Measure]) -> [Int] {
        var out: [Int] = []
        let limit = ms.count * 12 + 64
        var i = 0, start = 0, pass = 1
        var jumped: Jump?

        func groupMax(_ at: Int) -> Int {
            var a = at, b = at
            while a > 0 && !ms[a - 1].endings.isEmpty { a -= 1 }
            while b < ms.count - 1 && !ms[b + 1].endings.isEmpty { b += 1 }
            return (a...b).map { ms[$0].endings.max()! }.max()!
        }

        while i < ms.count && out.count < limit {
            let m = ms[i]
            if m.startRepeat && i != start { start = i; pass = 1 }
            if m.endings.isEmpty && i > 0 && !ms[i - 1].endings.isEmpty && pass > 1 && i != start { start = i; pass = 1 }
            let onlyLast = jumped != nil && !jumped!.playRepeats
            if !m.endings.isEmpty {
                let play = onlyLast ? m.endings.contains(groupMax(i)) : m.endings.contains(pass)
                if !play { i += 1; continue }
            }
            out.append(i)

            if let j = jumped {
                if j.until == .fine && m.fine { break }
                if j.until == .coda && m.toCoda {
                    guard let coda = ms.firstIndex(where: { $0.coda }) else { break }
                    // 尾声里若还留着同一个跳转记号，不再执行
                    i = coda
                    while i < ms.count && out.count < limit { out.append(i); i += 1 }
                    break
                }
            }
            if m.endRepeat > 0 && !onlyLast {
                if pass < m.endRepeat { pass += 1; i = start; continue }
                if m.endings.isEmpty { pass = 1; start = i + 1 }
            }
            if let j = m.jump, jumped == nil {
                jumped = j
                i = j.toSegno ? ms.firstIndex { $0.segno } ?? 0 : 0
                start = i; pass = 1
                continue
            }
            i += 1
        }
        return out
    }
}
