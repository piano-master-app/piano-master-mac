import Foundation

// 对应安卓端 score/MusicXmlParser.kt。改动时两边一起改。

/// 读取 MusicXML（score-partwise）。原文直接交给排版引擎，只补上音符 id，保留原有排版细节。
public final class MusicXMLParser {
    private let fallbackTitle: String
    public init(_ fallbackTitle: String = "未命名曲谱") { self.fallbackTitle = fallbackTitle }

    public func parse(_ data: Data, partIndex: Int? = nil) throws -> SheetMusic {
        let root = try Xml.parse(data)
        if root.tagName == "score-timewise" { throw ScoreFormatError("暂不支持按小节排列的 MusicXML，请在 MuseScore 里重新导出") }
        guard root.tagName == "score-partwise" else { throw ScoreFormatError("不是 MusicXML 曲谱") }
        let partEls = root.all("part")
        guard !partEls.isEmpty else { throw ScoreFormatError("曲谱里没有内容") }
        let names = Dictionary((root.child("part-list")?.all("score-part") ?? []).map { ($0.attr("id") ?? "", $0.text("part-name") ?? "") }, uniquingKeysWith: { $1 })
        let partNames = partEls.map { p -> String in
            let n = names[p.attr("id") ?? ""] ?? ""
            return n.isBlank ? "乐器" : n
        }
        let chosen = (partIndex ?? defaultPart(partEls, partNames)).clamped(0, partEls.count - 1)
        let part = partEls[chosen]

        for other in partEls where other !== part { root.removeChild(other) }
        if let list = root.child("part-list") {
            for c in list.children {
                if c.tagName != "score-part" || c.attr("id") != part.attr("id") { list.removeChild(c) }
                else {
                    c.child("part-name")?.textContent = ""
                    if let a = c.child("part-abbreviation") { c.removeChild(a) }
                }
            }
        }

        var spans: [Span] = []
        let measures = try readPart(part, &spans)
        try checkLengths(measures)
        numberMeasures(measures)
        let staffCount = part.all("measure").firstMap { m in m.all("attributes").firstMap { $0.int("staves") } }
            ?? (measures.flatMap { m in m.events.map(\.staff) }.max() ?? 0) + 1
        let title = [root.child("work")?.text("work-title"), root.text("movement-title")].firstMap { $0.flatMap { $0.isBlank ? nil : $0 } } ?? fallbackTitle
        let composer = root.child("identification")?.all("creator").first { $0.attr("type") == "composer" }?.textContent.trimmed ?? ""
        return SheetMusic(
            title: title, composer: composer, staffCount: staffCount.clamped(0, 64),
            initialClefs: (0..<staffCount.clamped(0, 64)).map { $0 == 1 ? .f : .g },
            measures: measures, spans: spans, partNames: partNames, partIndex: chosen,
            sourceXML: Xml.serialize(root))
    }

    private func defaultPart(_ parts: [XmlElement], _ names: [String]) -> Int {
        func staves(_ p: XmlElement) -> Int { p.child("measure")?.all("attributes").firstMap { $0.int("staves") } ?? 1 }
        func keyboard(_ i: Int) -> Bool { let n = names[i].lowercased(); return ["piano", "钢琴", "keyboard", "klavier"].contains { n.contains($0) } }
        return parts.indices.first { staves(parts[$0]) >= 2 && keyboard($0) } ?? parts.indices.first { staves(parts[$0]) >= 2 } ?? parts.indices.first(where: keyboard) ?? 0
    }

