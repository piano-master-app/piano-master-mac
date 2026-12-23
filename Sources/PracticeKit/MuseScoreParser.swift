import Foundation

// 对应安卓端 score/MuseScoreParser.kt。改动时两边一起改。

/// 读取 MuseScore 的 .mscx（.mscz 解压后的内容），兼容 1.x / 2.x / 3.x / 4.x。
///
/// 2.x 及以前：小节里直接排列元素，用绝对 <tick> 换位置、<track> 标声部、编号关联连音和连线。
/// 3.x 及以后：每个声部一个 <voice>，用 <location> 表示相对位移。
public final class MuseScoreParser {
    private struct OpenSpan { let type: String, el: XmlElement, staff: Int, measure: Int, rel: Int }
    private struct RawSpan { let type: String, el: XmlElement, staff: Int, start: Int, end: Int }
    private struct PartInfo { let name: String, el: XmlElement, firstStaff: Int, staves: Int }

    private let fallbackTitle: String
    private var nextNote = 0
    private var nextEvent = 0
    private var division = 480
    private var legacy = false

    public init(_ fallbackTitle: String = "未命名曲谱") { self.fallbackTitle = fallbackTitle }

    public func parse(_ data: Data, partIndex: Int? = nil) throws -> SheetMusic {
        let root = try Xml.parse(data)
        guard root.tagName == "museScore" else { throw ScoreFormatError("不是 MuseScore 曲谱") }
        let version = root.attr("version")?.double ?? 3
        legacy = version < 3
        let score = root.child("Score") ?? root
        division = score.int("Division") ?? 480
        guard division > 0 else { throw ScoreFormatError("曲谱的时间单位无效") }

        let parts = readParts(score)
        let staffEls = score.all("Staff")
        guard !staffEls.isEmpty else { throw ScoreFormatError("曲谱里没有内容") }
        let chosen = (partIndex ?? defaultPart(parts)).clamped(0, max(parts.count - 1, 0))
        let part = parts[safe: chosen]
        let first = part?.firstStaff ?? 0
        let count = (part?.staves ?? staffEls.count).clamped(1, max(staffEls.count - first, 1))
        let from = min(first, staffEls.count - 1)
        let staves = Array(staffEls[from..<max(from, min(first + count, staffEls.count))])

        // 拍号、调号、反复记号只写在第一行谱表上，所以小节框架总是从整份曲谱的第一行读
        let measures = try buildMeasures(staffEls[0])
        var rawSpans: [RawSpan] = []
        var slurs: [Slur] = []
        for (staff, el) in staves.enumerated() { try readStaff(el, staff, measures, &rawSpans, &slurs) }
        if first != 0 { readGlobalMarks(staffEls[0], measures, &rawSpans) }
        applyVoltas(rawSpans, measures)

        let meta = Dictionary(score.all("metaTag").map { ($0.attr("name") ?? "", $0.textContent.trimmed) }, uniquingKeysWith: { $1 })
        let composer = meta["composer"] ?? ""
        return SheetMusic(
            title: titleOf(meta, staffEls[0]),
            composer: composer.isEmpty ? boxText(staffEls[0], "composer") ?? "" : composer,
            staffCount: staves.count,
            initialClefs: staves.indices.map { initialClef(part, $0, staves.count) },
            measures: measures,
            spans: rawSpans.compactMap(toSpan),
            slurs: slurs,
            partNames: parts.map(\.name),
            partIndex: chosen)
    }

    // ---- 乐器与标题 ----

    private func readParts(_ score: XmlElement) -> [PartInfo] {
        var staff = 0
        return score.all("Part").map { p in
            let n = max(p.all("Staff").count, 1)
            let inst = p.child("Instrument")
            let name = [p.text("trackName"), inst?.text("longName"), inst?.text("trackName")].firstMap { $0.flatMap { $0.isBlank ? nil : $0 } } ?? "乐器"
            defer { staff += n }
            return PartInfo(name: name, el: p, firstStaff: staff, staves: n)
        }
    }

