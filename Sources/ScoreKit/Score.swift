import Foundation

/// 一份曲谱。MusicXML 文档本身就是数据，界面上的每次修改都直接改它，没动过的内容原样保留。
public final class Score {
    public enum Failure: LocalizedError {
        case unreadable
        public var errorDescription: String? { "读不懂这份曲谱" }
    }

    public struct Pitch: Equatable {
        public var step: Int  // 0 = C … 6 = B
        public var alter: Int
        public var octave: Int
        public init(step: Int, alter: Int, octave: Int) { self.step = step; self.alter = alter; self.octave = octave }

        public static let letters = ["C", "D", "E", "F", "G", "A", "B"]
        public var diatonic: Int { octave * 7 + step }
        public var midi: Int { (octave + 1) * 12 + [0, 2, 4, 5, 7, 9, 11][step] + alter }
        public var name: String { Self.letters[step] + (alter > 0 ? String(repeating: "♯", count: alter) : String(repeating: "♭", count: -alter)) + "\(octave)" }
    }

    public struct Note: Equatable {
        public var id: String
        public var measure: Int
        public var staff: Int
        public var voice: String
        public var onset: Double  // 在小节里的位置，以四分音符为 1
        public var beats: Double
        public var pitch: Pitch?  // 休止符为 nil
        public var type: String
        public var dots: Int
        public var isChordMember: Bool
        public var isGrace: Bool
        public var finger: Int?
        public var tiedToNext: Bool
        public var tiedFromPrevious: Bool
    }

    public struct Measure: Equatable {
        public var number: String
        public var expected: Double  // 按拍号应有的长度
        public var actual: [Int: Double]  // 谱表 → 实际长度
        public var fifths: Int
        public var beats: Int
        public var beatType: Int
        public var repeatStart: Bool
        public var repeatEnd: Bool
    }

    public private(set) var notes: [Note] = []
    public private(set) var measures: [Measure] = []
    let document: XMLDocument
    private var elements: [String: XMLElement] = [:]
    private var position: [String: Int] = [:]

    public init(xml: Data) throws {
        // 不加载外部实体：曲谱可能来自别人
        guard let d = try? XMLDocument(data: xml, options: [.nodeLoadExternalEntitiesNever, .nodePreserveCDATA]),
              d.rootElement()?.name == "score-partwise" else { throw Failure.unreadable }
        document = d
        normalizeDivisions()
        rebuild()
    }

    public func data() -> Data {
        document.version = "1.0"
        document.characterEncoding = "UTF-8"
        return document.xmlData(options: [.nodePrettyPrint, .nodeCompactEmptyElement])
    }

    var root: XMLElement { document.rootElement()! }
    var parts: [XMLElement] { root.elements(forName: "part") }
    var bars: [XMLElement] { parts.first?.elements(forName: "measure") ?? [] }

    public func note(_ id: String) -> Note? { position[id].map { notes[$0] } }
    public func index(of id: String) -> Int? { position[id] }
    func element(_ id: String) -> XMLElement? { elements[id] }

    /// 让每拍的份数能被 24 整除，这样改成十六分音符、附点或三连音时时值都是整数。
    private func normalizeDivisions() {
        for part in parts {
            var scale = 1
            for bar in part.elements(forName: "measure") {
                for e in bar.parts {
                    if e.name == "attributes", let d = e.int("divisions"), d > 0 {
                        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
                        scale = 24 / gcd(24, d)
                        e.child("divisions")?.stringValue = "\(d * scale)"
                    } else if scale > 1, let d = e.child("duration"), let v = Double(d.stringValue ?? "") {
                        d.stringValue = "\(Int((v * Double(scale)).rounded()))"
                    }
                }
            }
        }
    }

