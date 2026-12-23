import Foundation

// 对应安卓端 score/MusicXmlWriter.kt。改动时两边一起改。

/// 把 SheetMusic 写成 MusicXML，供排版引擎使用。音符 id 原样保留，用于着色和光标定位。
public final class MusicXMLWriter {
    private let score: SheetMusic
    private let fingers: [String: Int]
    private var sb = ""
    private var slurStarts: [String: [Int]] = [:]
    private var slurStops: [String: [Int]] = [:]

    /// fingers：要补写的推荐指法，音符 id → 手指。
    public init(_ score: SheetMusic, fingers: [String: Int] = [:]) { self.score = score; self.fingers = fingers }

    public func write() -> String {
        sb = ""; slurStarts = [:]; slurStops = [:]; written = []
        assignSlurNumbers()
        sb += "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<score-partwise version=\"4.0\">"
        sb += "<part-list><score-part id=\"P1\"><part-name></part-name></score-part></part-list><part id=\"P1\">"
        score.measures.forEach(measure)
        sb += "</part></score-partwise>"
        return sb
    }

    /// 连线编号按书写顺序配对。同一声部内可以立即复用，跨声部要等到下一小节，否则会连错音。
    private func assignSlurNumbers() {
        struct Use { let lane: Int, end: Int, endMeasure: Int }
        var at: [String: ScoreEvent] = [:]
        for m in score.measures { for e in m.events { at[e.id] = e } }
        func abs(_ e: ScoreEvent) -> Int { score.measures[e.measure].start + e.tick }
        var uses = [Use?](repeating: nil, count: 17)
        for s in score.slurs.stableSorted(on: { at[$0.startEvent].map(abs) ?? 0 }) {
            guard let a = at[s.startEvent], let b = at[s.endEvent], abs(b) >= abs(a) else { continue }
            let lane = a.staff * 8 + a.voice
            let sameLane = b.staff == a.staff && b.voice == a.voice
            let free = (1...16).first { i in
                guard let u = uses[i] else { return true }
                return (u.lane == lane && sameLane && u.end <= abs(a)) || u.endMeasure < a.measure
            }
            guard let n = free else { continue }
            uses[n] = Use(lane: sameLane ? lane : -1, end: abs(b), endMeasure: b.measure)
            slurStarts[s.startEvent, default: []].append(n)
            slurStops[s.endEvent, default: []].append(n)
        }
    }