    /// 渐强渐弱、踏板这类有起有止的记号放进 spans。八度记号不用管，MusicXML 里写的就是实际音高。
    private func readPart(_ part: XmlElement, _ spans: inout [Span]) throws -> [Measure] {
        typealias Mark = (kind: SpanKind, staff: Int, from: Int)
        let home = homeStaves(part)
        var open: [String: Mark] = [:], growing: [Mark] = [], closed: [Span] = []
        func close(_ key: String, _ at: Int) { if let o = open.removeValue(forKey: key), at > o.from { closed.append(Span(kind: o.kind, staff: o.staff, start: o.from, end: at)) } }
        struct Draft { let el: XmlElement, tick: Int, dur: Int; var notes: [ScoreNote] }
        var out: [Measure] = []
        var divisions = 1
        var beats = 4
        var beatType = 4
        var fifths = 0
        var start = 0
        var note = 0
        var event = 0
        // 文件里已有的音符 id 要保留：交换格式用它把音符和照片位置对应起来。不规范或重复的一律重新编号
        let kept = Set(part.all("measure").flatMap { $0.all("note") }.compactMap { $0.attr("id") }.filter(Self.isID)
            .grouped { $0 }.filter { $0.items.count == 1 }.map(\.key))
        var endings = Set<Int>()

        for (mi, mEl) in part.all("measure").enumerated() {
            var tick = 0
            var furthest = 0
            var chordStart = 0
            var drafts: [Draft] = []
            var tempos: [TempoMark] = []
            var dynamics: [DynamicMark] = []
            var startRepeat = false
            var endRepeat = 0
            var closeEnding = false
            var segno = false, coda = false, toCoda = false, fine = false
            var jump: Jump?
            func ticks(_ el: XmlElement) -> Int { truncated((el.text("duration")?.double ?? 0) * Double(TPQ) / Double(divisions)) }

            func sound(_ s: XmlElement, _ at: Int) {
                if let t = s.attr("tempo")?.double, t > 0 { tempos.append(TempoMark(tick: at, qpm: t)) }
                if s.attr("segno") != nil { segno = true }
                if s.attr("coda") != nil { coda = true }
                if s.attr("tocoda") != nil { toCoda = true }
                if s.attr("fine") != nil { fine = true }
                if s.attr("dacapo") == "yes" { jump = Jump(text: "D.C.", toSegno: false, until: .end, playRepeats: false) }
                if s.attr("dalsegno") != nil { jump = Jump(text: "D.S.", toSegno: true, until: .end, playRepeats: false) }
            }

            for c in mEl.children {
                switch c.tagName {
                case "attributes":
                    if let d = c.int("divisions"), d > 0 { divisions = d }
                    if let f = c.child("key")?.int("fifths") { fifths = f }
                    if let t = c.child("time") {
                        let sum = t.text("beats")?.split(["+"]).reduce(0) { $0 + ($1.trimmed.int32 ?? 0) } ?? 0
                        beats = sum > 0 ? sum : beats
                        beatType = t.int("beat-type") ?? beatType
                        try checkTime(beats, beatType)
                    }
                case "backup": tick = max(tick - ticks(c), 0)
                case "forward": tick += ticks(c)
                case "note":
                    let chord = c.has("chord")
                    let dur = c.has("grace") ? 0 : ticks(c)
                    let at = chord ? chordStart : tick
                    var parsed: ScoreNote?
                    if !c.has("rest") && !c.has("unpitched") {
                        let id: String
                        if let own = c.attr("id"), kept.contains(own) { id = own } else {
                            while kept.contains("n\(note)") { note += 1 }
                            id = "n\(note)"
                            note += 1
                        }
                        c.setAttribute("id", id)
                        parsed = try readNote(c, id)
                    }
                    if chord && !drafts.isEmpty {
                        if let parsed { drafts[drafts.count - 1].notes.append(parsed) }
                    } else {
                        drafts.append(Draft(el: c, tick: at, dur: dur, notes: parsed.map { [$0] } ?? []))
                        chordStart = tick
                        tick += dur
                    }
                case "direction":
                    let snd = c.child("sound")
                    if let snd { sound(snd, tick) }
                    let staff = (c.int("staff") ?? 1) - 1
                    let at = start + max(0, tick + truncated((c.text("offset")?.double ?? 0) * Double(TPQ) / Double(divisions)))
                    for t in c.all("direction-type") {
                        if t.has("segno") { segno = true }
                        if t.has("coda") && snd?.attr("tocoda") == nil { coda = true }
                        if let d = t.child("dynamics")?.children.first {
                            let percent = snd?.attr("dynamics")?.double.flatMap { $0 > 0 ? $0 : nil }
                            dynamics.append(DynamicMark(staff: staff, tick: tick, name: d.tagName, velocity: percent.map { truncated(($0 * 0.9 + 0.5).rounded(.down)).clamped(1, 127) } ?? velocityOf(d.tagName)))
                        }
                        if let w = t.child("wedge") {
                            let key = "wedge \(w.attr("number") ?? "1")"
                            close(key, at)
                            if w.attr("type") == "crescendo" { open[key] = (.crescendo, staff, at) }
                            if w.attr("type") == "diminuendo" { open[key] = (.diminuendo, staff, at) }
                        }
                        if let p = t.child("pedal") {
                            let key = "pedal \(staff)"
                            switch p.attr("type") {
                            case "start", "sostenuto", "resume", "change": close(key, at); open[key] = (.pedal, staff, at)
                            case "stop", "discontinue": close(key, at)
                            default: break
                            }
                        }
                        for w in t.all("words") { if let k = Self.swelling(w.textContent) { growing.append((k, staff, at)) } }
                        if let mt = t.child("metronome"), let bpm = mt.text("per-minute")?.double, snd?.attr("tempo") == nil {
                            let unit = NoteType.of(mt.text("beat-unit")) ?? .quarter
                            tempos.append(TempoMark(tick: tick, qpm: bpm * Double(unit.withDots(mt.all("beat-unit-dot").count)) / Double(TPQ)))
                        }
                    }
                case "sound": sound(c, tick)
                case "barline":
                    if let r = c.child("repeat") {
                        if r.attr("direction") == "forward" { startRepeat = true } else { endRepeat = r.attr("times")?.int32.map { max($0, 2) } ?? 2 }
                    }
                    if let e = c.child("ending") {
                        if e.attr("type") == "start" {
                            endings = Set((e.attr("number") ?? "").split([",", " "]).compactMap { $0.trimmed.int32 })
                        } else { closeEnding = true }
                    }
                default: break
                }
            }
            for d in drafts { furthest = max(furthest, d.tick + d.dur) }

            let nominal = beats * TPQ * 4 / beatType
            let implicit = mEl.attr("implicit") == "yes"
            // 弱起、反复处拆开的小节都会比拍号短，以实际内容为准
            let m = Measure(index: mi, start: start, length: furthest > 0 ? furthest : nominal, beats: beats, beatType: beatType, fifths: fifths)
            m.irregular = implicit && mi > 0
            m.startRepeat = startRepeat; m.endRepeat = endRepeat; m.endings = endings
            m.segno = segno; m.coda = coda; m.toCoda = toCoda; m.fine = fine
            m.jump = jump
            m.tempos = tempos; m.dynamics = dynamics
            for d in drafts { m.events.append(toEvent("e\(event)", d.el, mi, d.tick, d.dur, d.notes, home)); event += 1 }
            if closeEnding { endings = [] }
            out.append(m)
            start += m.length
        }
        for key in open.keys.sorted() { close(key, start) }
        // 只写了 cresc.、dim. 几个字的，管到下一个力度记号为止，最多四小节
        let turns = out.flatMap { m in m.dynamics.map { m.start + $0.tick } } + closed.filter { $0.kind != .pedal }.map(\.start) + growing.map(\.from)
        for g in growing {
            let end = min(turns.filter { $0 > g.from }.min() ?? start, out.filter { $0.start > g.from }[safe: 3]?.start ?? start)
            if end > g.from { closed.append(Span(kind: g.kind, staff: g.staff, start: g.from, end: end)) }
        }
        spans = closed
        // D.C. / D.S. 到哪里结束，取决于曲谱里有没有 Coda 或 Fine
        let until: JumpUntil = out.contains { $0.toCoda } && out.contains { $0.coda } ? .coda : out.contains { $0.fine } ? .fine : .end
        for m in out { m.jump = m.jump.map { Jump(text: $0.text, toSegno: $0.toSegno, until: until, playRepeats: false) } }
        return out
    }