    /// 从文档重新整理出音符和小节。每次修改后调用。
    func rebuild() {
        notes = []; measures = []; elements = [:]; position = [:]
        var used = Set<String>(), counter = 0
        for part in parts { for bar in part.elements(forName: "measure") { for n in bar.elements(forName: "note") { if let id = n.value("id") { used.insert(id) } } } }
        for part in parts {
            var divisions = 24.0, fifths = 0, beats = 4, beatType = 4
            for (index, bar) in part.elements(forName: "measure").enumerated() {
                var now = 0.0, last = 0.0, reach: [Int: Double] = [:], rows: [String: Set<Int>] = [:], begins = false, ends = false
                for e in bar.parts {
                    switch e.name {
                    case "attributes":
                        if let d = e.int("divisions"), d > 0 { divisions = Double(d) }
                        fifths = e.child("key")?.int("fifths") ?? fifths
                        if let t = e.child("time") { beats = t.int("beats") ?? beats; beatType = max(t.int("beat-type") ?? beatType, 1) }
                    case "backup": now -= Double(e.int("duration") ?? 0) / divisions
                    case "forward": now += Double(e.int("duration") ?? 0) / divisions
                    case "barline":
                        for r in e.elements(forName: "repeat") { if r.value("direction") == "forward" { begins = true } else { ends = true } }
                    case "note":
                        var id = e.value("id") ?? ""
                        if id.isEmpty || elements[id] != nil {
                            repeat { id = "n\(counter)"; counter += 1 } while used.contains(id)
                            used.insert(id); e.set("id", id)
                        }
                        let chord = e.has("chord"), grace = e.has("grace"), length = grace ? 0 : Double(e.int("duration") ?? 0) / divisions
                        let staff = e.int("staff") ?? 1
                        var pitch: Pitch?
                        if let p = e.child("pitch") {
                            pitch = Pitch(step: Pitch.letters.firstIndex(of: p.text("step") ?? "C") ?? 0, alter: p.int("alter") ?? 0, octave: p.int("octave") ?? 4)
                        }
                        let ties = e.elements(forName: "tie").compactMap { $0.value("type") }
                        let finger = e.elements(forName: "notations").lazy.flatMap { $0.elements(forName: "technical") }.compactMap { $0.int("fingering") }.first
                        position[id] = notes.count; elements[id] = e
                        notes.append(Note(id: id, measure: index, staff: staff, voice: e.text("voice") ?? "1", onset: chord ? last : now, beats: length, pitch: pitch,
                                          type: e.text("type") ?? "", dots: e.elements(forName: "dot").count, isChordMember: chord, isGrace: grace,
                                          finger: finger, tiedToNext: ties.contains("start"), tiedFromPrevious: ties.contains("stop")))
                        if !chord { last = now; now += length }
                        reach[staff] = max(reach[staff] ?? 0, now)
                        rows[e.text("voice") ?? "1", default: []].insert(staff)
                    default: break
                    }
                }
                // 一个声部跨两行谱来回写时，两行合起来才是完整的长度
                for r in rows.values where r.count > 1 { let whole = r.compactMap { reach[$0] }.max() ?? 0; for s in r { reach[s] = whole } }
                if part === parts.first {
                    measures.append(Measure(number: bar.value("number") ?? "\(index + 1)", expected: Double(beats) * 4 / Double(beatType), actual: reach,
                                            fifths: fifths, beats: beats, beatType: beatType, repeatStart: begins, repeatEnd: ends))
                }
            }
        }
    }

    // MARK: 曲名等

    public var title: String {
        get { root.child("work")?.text("work-title") ?? root.text("movement-title") ?? "" }
        set {
            let work = root.child("work") ?? root.place(.make("work"), order: Order.root)
            work.put("work-title", newValue, order: ["work-number", "work-title", "opus"])
        }
    }

    public var composer: String {
        get { root.child("identification")?.elements(forName: "creator").first { $0.value("type") == "composer" }?.stringValue ?? "" }
        set {
            let info = root.child("identification") ?? root.place(.make("identification"), order: Order.root)
            for c in info.elements(forName: "creator") where c.value("type") == "composer" { c.detach() }
            if !newValue.isEmpty { info.insertChild(XMLElement.make("creator", newValue, ["type": "composer"]), at: 0) }
        }
    }

