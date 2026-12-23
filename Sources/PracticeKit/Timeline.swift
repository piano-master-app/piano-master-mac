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
    /// 颤音、波音、回音：谱上是一个音，实际要连着弹的几下，按先后排列。判定仍只看这一个音。
    public internal(set) var strokes: [PerfNote] = []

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

        // 2. 力度：每行谱表沿用最近一次标记；只标在一行时两手共用。sfz 这类只管当下这一个音，fp 是响一下马上轻
        let marks = score.measures.flatMap { m in m.dynamics.map { (tick: m.start + $0.tick, mark: $0) } }.stableSorted { $0.tick < $1.tick }
        let sudden = marks.filter { SUDDEN.keys.contains($0.mark.name) }, steady = marks.filter { !SUDDEN.keys.contains($0.mark.name) }
        let dyn = (steady.map { (tick: $0.tick, staff: $0.mark.staff, velocity: $0.mark.velocity) }
            + sudden.compactMap { m in SUDDEN[m.mark.name].flatMap { $0 }.map { (tick: m.tick + 1, staff: m.mark.staff, velocity: velocityOf($0)) } }).stableSorted { $0.tick < $1.tick }
        let hairpins = score.spans.filter { $0.kind == .crescendo || $0.kind == .diminuendo }.stableSorted { $0.start < $1.start }
        let together = Loudness(dyn.map { ($0.tick, $0.velocity) }, hairpins)
        let apart = (0..<max(0, score.staffCount)).map { st -> Loudness in
            let own = hairpins.filter { $0.staff == st }
            return Loudness(dyn.filter { $0.staff == st }.map { ($0.tick, $0.velocity) }, own.isEmpty ? hairpins : own)
        }
        func velocity(_ staff: Int, _ abs: Int) -> Int {
            let hit = sudden.filter { $0.tick == abs }
            if let own = hit.first(where: { $0.mark.staff == staff }) ?? (dyn.contains { $0.staff == staff } ? nil : hit.first) { return own.mark.velocity }
            return (dyn.contains { $0.tick <= abs && $0.staff == staff } ? apart[safe: staff] ?? together : together).at(abs)
        }

        // 3. 音符
        var notes: [PerfNote] = []
        var openTies: [Int: PerfNote] = [:], struck: [Int: PerfNote] = [:]
        var ornaments: [(note: PerfNote, kind: Artic, above: Int, below: Int, fingers: [Int])] = []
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
                    var carried = false
                    if n.tieStop, let tied = openTies.removeValue(forKey: key), tied.endTick == start {
                        tied.endTick = start + e.dur
                        tied.ids.append(n.id)
                        note = tied
                        carried = true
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
                    // 装饰记号管和弦里最高的音
                    if e.grace == nil, !carried, n.id == e.notes.first(where: { $0.midi == e.notes.map(\.midi).max() })?.id, let kind = Self.ORNAMENTS.first(where: e.artics.contains) {
                        ornaments.append((note, kind, neighbour(m, e, n, 1) + shift, neighbour(m, e, n, -1) + shift, n.fingers))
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

        for o in ornaments {
            // 后面紧跟着倚音（颤音的收尾）时，要在倚音之前停下
            let tail = notes.filter { $0.grace && $0.tick == o.note.endTick && $0.hand == o.note.hand }.map(\.startMs).min() ?? .greatestFiniteMagnitude
            o.note.strokes = strokes(o.note, o.kind, o.above, o.below, o.fingers, min(o.note.endMs, tail))
        }

        // 4. 步
        let steps = notes.filter { !$0.grace }.groupedSorted(by: { $0.tick }).enumerated().map { i, g in
            Step(index: i, tick: g.key, timeMs: msAt(g.key), measure: g.items[0].measure, notes: g.items.stableSorted { $0.midi < $1.midi })
        }

        // 5. 踏板与节拍
        var pedals: [PedalMark] = []
        var beats: [Beat] = []
        for pm in played {
            let m = pm.written
            for (down, up) in score.pedals.map({ ($0.start, $0.end) }) {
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

    /// 只管一个音的力度记号，以及之后停在什么力度；空表示回到原来的。
    private static let SUDDEN: [String: String?] = ["sf": nil, "sfz": nil, "fz": nil, "sffz": nil, "rf": nil, "rfz": nil, "fp": "p", "sfp": "p", "sfzp": "p", "sfpp": "pp"]
    private static let ORNAMENTS: [Artic] = [.trill, .shortTrill, .mordent, .turn]
    private static let TRILL_MS = 100.0
    private static let STEPS = Array("CDEFGAB"), SEMITONES = [0, 2, 4, 5, 7, 9, 11]

    /// 上方或下方相邻的音：先看记号自带的升降号，再看本小节里同一个音前面的升降，最后看调号。
    private static func neighbour(_ m: Measure, _ e: ScoreEvent, _ n: ScoreNote, _ side: Int) -> Int {
        let s = spell(n.midi, n.tpc), i = (STEPS.firstIndex(of: s.step) ?? 0) + side, k = floorMod(i, 7), octave = s.octave + floorDiv(i, 7)
        let written = m.events.filter { $0.staff == e.staff && $0.tick < e.tick }.stableSorted { $0.tick < $1.tick }.flatMap(\.notes)
            .map { spell($0.midi, $0.tpc) }.last { $0.step == STEPS[k] && $0.octave == octave }?.alter
        let alter = (side > 0 ? e.ornamentAlter : nil) ?? written ?? keyAlter(m.fifths, STEPS[k])
        return (octave + 1) * 12 + SEMITONES[k] + alter
    }

    /// 从主音开始：颤音主、上交替，最后停在主音；波音主、上（或下）、主；回音上、主、下、主。
    private static func strokes(_ n: PerfNote, _ kind: Artic, _ above: Int, _ below: Int, _ fingers: [Int], _ endMs: Double) -> [PerfNote] {
        let length = endMs - n.startMs
        if !(length >= 120) { return [] }
        let pitches: [Int], each: Double
        if kind == .trill {
            var count = max(3, truncated(length / TRILL_MS))
            if count % 2 == 0 { count -= 1 }
            pitches = (0..<count).map { $0 % 2 == 0 ? n.midi : above }
            each = length / Double(count)
        } else {
            pitches = kind == .turn ? [above, n.midi, below, n.midi] : kind == .mordent ? [n.midi, below, n.midi] : [n.midi, above, n.midi]
            each = min(GRACE_MS, length / Double(pitches.count + 1))
        }
        return pitches.enumerated().map { i, p in
            let s = PerfNote(index: n.index, midi: p.clamped(0, 127), hand: n.hand, tick: n.tick, endTick: n.endTick, velocity: p == n.midi ? n.velocity : max(n.velocity - 6, 1), grace: n.grace,
                             finger: fingers.count < 2 ? nil : String(fingers[safe: i] ?? fingers[i % 2]), measure: n.measure, ids: n.ids)
            s.startMs = n.startMs + Double(i) * each
            s.endMs = i == pitches.count - 1 ? endMs : s.startMs + each
            return s
        }
    }
}

/// 力度随位置的变化：两个记号之间不变；渐强渐弱里匀速变化，结束后停在新的力度上，直到下一个记号。
struct Loudness {
    private struct Piece { let start: Int, end: Int, from: Int, to: Int }
    private var pieces: [Piece] = []
    private static let DEFAULT = 76, STEP = 16

    init(_ marks: [(tick: Int, velocity: Int)], _ hairpins: [Span]) {
        var level = Self.DEFAULT
        let items = marks.map { (tick: $0.tick, order: 0, velocity: $0.velocity, pin: Span?.none) } + hairpins.map { (tick: $0.start, order: 1, velocity: 0, pin: $0) }
        for i in items.stableSorted(by: { ($0.tick, $0.order) < ($1.tick, $1.order) }) {
            guard let pin = i.pin else { level = i.velocity; pieces.append(Piece(start: i.tick, end: i.tick, from: level, to: level)); continue }
            let up = pin.kind == .crescendo, before = level
            // 线尾写着新的力度就变到那里，没写就变一级
            let mark = marks.first { $0.tick >= pin.end - TPQ / 2 && $0.tick <= pin.end + TPQ }?.velocity
            level = mark.flatMap { (up ? $0 > before : $0 < before) ? $0 : nil } ?? (before + (up ? Self.STEP : -Self.STEP)).clamped(32, 112)
            pieces.append(Piece(start: i.tick, end: pin.end, from: before, to: level))
        }
    }

    func at(_ t: Int) -> Int {
        guard let p = pieces.last(where: { $0.start <= t }) else { return Self.DEFAULT }
        return t >= p.end ? p.to : p.from + (p.to - p.from) * (t - p.start) / (p.end - p.start)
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