    /// 文字说的是渐强还是渐弱。
    private static func swelling(_ text: String) -> SpanKind? {
        var t = text.trimmed.lowercased()
        if t.hasPrefix("poco a poco ") { t.removeFirst(12) }
        return t.hasPrefix("cresc") ? .crescendo : ["dim", "decresc", "smorz", "calando", "morendo"].contains(where: t.hasPrefix) ? .diminuendo : nil
    }

    /// 每个声部属于哪只手（哪行谱表）。有的音为了好看画在另一行谱上，仍由原来那只手弹。
    /// 声部号按“每行四个”编排时（MuseScore 和本应用都是）可以按号算；别的编法分不清，就按画的位置算。
    private func homeStaves(_ part: XmlElement) -> [Int: Int] {
        var seen: [Int: [Int: Int]] = [:]
        for m in part.all("measure") { for n in m.all("note") { seen[n.int("voice") ?? 1, default: [:]][(n.int("staff") ?? 1) - 1, default: 0] += 1 } }
        let fits = seen.keys.contains { $0 > 4 } && seen.allSatisfy { v, c in v >= 1 && 2 * (c[(v - 1) / 4] ?? 0) >= c.values.reduce(0, +) }
        return fits ? Dictionary(uniqueKeysWithValues: seen.keys.map { ($0, ($0 - 1) / 4) }) : [:]
    }