    private func defaultPart(_ parts: [PartInfo]) -> Int {
        func keyboard(_ p: PartInfo) -> Bool {
            let inst = p.el.child("Instrument")
            let key = (p.name + " " + (inst?.text("instrumentId") ?? "null") + " " + (inst?.attr("id") ?? "null")).lowercased()
            return ["piano", "keyboard", "钢琴", "klavier"].contains { key.contains($0) }
        }
        return parts.firstIndex { $0.staves >= 2 && keyboard($0) } ?? parts.firstIndex { $0.staves >= 2 } ?? parts.firstIndex(where: keyboard) ?? 0
    }

    private func initialClef(_ part: PartInfo?, _ staff: Int, _ count: Int) -> Clef {
        let fallback: Clef = staff == 1 && count == 2 ? .f : .g
        guard let part else { return fallback }
        if let s = part.el.all("Staff")[safe: staff]?.text("defaultClef") { return .ofMuseScore(s) }
        let clefs = (part.el.child("Instrument")?.children ?? []).filter { $0.tagName == "clef" || $0.tagName == "concertClef" }
        return clefs.first { ($0.attr("staff")?.int32 ?? 1) == staff + 1 }.map { .ofMuseScore($0.textContent.trimmed) } ?? fallback
    }

    private func titleOf(_ meta: [String: String], _ staff: XmlElement) -> String {
        if let t = meta["workTitle"], !t.isBlank { return t }
        return boxText(staff, "title") ?? fallbackTitle
    }

    private func boxText(_ staff: XmlElement, _ style: String) -> String? {
        let text = staff.all("VBox").flatMap { $0.all("Text") }.first { $0.text("style")?.lowercased() == style.lowercased() }?.text("text")
        return text.flatMap { $0.isBlank ? nil : $0 }
    }

    // ---- 小节框架 ----

    private func buildMeasures(_ staff: XmlElement) throws -> [Measure] {
        var out: [Measure] = []
        var start = 0
        var beats = 4
        var beatType = 4
        var fifths = 0
        for el in staff.all("Measure") {
            for c in el.child("voice")?.children ?? el.children {
                switch c.tagName {
                case "TimeSig":
                    beats = c.int("sigN") ?? beats
                    beatType = c.int("sigD") ?? beatType
                    try checkTime(beats, beatType)
                case "KeySig": fifths = c.int("concertKey") ?? c.int("accidental") ?? c.int("actualKey") ?? c.int("subtype") ?? 0
                default: break
                }
            }
            let m = Measure(index: out.count, start: start, length: el.attr("len").map(fraction) ?? beats * TPQ * 4 / beatType,
                            beats: beats, beatType: beatType, fifths: fifths.clamped(-7, 7))
            m.irregular = el.has("irregular")
            m.startRepeat = el.has("startRepeat")
            if let r = el.child("endRepeat") { m.endRepeat = r.textContent.trimmed.int32.map { max($0, 2) } ?? 2 }
            readNavigation(el, m)
            for v in el.all("voice") + [el] { for b in v.all("BarLine") {
                switch b.text("subtype") {
                case "double", "end", "final": m.doubleBar = true
                case "start-repeat": m.startRepeat = true
                case "end-repeat": if m.endRepeat == 0 { m.endRepeat = 2 }
                default: break
                }
            } }
            out.append(m)
            start += m.length
        }
        guard !out.isEmpty else { throw ScoreFormatError("曲谱里没有小节") }
        try checkLengths(out)
        numberMeasures(out)
        return out
    }

