import XCTest
@testable import PracticeKit

let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

func readJSON(_ path: String) throws -> Any { try JSONSerialization.jsonObject(with: Data(contentsOf: repo.appendingPathComponent(path))) }

/// 逐项比较安卓端导出的结果和这里算出的结果，返回第一处不同；完全一致时返回空。数字容差 1e-6。
func difference(_ expected: Any?, _ actual: Any?, _ path: String = "") -> String? {
    let e = expected is NSNull ? nil : expected, a = actual is NSNull ? nil : actual
    switch (e, a) {
    case (nil, nil): return nil
    case (let e as [Any?], let a as [Any?]):
        for (i, (x, y)) in zip(e, a).enumerated() { if let d = difference(x, y, "\(path)[\(i)]") { return d } }
        return e.count == a.count ? nil : "\(path) 个数不同：应为 \(e.count)，实为 \(a.count)"
    case (let e as [String: Any?], let a as [String: Any?]):
        for k in Set(e.keys).union(a.keys).sorted() { if let d = difference(e[k] ?? nil, a[k] ?? nil, "\(path).\(k)") { return d } }
        return nil
    case (let e as String, let a as String): return Array(e.utf16) == Array(a.utf16) ? nil : "\(path) 应为“\(e)”，实为“\(a)”"
    case (let e as NSNumber, let a as NSNumber): return abs(e.doubleValue - a.doubleValue) <= 1e-6 ? nil : "\(path) 应为 \(e)，实为 \(a)"
    default: return "\(path) 应为 \(String(describing: e))，实为 \(String(describing: a))"
    }
}

func check(_ name: String, _ expected: Any?, _ actual: Any?, file: StaticString = #filePath, line: UInt = #line) {
    if let d = difference(expected, actual) { XCTFail("差异 \(name)\(d)", file: file, line: line) }
}

/// 长文字的不同之处只显示附近一小段。
func checkText(_ name: String, _ expected: String, _ actual: String, file: StaticString = #filePath, line: UInt = #line) {
    let e = Array(expected.unicodeScalars), a = Array(actual.unicodeScalars)
    if e == a { return }
    let i = zip(e, a).prefix { $0 == $1 }.count
    func near(_ s: [Unicode.Scalar]) -> String { var v = String.UnicodeScalarView(); v.append(contentsOf: s[max(0, i - 60)..<min(s.count, i + 60)]); return String(v) }
    XCTFail("差异 \(name) 第 \(i) 个字起不同\n应为 …\(near(e))…\n实为 …\(near(a))…", file: file, line: line)
}

// ---- 与安卓端 DesktopExportTest 相同的写法，把结果摆成 JSON ----

private func flag(_ b: Bool) -> Int { b ? 1 : 0 }
private func pair(_ r: ClosedRange<Int>) -> [Any?] { [r.lowerBound, r.upperBound] }
private func hands(_ h: Set<Hand>) -> [String] { Hand.allCases.filter(h.contains).map(\.rawValue) }
/// Swift 枚举值 → 安卓端枚举名。
func kotlinName(_ v: Any) -> String { let s = "\(v)"; return s == "shortTrill" ? "SHORT_TRILL" : s.uppercased() }

func dump(_ t: Timeline) -> [String: Any?] {
    [
        "notes": t.notes.map { n -> [Any?] in
            [n.midi, n.hand == .right ? 0 : 1, n.tick, n.endTick, n.startMs, n.endMs, n.velocity, flag(n.grace), n.finger, n.measure, n.ids, n.strokes.map { [$0.midi, $0.startMs, $0.endMs, $0.velocity, $0.finger] as [Any?] }]
        },
        "steps": t.steps.map { [$0.tick, $0.timeMs, $0.measure, $0.notes.map(\.index)] as [Any?] },
        "measures": t.measures.map { [$0.written.index, $0.startTick, $0.startMs, $0.endMs] as [Any?] },
        "pedals": t.pedals.map { [$0.timeMs, flag($0.down)] as [Any?] },
        "beats": t.beats.map { [$0.timeMs, flag($0.downbeat)] as [Any?] },
    ]
}

func dumpFingers(_ t: Timeline) -> [String: Any?] {
    let marked = Fingering.recommend(t), free = Fingering.recommend(t, useMarked: false)
    return [
        "marked": t.notes.map { String(marked[$0.index] ?? 0) }.joined(), "free": t.notes.map { String(free[$0.index] ?? 0) }.joined(),
        "key": Fingering.keyPoints(t, marked).sorted(),
    ]
}

/// expected 里带着要核对的“已完成台阶”，照着算 next 和 progress。
func dumpPath(_ s: SheetMusic, _ t: Timeline, _ expected: Any?) -> [String: Any?] {
    let l = LearningPath.of(s, t)
    func stage(_ x: Stage) -> [Any?] { [x.id, x.kind.rawValue, x.title, x.mode.rawValue, hands(x.hands), pair(x.measures), x.speed, x.passPercent] }
    let done = ((expected as? [String: Any])?["done"] as? [[Any]] ?? []).map { $0[0] as! [String] }
    return [
        "sections": l.sections.map { [pair($0.measures), $0.sameAs, $0.stages.map(stage)] as [Any?] }, "whole": l.whole.map(stage),
        "done": done.map { d in [d, l.next(Set(d))?.id, l.progress(Set(d))] as [Any?] },
    ]
}