    private func toEvent(_ id: String, _ c: XmlElement, _ measure: Int, _ tick: Int, _ dur: Int, _ notes: [ScoreNote], _ home: [Int: Int]) -> ScoreEvent {
        var artics = Set<Artic>()
        for n in c.all("notations") {
            for g in n.all("articulations") + n.all("ornaments") { for a in g.children { if let x = Artic(rawValue: a.tagName) { artics.insert(x) } } }
            if n.has("fermata") { artics.insert(.fermata) }
        }
        let drawn = (c.int("staff") ?? 1) - 1, staff = home[c.int("voice") ?? 1] ?? drawn
        var e = ScoreEvent(id: id, staff: staff, voice: (c.int("voice") ?? 1) - 1, measure: measure, tick: tick, dur: dur, type: NoteType.of(c.text("type")) ?? .quarter)
        e.dots = c.all("dot").count
        e.notes = notes
        e.grace = c.child("grace").map { $0.attr("slash") == "yes" ? .acciaccatura : .appoggiatura }
        e.artics = artics
        e.staffMove = drawn - staff
        switch c.all("notations").flatMap({ $0.all("ornaments") }).firstMap({ $0.text("accidental-mark") }) {
        case "sharp": e.ornamentAlter = 1
        case "flat": e.ornamentAlter = -1
        case "natural": e.ornamentAlter = 0
        default: break
        }
        return e
    }

    private func readNote(_ c: XmlElement, _ id: String) throws -> ScoreNote {
        guard let p = c.child("pitch") else { throw ScoreFormatError("音符缺少音高") }
        let step = p.text("step")?.unicodeScalars.first ?? "C"
        let alter = truncated(p.text("alter")?.double ?? 0)
        let octave = p.int("octave") ?? 4
        let semis = [9, 11, 0, 2, 4, 5, 7][(Int(step.value) - 65).clamped(0, 6)]
        let ties = c.all("tie").map { $0.attr("type") }
        var note = ScoreNote(
            id: id, midi: (octave + 1) * 12 + semis + alter, tpc: tpcOf(Character(step), alter),
            tieStart: ties.contains("start"), tieStop: ties.contains("stop"),
            finger: c.all("notations").firstMap { $0.child("technical")?.text("fingering") }.flatMap { isFinger($0) ? $0 : nil })
        if c.all("notations").contains(where: { $0.has("ornaments") }) {
            note.fingers = c.all("notations").flatMap { $0.all("technical") }.flatMap { $0.all("fingering") }.compactMap { $0.textContent.trimmed.int32 }.filter { (1...5).contains($0) }
        }
        return note
    }

    /// 字母开头，后面最多 40 个字母、数字、下划线或短横线。
    private static func isID(_ s: String) -> Bool {
        func letter(_ c: UInt8) -> Bool { (65...90).contains(c) || (97...122).contains(c) }
        let u = Array(s.utf8)
        return (1...41).contains(u.count) && letter(u[0]) && u.allSatisfy { letter($0) || (48...57).contains($0) || $0 == 95 || $0 == 45 }
    }

    /// 给没有标指法的音符补上推荐指法，其余内容原样保留。fingers 为音符 id → 手指。
    static func addFingers(_ xml: String, _ fingers: [String: Int]) -> String {
        guard let root = try? Xml.parse(Data(xml.utf8)) else { return xml }
        for part in root.all("part") { for m in part.all("measure") { for n in m.all("note") {
            guard let id = n.attr("id"), let f = fingers[id] else { continue }
            if n.all("notations").contains(where: { $0.child("technical")?.has("fingering") == true }) { continue }
            let notations = n.child("notations") ?? {
                let e = XmlElement("notations")
                // 规范要求 notations 位于 lyric 之前
                n.insertBefore(e, n.child("lyric"))
                return e
            }()
            let technical = notations.child("technical") ?? {
                let e = XmlElement("technical")
                notations.appendChild(e)
                return e
            }()
            let mark = XmlElement("fingering")
            mark.textContent = String(f)
            technical.appendChild(mark)
        } } }
        return Xml.serialize(root)
    }
}