    private func measure(_ m: Measure) {
        let prev = score.measures[safe: m.index - 1]
        let next = score.measures[safe: m.index + 1]
        sb += "<measure number=\"\(m.number)\""
        if m.length < m.nominal && (m.index == 0 || m.irregular) { sb += " implicit=\"yes\"" }
        sb += ">"

        let label = m.endings.sorted().map(String.init).joined(separator: ",")
        let endingStarts = !m.endings.isEmpty && prev?.endings != m.endings
        if m.startRepeat || endingStarts {
            sb += "<barline location=\"left\">"
            if m.startRepeat { sb += "<bar-style>heavy-light</bar-style>" }
            if endingStarts { sb += "<ending number=\"\(label)\" type=\"start\">\(label).</ending>" }
            if m.startRepeat { sb += "<repeat direction=\"forward\"/>" }
            sb += "</barline>"
        }
        attributes(m, prev)
        if m.segno { sb += "<direction placement=\"above\"><direction-type><segno/></direction-type></direction>" }
        if m.coda { sb += "<direction placement=\"above\"><direction-type><coda/></direction-type></direction>" }

        var cursor = 0
        for staff in 0..<score.staffCount {
            let voices = m.events.filter { $0.staff == staff }.groupedSorted { $0.voice }
            let directions = directions(m, staff)
            if voices.isEmpty {
                cursor = moveTo(cursor, 0)
                for (t, xml) in directions { cursor = moveTo(cursor, t); sb += xml }
                cursor = moveTo(cursor, 0)
                sb += "<note><rest measure=\"yes\"/><duration>\(m.length)</duration><voice>\(staff * 4 + 1)</voice><staff>\(staff + 1)</staff></note>"
                cursor = m.length
                continue
            }
            var first = true
            for (_, events) in voices {
                cursor = moveTo(cursor, 0)
                let sorted = events.stableSorted { $0.tick < $1.tick }          // 稳定排序，倚音仍在主音之前
                let beams = Beaming.compute(m, sorted)
                let tupletMarks = tupletMarks(sorted)
                var pending = (first ? directions : [])[...]
                for e in sorted {
                    while let d = pending.first, d.0 <= e.tick {
                        pending.removeFirst()
                        cursor = moveTo(cursor, d.0); sb += d.1
                    }
                    for c in clefsAt(m, staff, e, first) { cursor = moveTo(cursor, c.tick); clef(c) }
                    cursor = moveTo(cursor, e.tick)
                    event(e, beams[e.id], tupletMarks[e.id] ?? [])
                    cursor += e.dur
                }
                for d in pending { cursor = moveTo(cursor, d.0); sb += d.1 }
                if first {
                    for (i, c) in m.clefs.enumerated() where c.staff == staff && c.tick > 0 && !written.contains([m.index, i]) {
                        cursor = moveTo(cursor, c.tick); clef(c)
                    }
                }
                first = false
            }
        }
        _ = moveTo(cursor, m.length)

        if m.fine { words("Fine", "fine=\"yes\"") }
        if m.toCoda { words("To Coda", "tocoda=\"coda\"") }
        if let j = m.jump { words(j.text, j.toSegno ? "dalsegno=\"segno\"" : "dacapo=\"yes\"") }
        let endingStops = !m.endings.isEmpty && next?.endings != m.endings
        if m.endRepeat > 0 || endingStops || m.doubleBar || next == nil {
            sb += "<barline location=\"right\"><bar-style>"
            sb += m.endRepeat > 0 || next == nil ? "light-heavy" : m.doubleBar ? "light-light" : "regular"
            sb += "</bar-style>"
            if endingStops { sb += "<ending number=\"\(label)\" type=\"\(m.endRepeat > 0 ? "stop" : "discontinue")\"/>" }
            if m.endRepeat > 0 { sb += "<repeat direction=\"backward\"\(m.endRepeat > 2 ? " times=\"\(m.endRepeat)\"" : "")/>" }
            sb += "</barline>"
        }
        sb += "</measure>\n"
    }

    /// 已经写出的谱号变化：[小节序号, 在 Measure.clefs 里的下标]。
    private var written = Set<[Int]>()

    private func clefsAt(_ m: Measure, _ staff: Int, _ e: ScoreEvent, _ first: Bool) -> [ClefChange] {
        guard first else { return [] }
        return m.clefs.enumerated().filter { i, c in c.staff == staff && c.tick >= 1 && c.tick <= e.tick && written.insert([m.index, i]).inserted }.map(\.element)
    }

    private func attributes(_ m: Measure, _ prev: Measure?) {
        let key = prev == nil || prev!.fifths != m.fifths
        let time = prev == nil || prev!.beats != m.beats || prev!.beatType != m.beatType
        let startClefs = m.clefs.filter { $0.tick == 0 }
        if !key && !time && startClefs.isEmpty { return }
        sb += "<attributes>"
        if prev == nil { sb += "<divisions>\(TPQ)</divisions>" }
        if key { sb += "<key><fifths>\(m.fifths)</fifths></key>" }
        if time { sb += "<time><beats>\(m.beats)</beats><beat-type>\(m.beatType)</beat-type></time>" }
        if prev == nil { sb += "<staves>\(score.staffCount)</staves>" }
        for staff in 0..<score.staffCount {
            if let c = startClefs.last(where: { $0.staff == staff })?.clef ?? (prev == nil ? score.initialClefs[safe: staff] : nil) { clefBody(staff, c) }
        }
        sb += "</attributes>"
    }

    private func clef(_ c: ClefChange) { sb += "<attributes>"; clefBody(c.staff, c.clef); sb += "</attributes>" }

    private func clefBody(_ staff: Int, _ c: Clef) {
        sb += "<clef number=\"\(staff + 1)\"><sign>\(c.sign)</sign><line>\(c.line)</line>"
        if c.octave != 0 { sb += "<clef-octave-change>\(c.octave)</clef-octave-change>" }
        sb += "</clef>"
    }

    private func moveTo(_ from: Int, _ to: Int) -> Int {
        if to > from { sb += "<forward><duration>\(to - from)</duration></forward>" }
        if to < from { sb += "<backup><duration>\(from - to)</duration></backup>" }
        return to
    }

    private func words(_ text: String, _ sound: String) {
        sb += "<direction placement=\"above\"><direction-type><words>\(Xml.escape(text))</words></direction-type><staff>1</staff><sound \(sound)/></direction>"
    }