    private func readNavigation(_ el: XmlElement, _ m: Measure) {
        for c in el.children {
            switch c.tagName {
            case "Marker":
                let label = c.text("label") ?? ""
                if label.hasPrefix("segno") || label == "varsegno" { m.segno = true }
                else if label == "codab" || label == "varcoda" || label == "codetta" { m.coda = true }
                else if label == "coda" || label.lowercased() == "tocoda" { m.toCoda = true }
                else if label == "fine" { m.fine = true }
            case "Jump":
                m.jump = Jump(
                    text: c.text("text") ?? "D.C.",
                    toSegno: (c.text("jumpTo") ?? "").hasPrefix("segno"),
                    until: c.text("playUntil") == "fine" ? .fine : c.text("playUntil") == "coda" ? .coda : .end,
                    playRepeats: c.text("playRepeats") == "1")
            default: break
            }
        }
    }

    // ---- 单行谱表 ----

    private func readStaff(_ el: XmlElement, _ staff: Int, _ measures: [Measure], _ spans: inout [RawSpan], _ slurs: inout [Slur]) throws {
        var open: [OpenSpan] = []                 // 3.x+：带相对终点，读完后统一换算
        var byId: [String: OpenSpan] = [:]        // 2.x：按编号配对
        var slurStart: [String: String] = [:]
        var slurOrder: [String] = []              // slurStart 的键，按放入的先后
        var slurEnd: [String: String] = [:]
        struct PendingSlur { let event: ScoreEvent, dm: Int, df: Int }
        var pendingSlurs: [PendingSlur] = []
        let beamPrefix = "s\(staff)-"

        for (mi, mEl) in el.all("Measure").enumerated() {
            guard let m = measures[safe: mi] else { continue }
            let hasVoice = mEl.has("voice")
            let streams = hasVoice ? mEl.all("voice").map(\.children) : [mEl.children]
            var legacyTuplets: [String: (Tuplet, String?)] = [:]

            for (vi, stream) in streams.enumerated() {
                var tick = 0
                var tupletStack: [Tuplet] = []
                var pendingArtics = Set<Artic>()
                var tremoloEnd: Tremolo?

                func closeById(_ id: String?) {
                    guard let id, let o = byId.removeValue(forKey: id) else { return }
                    spans.append(RawSpan(type: o.type, el: o.el, staff: staff, start: measures[o.measure].start + o.rel, end: m.start + tick))
                }

                for c in stream {
                    switch c.tagName {
                    case "tick": if let t = c.textContent.trimmed.int32 { tick = wrap32(t * TPQ / division) - m.start }
                    case "location": tick += locationTicks(c)
                    case "Tuplet":
                        let t = Tuplet(c.int("actualNotes") ?? 3, c.int("normalNotes") ?? 2)
                        guard t.actual > 0 else { throw ScoreFormatError("连音记号无效") }
                        if let id = c.attr("id") { legacyTuplets[id] = (t, c.text("Tuplet")) } else { tupletStack.append(t) }
                    case "endTuplet": _ = tupletStack.popLast()
                    case "Chord", "Rest", "RepeatMeasure", "MeasureRepeat":
                        let tuplets = legacy ? resolveTuplets(c.text("Tuplet"), legacyTuplets) : tupletStack
                        let voice = hasVoice ? vi : (c.int("track") ?? 0) % 4
                        let isGrace = graceOf(c) != nil
                        let tremolo = isGrace ? nil : tremoloEnd ?? tremoloOf(c)
                        let ev = try readEvent(c, staff, voice, m, tick, tuplets, pendingArtics, beamPrefix, tremolo)
                        if !isGrace { tremoloEnd = tremolo.flatMap { $0.kind == .start ? Tremolo(.stop, $0.marks) : nil } }
                        m.events.append(ev)
                        if ev.grace == nil {
                            tick += ev.dur
                            pendingArtics.removeAll()
                        }
                        for s in c.children {
                            if s.tagName == "Slur" && s.attr("type") == "start" {
                                let id = s.attr("id") ?? ""
                                if slurStart.updateValue(ev.id, forKey: id) == nil { slurOrder.append(id) }
                            } else if s.tagName == "Slur" && s.attr("type") == "stop" {
                                slurEnd[s.attr("id") ?? ""] = ev.id
                            } else if s.tagName == "Spanner" && s.attr("type") == "Slur" {
                                if let loc = s.child("next")?.child("location") {
                                    pendingSlurs.append(PendingSlur(event: ev, dm: loc.int("measures") ?? 0, df: fraction(loc.text("fractions"))))
                                }
                            } else if s.tagName == "endSpanner" { closeById(s.attr("id")) }
                        }
                    case "Spanner":
                        let type = c.attr("type") ?? ""
                        if c.has("next") && c.has(type) { open.append(OpenSpan(type: type, el: c, staff: staff, measure: mi, rel: tick)) }
                    case "endSpanner": closeById(c.attr("id"))
                    case "Volta", "Pedal", "HairPin", "Ottava":
                        if let id = c.attr("id") { byId[id] = OpenSpan(type: c.tagName, el: c, staff: staff, measure: mi, rel: tick) }
                    case "Clef":
                        let name = c.text("concertClefType") ?? c.text("subtype") ?? "G"
                        m.clefs.append(ClefChange(staff: staff, tick: tick.clamped(0, max(0, m.length)), clef: .ofMuseScore(name)))
                    case "Tempo": addTempo(c, m, tick)
                    case "Dynamic":
                        let name = c.text("subtype") ?? ""
                        if !name.isEmpty && name.unicodeScalars.allSatisfy({ "pmfszrn".unicodeScalars.contains($0) }) {
                            m.dynamics.append(DynamicMark(staff: staff, tick: tick, name: name, velocity: c.int("velocity").flatMap { $0 > 0 ? $0 : nil } ?? velocityOf(name)))
                        }
                    case "Fermata": pendingArtics.insert(.fermata)
                    case "Harmony": if let h = readHarmony(c, staff, tick) { m.harmonies.append(h) }
                    case "StaffText":
                        if let t = c.text("text"), !t.isBlank, t.utf16.count <= 60 { m.texts.append(TextMark(staff: staff, tick: tick, text: t)) }
                    default: break
                    }
                }
            }
        }

        // 相对终点：小节差 + 小节内位置差
        func resolve(_ measure: Int, _ rel: Int, _ dm: Int, _ df: Int) throws -> Int {
            let target = measure + dm
            guard target >= 0 else { throw ScoreFormatError("曲谱里的跨度记号位置无效") }
            return target >= measures.count ? measures.last!.end : measures[target].start + rel + df
        }
        for o in open {
            guard let loc = o.el.child("next")?.child("location") else { continue }
            let end = try resolve(o.measure, o.rel, loc.int("measures") ?? 0, fraction(loc.text("fractions")))
            spans.append(RawSpan(type: o.type, el: o.el.child(o.type)!, staff: staff, start: measures[o.measure].start + o.rel, end: end))
        }
        // 没找到终点的 2.x 记号，按延续到曲末处理会很突兀，直接丢弃
        for id in javaHashOrder(slurOrder) { if let end = slurEnd[id] { slurs.append(Slur(startEvent: slurStart[id]!, endEvent: end)) } }
        if !pendingSlurs.isEmpty {
            var at: [Int: [ScoreEvent]] = [:]
            for m in measures { for e in m.events where e.staff == staff && !e.isRest { at[m.start + e.tick, default: []].append(e) } }
            for p in pendingSlurs {
                let end = try resolve(p.event.measure, p.event.tick, p.dm, p.df)
                let candidates = (at[end] ?? []).filter { $0.id != p.event.id && $0.grace == nil }
                guard let target = candidates.first(where: { $0.voice == p.event.voice }) ?? candidates.first else { continue }
                slurs.append(Slur(startEvent: p.event.id, endEvent: target.id))
            }
        }
    }