func dump(_ s: SheetMusic) -> [String: Any?] {
    let measures = s.measures.map { m -> [String: Any?] in
        let jump: [Any?]? = m.jump.map { [$0.text, flag($0.toSegno), kotlinName($0.until), flag($0.playRepeats)] }
        let events = m.events.map { e -> [Any?] in
            let notes = e.notes.map { n -> [Any?] in [n.id, n.midi, n.tpc, n.accidental, flag(n.tieStart), flag(n.tieStop), n.finger, flag(n.silent), n.fingers] }
            let head: [Any?] = [e.id, e.staff, e.voice, e.measure, e.tick, e.dur, e.type.rawValue, e.dots, e.grace.map { kotlinName($0) }, e.tuplets.map { [$0.actual, $0.normal] }]
            let tail: [Any?] = [kotlinName(e.beamMode), e.beamGroup, e.stemUp, Artic.allCases.filter(e.artics.contains).map { kotlinName($0) }, e.staffMove, flag(e.arpeggio), flag(e.wholeMeasure), e.lyrics]
            return head + tail + [e.tremolo.map { [kotlinName($0.kind), $0.marks] as [Any?] }, notes, e.ornamentAlter]
        }
        let head: [Any?] = [m.index, m.start, m.length, m.beats, m.beatType, m.fifths, m.number, flag(m.startRepeat), m.endRepeat, m.endings.sorted()]
        return [
            "head": head + [flag(m.segno), flag(m.coda), flag(m.toCoda), flag(m.fine), flag(m.doubleBar), flag(m.irregular), jump] as [Any?],
            "clefs": m.clefs.map { [$0.staff, $0.tick, kotlinName($0.clef)] as [Any?] }, "tempos": m.tempos.map { [$0.tick, $0.qpm, $0.text] as [Any?] },
            "dynamics": m.dynamics.map { [$0.staff, $0.tick, $0.name, $0.velocity] as [Any?] }, "harmonies": m.harmonies.map { [$0.staff, $0.tick, $0.rootTpc, $0.bassTpc, $0.kind] as [Any?] },
            "texts": m.texts.map { [$0.staff, $0.tick, $0.text] as [Any?] }, "events": events,
        ]
    }
    return [
        "title": s.title, "composer": s.composer, "staffCount": s.staffCount, "clefs": s.initialClefs.map { kotlinName($0) }, "parts": s.partNames, "part": s.partIndex, "noteCount": s.noteCount,
        "spans": s.spans.map { [kotlinName($0.kind), $0.staff, $0.start, $0.end, $0.octaves] as [Any?] }, "slurs": s.slurs.map { [$0.startEvent, $0.endEvent] }, "measures": measures,
    ]
}

/// 同一个音上的几个装饰记号在安卓端先后不固定，比较前先排好。
func steady(_ xml: String) -> String {
    var out = xml
    for tag in ["ornaments", "articulations"] {
        let parts = out.components(separatedBy: "<\(tag)>")
        out = parts[0] + parts.dropFirst().map { p -> String in
            let end = p.range(of: "</\(tag)>")!
            // 在每个“>”和后面的“<”（不是结束标记）之间断开
            var items: [String] = [], cur = ""
            let body = Array(p[..<end.lowerBound])
            for (i, c) in body.enumerated() {
                cur.append(c)
                if c == ">", i + 1 < body.count, body[i + 1] == "<", i + 2 < body.count, body[i + 2] != "/" { items.append(cur); cur = "" }
            }
            items.append(cur)
            return "<\(tag)>" + items.sorted().joined() + p[end.lowerBound...]
        }.joined()
    }
    return out
}

/// 推荐指法按音符 id 写进曲谱。
func withFingers(_ s: SheetMusic, _ t: Timeline) -> String {
    let f = Fingering.recommend(t)
    var byID: [String: Int] = [:]
    // 反复时同一个音会有几个推荐，取最后一个
    for (i, v) in f.sorted(by: { $0.key < $1.key }) where t.notes[i].finger == nil { byID[t.notes[i].ids[0]] = v }
    return s.engravingXML(fingers: byID)
}

/// 演奏内容是否相同：每一步的位置和音高，每个音的长短、轻重和用哪只手，还有踏板。
func samePlaying(_ a: Timeline, _ b: Timeline) -> String? {
    func row(_ t: Timeline) -> [Any?] {
        let notes = t.notes.map { n -> [Any?] in [n.tick, n.midi, n.ids, n.endTick, n.startMs, n.endMs, n.grace ? 1 : 0, n.hand.rawValue, n.velocity] }
        return [t.measures.map(\.written.index), t.steps.map { [$0.tick, $0.timeMs, $0.notes.map(\.midi)] as [Any?] }, notes, t.pedals.map { [$0.timeMs, $0.down ? 1 : 0] as [Any?] }]
    }
    return difference(row(a), row(b))
}