    /// 某行谱表在本小节内的力度、踏板、速度等记号，按位置排序。
    private func directions(_ m: Measure, _ staff: Int) -> [(Int, String)] {
        var out: [(Int, String)] = []
        let st = "<staff>\(staff + 1)</staff>"
        let last = max(0, m.length)
        func dir(_ tick: Int, _ place: String, _ body: String, _ extra: String = "") {
            out.append((tick.clamped(0, last), "<direction placement=\"\(place)\"><direction-type>\(body)</direction-type>\(st)\(extra)</direction>"))
        }
        if staff == 0 {
            for t in m.tempos {
                if let text = t.text { dir(t.tick, "above", "<words font-weight=\"bold\">\(Xml.escape(text))</words>") }
                let compound = m.beatType >= 8 && m.beats % 3 == 0
                let shown = roundHalfUp(compound ? t.qpm / 1.5 : t.qpm)
                dir(t.tick, "above", "<metronome><beat-unit>quarter</beat-unit>\(compound ? "<beat-unit-dot/>" : "")<per-minute>\(shown)</per-minute></metronome>",
                    "<sound tempo=\"\(fmt(t.qpm))\"/>")
            }
        }
        for h in m.harmonies where h.staff == staff && h.rootTpc != nil { out.append((h.tick.clamped(0, last), harmony(h))) }
        for t in m.texts where t.staff == staff { dir(t.tick, "above", "<words>\(Xml.escape(t.text))</words>") }
        for d in m.dynamics where d.staff == staff { dir(d.tick, "below", "<dynamics><\(d.name)/></dynamics>", d.velocity == velocityOf(d.name) ? "" : "<sound dynamics=\"\(fmt(Double(d.velocity) / 0.9))\"/>") }
        for s in score.spans.filter({ $0.kind != .pedal }) + score.pedals where s.staff == staff {
            let starts = s.start >= m.start && s.start < m.end
            let ends = s.end > m.start && s.end <= m.end
            let (a, b) = (s.start - m.start, s.end - m.start)
            switch s.kind {
            case .pedal:
                if starts { dir(a, "below", "<pedal type=\"start\" line=\"no\" sign=\"yes\"/>") }
                if ends { dir(b, "below", "<pedal type=\"stop\" line=\"no\" sign=\"yes\"/>") }
            case .crescendo, .diminuendo:
                let n = staff == 0 ? 1 : 2
                if starts { dir(a, "below", "<wedge number=\"\(n)\" type=\"\(s.kind == .crescendo ? "crescendo" : "diminuendo")\"/>") }
                if ends { dir(b, "below", "<wedge number=\"\(n)\" type=\"stop\"/>") }
            case .ottava:
                let size = Swift.abs(s.octaves) >= 2 ? 15 : 8
                let place = s.octaves > 0 ? "above" : "below"
                if starts { dir(a, place, "<octave-shift number=\"\(staff + 1)\" size=\"\(size)\" type=\"\(s.octaves > 0 ? "down" : "up")\"/>") }
                if ends { dir(b, place, "<octave-shift number=\"\(staff + 1)\" size=\"\(size)\" type=\"stop\"/>") }
            }
        }
        // 同一位置先收尾再开始，避免前一段吞掉后一段
        return out.map { (key: ($0.0, $0.1.contains("type=\"stop\"") ? 0 : 1), item: $0) }.stableSorted { $0.key < $1.key }.map(\.item)
    }

    private func harmony(_ h: HarmonyMark) -> String {
        func part(_ tag: String, _ tpc: Int) -> String {
            let s = spell(60, tpc)
            return "<\(tag)-step>\(s.step)</\(tag)-step>" + (s.alter != 0 ? "<\(tag)-alter>\(s.alter)</\(tag)-alter>" : "")
        }
        let kind: String
        switch h.kind {
        case "": kind = "major"
        case "m", "mi", "min", "-": kind = "minor"
        case "7": kind = "dominant"
        case "maj7", "Maj7", "M7": kind = "major-seventh"
        case "m7", "min7": kind = "minor-seventh"
        default: kind = "other"
        }
        return "<harmony><root>\(part("root", h.rootTpc!))</root><kind text=\"\(Xml.escape(h.kind))\">\(kind)</kind>" +
            (h.bassTpc.map { "<bass>\(part("bass", $0))</bass>" } ?? "") + "<staff>\(h.staff + 1)</staff></harmony>"
    }