    /// 选中的不是第一件乐器时，速度和房子仍写在整份曲谱的第一行。
    private func readGlobalMarks(_ el: XmlElement, _ measures: [Measure], _ spans: inout [RawSpan]) {
        for (mi, mEl) in el.all("Measure").enumerated() {
            guard let m = measures[safe: mi] else { continue }
            for c in mEl.child("voice")?.children ?? mEl.children {
                if c.tagName == "Tempo" && m.tempos.isEmpty { addTempo(c, m, 0) }
                else if c.tagName == "Spanner" && c.attr("type") == "Volta", let next = c.child("next") {
                    let loc = next.child("location")
                    let target = mi + (loc?.int("measures") ?? 0)
                    let end = (measures[safe: target]?.start ?? measures.last!.end) + fraction(loc?.text("fractions"))
                    if let v = c.child("Volta") { spans.append(RawSpan(type: "Volta", el: v, staff: 0, start: m.start, end: end)) }
                }
            }
        }
    }

    private func addTempo(_ c: XmlElement, _ m: Measure, _ tick: Int) {
        guard let qps = c.text("tempo")?.double, qps > 0 else { return }
        let text = c.text("text").map(collapseSpaces).flatMap { t in t.unicodeScalars.contains(where: \.isKotlinLetter) && !t.contains("=") ? t : nil }
        m.tempos.append(TempoMark(tick: tick.clamped(0, max(0, m.length)), qpm: qps * 60, text: text))
    }