    /// 开头的速度：文字（如 Allegretto）和每分钟四分音符数。
    public var tempo: (words: String, bpm: Int?) {
        get {
            for d in bars.first?.elements(forName: "direction") ?? [] {
                guard let bpm = d.child("sound")?.value("tempo").flatMap(Double.init) else { continue }
                return (d.elements(forName: "direction-type").compactMap { $0.text("words") }.first ?? "", Int(bpm.rounded()))
            }
            return ("", nil)
        }
        set {
            guard let bar = bars.first else { return }
            for d in bar.elements(forName: "direction") where d.child("sound")?.value("tempo") != nil { d.detach() }
            guard !newValue.words.isEmpty || newValue.bpm != nil else { return }
            let d = XMLElement.make("direction", nil, ["placement": "above"])
            if !newValue.words.isEmpty {
                let type = XMLElement.make("direction-type")
                type.addChild(XMLElement.make("words", newValue.words, ["font-weight": "bold"])); d.addChild(type)
            }
            let bpm = newValue.bpm ?? 90
            if newValue.words.isEmpty {
                let type = XMLElement.make("direction-type"), m = XMLElement.make("metronome")
                m.addChild(XMLElement.make("beat-unit", "quarter")); m.addChild(XMLElement.make("per-minute", "\(bpm)")); type.addChild(m); d.addChild(type)
            }
            d.addChild(XMLElement.make("staff", "1"))
            d.addChild(XMLElement.make("sound", nil, ["tempo": "\(bpm)"]))
            let at = (bar.children ?? []).firstIndex { $0.name == "note" || $0.name == "direction" } ?? bar.childCount
            bar.insertChild(d, at: at)
        }
    }

    /// 在某个音前面加一段文字（dolce、legato 之类）。
    public func addWords(_ text: String, before id: String, below: Bool) {
        guard let e = element(id), let bar = e.parent as? XMLElement else { return }
        let d = XMLElement.make("direction", nil, ["placement": below ? "below" : "above"]), type = XMLElement.make("direction-type")
        type.addChild(XMLElement.make("words", text, ["font-style": "italic"])); d.addChild(type)
        d.addChild(XMLElement.make("staff", e.text("staff") ?? "1"))
        bar.insertChild(d, at: e.index)
    }

    // MARK: 合并

    /// 把另一页的小节接进来，默认接在最后。谱号、调号、拍号和当前相同时不重复写，避免换行处多出记号。
    /// 返回对方音符的旧编号 → 新编号。
    @discardableResult
    public func append(_ other: Score, at index: Int? = nil) -> [String: String] {
        guard let mine = parts.first, let theirs = other.parts.first else { return [:] }
        let at = min(index ?? bars.count, bars.count)
        var state: [String: String] = [:]
        for bar in bars.prefix(at) { for a in bar.elements(forName: "attributes") { for e in a.parts { state[key(of: e)] = e.xmlString } } }
        var used = Set(notes.map(\.id)), counter = notes.count, renamed: [String: String] = [:]
        var place = at < bars.count ? bars[at].index : mine.childCount
        for bar in theirs.elements(forName: "measure") {
            bar.detach()
            for a in bar.elements(forName: "attributes") {
                for e in a.parts where e.name != "divisions" {
                    if state[key(of: e)] == e.xmlString { e.detach() } else { state[key(of: e)] = e.xmlString }
                }
            }
            for n in bar.elements(forName: "note") {
                var id = n.value("id") ?? ""
                if id.isEmpty || used.contains(id) { repeat { id = "n\(counter)"; counter += 1 } while used.contains(id) }
                if let old = n.value("id") { renamed[old] = id }
                used.insert(id); n.set("id", id)
            }
            mine.insertChild(bar, at: place); place += 1
        }
        renumber(); rebuild()
        return renamed
    }

    /// 去掉一段小节。可以去到一个不剩，随后必须再接入新的。
    public func removeMeasures(_ range: ClosedRange<Int>) {
        for bar in bars.enumerated().filter({ range.contains($0.offset) }).map(\.element) { bar.detach() }
        rebuild()
    }

    /// 去掉小节后重排编号。
    public func renumberAll() { renumber(); rebuild() }

    private func key(of e: XMLElement) -> String { (e.name ?? "") + (e.value("number") ?? "") }

    func renumber() {
        for part in parts {
            // 弱起小节编号为 0，后面照旧从 1 数
            let all = part.elements(forName: "measure"), pickup = all.first?.value("number") == "0" ? 0 : 1
            for (i, bar) in all.enumerated() { bar.set("number", "\(i + pickup)") }
        }
    }
}