    private func tupletMarks(_ events: [ScoreEvent]) -> [String: [String]] {
        var out: [String: [String]] = [:]
        var open: [Tuplet] = []
        var last: ScoreEvent?
        for e in events where e.grace == nil {
            let common = zip(open, e.tuplets).prefix { $0 === $1 }.count
            for i in stride(from: open.count, to: common, by: -1) { out[last!.id, default: []].append("<tuplet type=\"stop\" number=\"\(i)\"/>") }
            for i in common..<e.tuplets.count {
                let t = e.tuplets[i]
                out[e.id, default: []].append(
                    "<tuplet type=\"start\" number=\"\(i + 1)\" bracket=\"\(e.isRest ? "yes" : "no")\">" +
                        "<tuplet-actual><tuplet-number>\(t.actual)</tuplet-number></tuplet-actual>" +
                        "<tuplet-normal><tuplet-number>\(t.normal)</tuplet-number></tuplet-normal></tuplet>")
            }
            open = e.tuplets
            last = e
        }
        for i in stride(from: open.count, to: 0, by: -1) { out[last!.id, default: []].append("<tuplet type=\"stop\" number=\"\(i)\"/>") }
        return out
    }

    private func event(_ e: ScoreEvent, _ beam: String?, _ tuplets: [String]) {
        let voice = e.staff * 4 + e.voice + 1
        if e.isRest {
            sb += "<note id=\"\(e.id)\">"
            sb += e.wholeMeasure ? "<rest measure=\"yes\"/>" : "<rest/>"
            sb += "<duration>\(e.dur)</duration><voice>\(voice)</voice>"
            if !e.wholeMeasure { typeAndDots(e) }
            sb += "<staff>\(staffOf(e))</staff>"
            if !tuplets.isEmpty { sb += "<notations>"; sb += tuplets.joined(); sb += "</notations>" }
            sb += "</note>"
            return
        }
        // MusicXML 里八度记号范围内写实际音高
        let shift = score.ottavaShift(staff: e.staff, at: score.measures[e.measure].start + e.tick) / 12
        for (i, n) in e.notes.enumerated() {
            sb += "<note id=\"\(n.id)\">"
            if let g = e.grace { sb += g == .acciaccatura ? "<grace slash=\"yes\"/>" : "<grace/>" }
            if i > 0 { sb += "<chord/>" }
            let s = spell(n.midi, n.tpc)
            sb += "<pitch><step>\(s.step)</step>"
            if s.alter != 0 { sb += "<alter>\(s.alter)</alter>" }
            sb += "<octave>\(s.octave + shift)</octave></pitch>"
            if e.grace == nil { sb += "<duration>\(e.dur)</duration>" }
            if n.tieStop { sb += "<tie type=\"stop\"/>" }
            if n.tieStart { sb += "<tie type=\"start\"/>" }
            sb += "<voice>\(voice)</voice>"
            typeAndDots(e)
            if let a = n.accidental { sb += "<accidental>\(a)</accidental>" }
            if let t = e.tremolo, t.kind != .single {
                sb += "<time-modification><actual-notes>2</actual-notes><normal-notes>1</normal-notes></time-modification>"
            } else if !e.tuplets.isEmpty && e.grace == nil {
                sb += "<time-modification><actual-notes>\(e.tuplets.reduce(1) { wrap32($0 * $1.actual) })</actual-notes>"
                sb += "<normal-notes>\(e.tuplets.reduce(1) { wrap32($0 * $1.normal) })</normal-notes></time-modification>"
            }
            if let up = e.stemUp { sb += "<stem>\(up ? "up" : "down")</stem>" }
            sb += "<staff>\(staffOf(e))</staff>"
            if i == 0, let beam { sb += "<beam number=\"1\">\(beam)</beam>" }
            notations(e, n, i, tuplets)
            if i == 0 {
                for (v, t) in e.lyrics.enumerated() { sb += "<lyric number=\"\(v + 1)\"><syllabic>single</syllabic><text>\(Xml.escape(t))</text></lyric>" }
            }
            sb += "</note>"
        }
    }

    private func staffOf(_ e: ScoreEvent) -> Int { e.displayStaff.clamped(0, max(0, score.staffCount - 1)) + 1 }