    /// 连续空白并成一个空格，范围与正则 \s 相同。
    private func collapseSpaces(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        var last = false
        for c in s.unicodeScalars {
            let space = c.value == 0x20 || (9...13).contains(c.value)
            if !space { out.append(c) } else if !last { out.append(" ") }
            last = space
        }
        return String(out)
    }

    private func readEvent(_ c: XmlElement, _ staff: Int, _ voice: Int, _ m: Measure, _ tick: Int, _ tuplets: [Tuplet],
                           _ pending: Set<Artic>, _ beamPrefix: String, _ tremolo: Tremolo?) throws -> ScoreEvent {
        let typeName = c.text("durationType")
        let dots = (c.int("dots") ?? 0).clamped(0, 10)
        let whole = typeName == "measure" || c.tagName == "RepeatMeasure" || c.tagName == "MeasureRepeat"
        let type = NoteType.of(typeName) ?? .whole
        let dur: Int
        if whole {
            dur = try measureDuration(c) ?? m.length
        } else {
            // 双音震音的两个音各写全长、各占一半，文件里另有实际时值
            let pair = tremolo != nil && tremolo!.kind != .single
            dur = try (pair ? measureDuration(c) : nil)
                ?? tuplets.reduce(type.withDots(dots)) { d, t in wrap32(d * t.normal) / t.actual } / (pair ? 2 : 1)
        }
        let grace = graceOf(c)
        var artics = grace == nil ? pending : []
        for a in c.all("Articulation") + c.all("Ornament") { if let x = articOf(a.text("subtype") ?? "") { artics.insert(x) } }

        var e = ScoreEvent(id: "e\(nextEvent)", staff: staff, voice: voice, measure: m.index, tick: tick, dur: grace != nil ? 0 : dur, type: type)
        nextEvent += 1
        e.dots = dots
        e.notes = c.tagName == "Chord" ? c.all("Note").map(readNote).stableSorted { $0.midi < $1.midi } : []
        e.grace = grace
        e.tuplets = tuplets
        switch c.text("BeamMode") {
        case "no", "none": e.beamMode = .none
        case "begin", "begin32", "begin64", "begin16": e.beamMode = .begin
        case "mid": e.beamMode = .mid
        case "end": e.beamMode = .end
        default: e.beamMode = .auto
        }
        if legacy, let b = c.text("Beam"), !b.isEmpty { e.beamGroup = "\(beamPrefix)\(m.index)-\(b)" }
        switch c.text("StemDirection") {
        case "up": e.stemUp = true
        case "down": e.stemUp = false
        default: e.stemUp = nil
        }
        e.artics = artics
        e.staffMove = c.int("staffMove") ?? c.int("move") ?? 0
        e.arpeggio = c.has("Arpeggio")
        e.wholeMeasure = whole && c.tagName != "Chord"
        e.lyrics = c.all("Lyrics").compactMap { $0.text("text").flatMap { $0.isEmpty ? nil : $0 } }
        e.tremolo = tremolo
        return e
    }

    private func graceOf(_ c: XmlElement) -> Grace? {
        if c.has("acciaccatura") { return .acciaccatura }
        return c.children.contains { $0.tagName == "appoggiatura" || $0.tagName.hasPrefix("grace") } ? .appoggiatura : nil
    }

    private func tremoloOf(_ c: XmlElement) -> Tremolo? {
        guard let el = c.child("Tremolo") ?? c.child("TremoloTwoChord") ?? c.child("TremoloSingleChord") else { return nil }
        let sub = el.text("subtype") ?? ""
        let marks = ["8": 1, "16": 2, "32": 3, "64": 4][String(sub.dropFirst())] ?? 3
        return Tremolo(sub.hasPrefix("c") ? .start : .single, marks)
    }

    private func readNote(_ n: XmlElement) -> ScoreNote {
        let midi = n.int("pitch") ?? 60
        let ties = n.all("Spanner").filter { $0.attr("type") == "Tie" }
        defer { nextNote += 1 }
        return ScoreNote(
            id: "n\(nextNote)",
            midi: midi,
            tpc: n.int("tpc") ?? guessTpc(midi, 0),
            accidental: n.child("Accidental")?.text("subtype").flatMap(accidentalOf),
            tieStart: n.has("Tie") || ties.contains { $0.has("next") },
            // 2.x 里音符内的 endSpanner 只会是延音线的终点
            tieStop: n.has("endSpanner") || ties.contains { $0.has("prev") },
            finger: n.all("Fingering").compactMap { $0.text("text") }.first(where: isFinger),
            silent: n.text("play") == "0")
    }

    private func resolveTuplets(_ id: String?, _ defs: [String: (Tuplet, String?)]) -> [Tuplet] {
        var out: [Tuplet] = []
        var cur = id
        while let c = cur, out.count < 4 {
            guard let (t, parent) = defs[c] else { break }
            out.insert(t, at: 0)
            cur = parent
        }
        return out
    }

    private func readHarmony(_ c: XmlElement, _ staff: Int, _ tick: Int) -> HarmonyMark? {
        let src = c.child("harmonyInfo") ?? c
        guard let root = src.int("root") else { return nil }
        return HarmonyMark(staff: staff, tick: tick, rootTpc: root, bassTpc: src.int("base") ?? src.int("bass"), kind: src.text("name") ?? "")
    }

    // ---- 跨度记号 ----

    private func toSpan(_ s: RawSpan) -> Span? {
        let sub = s.el.text("subtype") ?? ""
        if s.end <= s.start { return nil }
        switch s.type {
        case "Pedal": return Span(kind: .pedal, staff: s.staff, start: s.start, end: s.end)
        case "HairPin": return Span(kind: sub == "1" || sub == "3" ? .diminuendo : .crescendo, staff: s.staff, start: s.start, end: s.end)
        case "Ottava":
            let octaves: Int
            switch sub {
            case "8va", "0", "": octaves = 1
            case "8vb", "8ba", "2": octaves = -1
            case "15ma", "1": octaves = 2
            case "15mb", "15ba", "3": octaves = -2
            case "22ma", "4": octaves = 3
            case "22mb", "22ba", "5": octaves = -3
            default: octaves = 1
            }
            return Span(kind: .ottava, staff: s.staff, start: s.start, end: s.end, octaves: octaves)
        default: return nil
        }
    }