    private func typeAndDots(_ e: ScoreEvent) {
        sb += "<type>\(e.type.rawValue)</type>"
        for _ in 0..<max(0, e.dots) { sb += "<dot/>" }
    }

    private func notations(_ e: ScoreEvent, _ n: ScoreNote, _ index: Int, _ tuplets: [String]) {
        var body = ""
        if n.tieStop { body += "<tied type=\"stop\"/>" }
        if n.tieStart { body += "<tied type=\"start\"/>" }
        if index == 0 {
            for s in slurStops[e.id] ?? [] { body += "<slur number=\"\(s)\" type=\"stop\"/>" }
            for s in slurStarts[e.id] ?? [] { body += "<slur number=\"\(s)\" type=\"start\"/>" }
            for t in tuplets { body += t }
            for group in ["ornaments", "articulations"] {
                // 安卓端这里的先后不固定，取枚举里的次序
                var items = Artic.allCases.filter { $0.group == group && e.artics.contains($0) }.map { "<\($0.rawValue)/>" }
                if group == "ornaments", let t = e.tremolo { items.append("<tremolo type=\"\(t.kind == .single ? "single" : t.kind == .start ? "start" : "stop")\">\(t.marks)</tremolo>") }
                if !items.isEmpty { body += "<\(group)>\(items.joined())</\(group)>" }
            }
            if e.artics.contains(.fermata) { body += "<fermata/>" }
        }
        if let f = n.finger ?? fingers[n.id].map(String.init) { body += "<technical><fingering>\(f)</fingering></technical>" }
        if e.arpeggio { body += "<arpeggiate/>" }
        if !body.isEmpty { sb += "<notations>\(body)</notations>" }
    }

    /// 保留五位小数，正好一半时进位（与 Java 的格式化相同，C 的 %.5f 在这种情况下取偶数）。
    private func fmt(_ d: Double) -> String {
        guard var v = Decimal(string: "\(d)", locale: Locale(identifier: "en_US_POSIX")) else { return "\(d)" }
        var r = Decimal()
        NSDecimalRound(&r, &v, 5, .plain)
        let s = NSDecimalNumber(decimal: r).description(withLocale: Locale(identifier: "en_US_POSIX"))
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        let tail = parts.count > 1 ? String(parts[1]) : ""
        return parts[0] + "." + tail + String(repeating: "0", count: max(0, 5 - tail.count))
    }
}

/// 计算符杠分组。旧格式直接用文件里的分组，否则按拍号的常规习惯分。
enum Beaming {
    static func compute(_ m: Measure, _ events: [ScoreEvent]) -> [String: String] {
        var out: [String: String] = [:]
        var group: [ScoreEvent] = []
        func flush() {
            if group.count > 1 { for (i, e) in group.enumerated() { out[e.id] = i == 0 ? "begin" : i == group.count - 1 ? "end" : "continue" } }
            group.removeAll()
        }
        for graces in events.split(whereSeparator: { $0.grace == nil }) where graces.count > 1 && graces.allSatisfy({ $0.type.flags > 0 }) {
            group = Array(graces); flush()
        }
        let main = events.filter { $0.grace == nil }
        let unit = max(1, groupTicks(m, main))
        var prevEnd = -1
        for e in main {
            if e.isRest || e.type.flags == 0 || e.beamMode == .none { flush(); prevEnd = -1; continue }
            var joins = false
            if let last = group.last, prevEnd == e.tick {
                if last.beamGroup != nil || e.beamGroup != nil { joins = last.beamGroup == e.beamGroup }
                else if e.beamMode == .begin || last.beamMode == .end { joins = false }
                else if e.beamMode == .mid || e.beamMode == .end { joins = true }
                else { joins = last.tick / unit == e.tick / unit }
            }
            if !joins { flush() }
            group.append(e)
            prevEnd = e.tick + e.dur
        }
        flush()
        return out
    }

    private static func groupTicks(_ m: Measure, _ events: [ScoreEvent]) -> Int {
        if m.beatType >= 8 { return m.beats % 3 == 0 ? m.beatTicks : TPQ * 4 / m.beatType * 2 }
        // 4/4、2/4 里只有八分音符时四个一组
        let onlyEighths = !events.contains { !$0.isRest && ($0.type.flags > 1 || !$0.tuplets.isEmpty) }
        return onlyEighths && m.beatType == 4 && m.beats % 2 == 0 ? TPQ * 2 : m.beatTicks
    }
}