    private func applyVoltas(_ spans: [RawSpan], _ measures: [Measure]) {
        for s in spans where s.type == "Volta" {
            let endings = Set((s.el.text("endings") ?? "").split([",", " ", "."]).compactMap { $0.trimmed.int32 })
            if endings.isEmpty { continue }
            for m in measures where m.start >= s.start - m.length + 1 && m.start < s.end && m.end > s.start { m.endings = endings }
        }
    }

    // ---- 取值 ----

    private func measureDuration(_ c: XmlElement) throws -> Int? {
        guard let d = c.child("duration") else { return nil }
        if let z = d.attr("z")?.int32, let n = d.attr("n")?.int32 {
            guard n != 0 else { throw ScoreFormatError("音符时值无效") }
            return wrap32(z * TPQ * 4) / n
        }
        let f = fraction(d.textContent.trimmed)
        return f > 0 ? f : nil
    }

    private func locationTicks(_ c: XmlElement) -> Int { fraction(c.text("fractions")) }

    private func fraction(_ s: String?) -> Int {
        guard let p = s?.split(["/"]), let a = Int(p[0].trimmed) else { return 0 }
        let b = p[safe: 1].flatMap { Int($0.trimmed) } ?? 1
        return b == 0 ? 0 : wrap32((a &* (TPQ * 4)).dividedReportingOverflow(by: b).partialValue)
    }

    private func accidentalOf(_ s: String) -> String? {
        let k = s.lowercased()
        if k.contains("doublesharp") || k.contains("sharpsharp") || k == "sharp2" { return "double-sharp" }
        if k.contains("doubleflat") || k == "flat2" { return "flat-flat" }
        if k.contains("sharp") { return "sharp" }
        if k.contains("flat") { return "flat" }
        if k.contains("natural") { return "natural" }
        return nil
    }

    private func articOf(_ s: String) -> Artic? {
        let k = s.lowercased()
        if k.contains("staccatissimo") { return .staccatissimo }
        if k.contains("staccato") || k.contains("portato") { return .staccato }
        if k.contains("tenuto") { return .tenuto }
        if k.contains("marcato") { return .marcato }
        if k.contains("accent") || k.contains("sforzato") { return .accent }
        if k.contains("fermata") { return .fermata }
        if k.contains("shorttrill") || k == "prall" { return .shortTrill }
        if k.contains("mordent") { return .mordent }
        if k.contains("turn") { return .turn }
        if k.contains("trill") { return .trill }
        return nil
    }
}

func velocityOf(_ dynamic: String) -> Int {
    switch dynamic {
    case "pppp", "ppp": 20
    case "pp": 33
    case "p": 49
    case "mp": 64
    case "mf": 80
    case "f": 96
    case "ff": 112
    case "fff", "ffff": 124
    case "sf", "sfz", "fz", "sffz", "rfz", "rf": 112
    case "fp": 96
    default: 80
    }
}

/// 拍号为零、为负或细到没有意义时，后面会除以零或死循环，直接当坏文件处理。
func checkTime(_ beats: Int, _ beatType: Int) throws {
    guard (1...1024).contains(beats), (1...1024).contains(beatType) else { throw ScoreFormatError("曲谱的拍号无效") }
}

/// 小节长度为负或长得离谱（超过 256 个全音符）时，后面会占满内存，直接当坏文件处理。
func checkLengths(_ measures: [Measure]) throws {
    guard measures.allSatisfy({ (0...(256 * 4 * TPQ)).contains($0.length) }) else { throw ScoreFormatError("曲谱里有长度无效的小节") }
}

func isFinger(_ s: String) -> Bool { ["1", "2", "3", "4", "5"].contains(s) }

func numberMeasures(_ measures: [Measure]) {
    var n = 0
    for (i, m) in measures.enumerated() {
        let pickup = i == 0 && m.length < m.nominal
        if !pickup && !m.irregular { n += 1 }
        m.number = n
    }
}
