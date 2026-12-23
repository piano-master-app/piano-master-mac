import Foundation

/// 核对时用到的修改。每个方法改完都会重新整理音符，并保证文档仍是合法的 MusicXML。
extension Score {
    public static let lengths: [(type: String, beats: Double, name: String)] = [
        ("whole", 4, "全音符"), ("half", 2, "二分"), ("quarter", 1, "四分"), ("eighth", 0.5, "八分"), ("16th", 0.25, "十六分"), ("32nd", 0.125, "三十二分"),
    ]

    public func setFinger(_ id: String, _ finger: Int?) {
        guard let e = element(id), e.has("pitch") else { return }
        for n in e.elements(forName: "notations") {
            for t in n.elements(forName: "technical") { t.remove("fingering"); if t.childCount == 0 { t.detach() } }
            if n.childCount == 0 { n.detach() }
        }
        if let finger, (1...5).contains(finger) {
            let n = e.child("notations") ?? e.place(.make("notations"), order: Order.note)
            let t = n.child("technical") ?? n.place(.make("technical"), order: Order.notations)
            t.addChild(XMLElement.make("fingering", "\(finger)"))
        }
        rebuild()
    }

    /// 上下移动几级；升降号按调号来，不带走原来的临时记号。
    public func move(_ id: String, by steps: Int) {
        guard let n = note(id), let p = n.pitch else { return }
        let d = p.diatonic + steps
        guard (5...56).contains(d) else { return }  // 钢琴的 A0 到 C8
        setPitch(id, Pitch(step: d % 7, alter: Self.keyAlter(d % 7, measures[n.measure].fifths), octave: d / 7))
    }

    public func setAlter(_ id: String, _ alter: Int) {
        guard var p = note(id)?.pitch, (-2...2).contains(alter) else { return }
        p.alter = alter
        setPitch(id, p)
    }

    func setPitch(_ id: String, _ p: Pitch) {
        guard let e = element(id), let n = note(id), let old = e.child("pitch") else { return }
        old.remove("alter")
        old.child("step")?.stringValue = Pitch.letters[p.step]
        old.child("octave")?.stringValue = "\(p.octave)"
        if p.alter != 0 { old.insertChild(XMLElement.make("alter", "\(p.alter)"), at: 1) }
        e.remove("accidental")
        untie(id)
        rebuild()
        writeAccidentals(measure: n.measure, staff: n.staff)
    }

    static func keyAlter(_ step: Int, _ fifths: Int) -> Int {
        let sharps = [3, 0, 4, 1, 5, 2, 6]
        if fifths > 0 { return sharps.prefix(fifths).contains(step) ? 1 : 0 }
        return sharps.reversed().prefix(-fifths).contains(step) ? -1 : 0
    }

    /// 补上缺的临时记号，去掉与音高矛盾的。原谱上多写的提示性记号只要不矛盾就保留。
    func writeAccidentals(measure: Int, staff: Int) {
        let names = [-2: "flat-flat", -1: "flat", 0: "natural", 1: "sharp", 2: "double-sharp"]
        var state: [Int: Int] = [:]
        let here = notes.filter { $0.measure == measure && $0.staff == staff && $0.pitch != nil }.enumerated()
            .sorted { ($0.element.onset, $0.offset) < ($1.element.onset, $1.offset) }.map(\.element)
        for n in here {
            guard let e = element(n.id), let p = n.pitch else { continue }
            let need = state[p.diatonic] ?? Self.keyAlter(p.step, measures[measure].fifths)
            if p.alter != need, !n.tiedFromPrevious {
                e.put("accidental", names[p.alter] ?? "natural", order: Order.note)
            } else if let a = e.child("accidental"), a.stringValue != names[p.alter] {
                a.detach()
            }
            if !n.tiedFromPrevious { state[p.diatonic] = p.alter }
        }
    }

    /// 改时值。同时弹的音一起改；同一小节后面的音跟着移动，另一只手不动。
    public func setLength(_ id: String, type: String, dots: Int) {
        guard let n = note(id), !n.isGrace, let base = Self.lengths.first(where: { $0.type == type })?.beats, (0...2).contains(dots) else { return }
        let beats = base * (2 - pow(0.5, Double(dots)))
        let group = chord(of: id)
        guard let first = group.first, let bar = element(first)?.parent as? XMLElement else { return }
        let ticks = Int((beats * divisions(at: n.measure)).rounded()), old = element(first)?.int("duration") ?? 0
        for m in group {
            guard let e = element(m) else { continue }
            e.child("duration")?.stringValue = "\(ticks)"
            e.child("rest")?.set("measure", nil)
            e.remove("dot", "time-modification")
            for t in e.elements(forName: "notations") { t.remove("tuplet"); if t.childCount == 0 { t.detach() } }
            e.put("type", type, order: Order.note)
            for _ in 0..<dots { e.place(.make("dot"), order: Order.note) }
        }
        shiftBackup(in: bar, after: group.last!, by: ticks - old)
        rebuild()
        rebeam(measure: n.measure, voice: n.voice)
    }

    /// 删除。和弦里的音直接去掉；单独的音变成同样长的休止符，小节长度不变。
    public func delete(_ id: String) {
        guard let n = note(id), let e = element(id) else { return }
        let group = chord(of: id)
        untie(id)
        if n.pitch == nil { return remove(rest: id) }
        if group.count > 1 {
            if group.first == id, let next = element(group[1]) {
                next.remove("chord")
                for b in e.elements(forName: "beam") { b.detach(); next.place(b, order: Order.note) }
                let slurs = e.elements(forName: "notations").flatMap { $0.elements(forName: "slur") }
                if !slurs.isEmpty {
                    let to = next.child("notations") ?? next.place(.make("notations"), order: Order.note)
                    for s in slurs { s.detach(); to.place(s, order: Order.notations) }
                }
            }
            e.detach()
        } else if n.isGrace {
            e.detach()
        } else {
            dropSlurs(e)
            e.remove("pitch", "accidental", "stem", "beam", "notations", "notehead", "tie")
            e.place(.make("rest"), order: Order.note)
        }
        rebuild()
        rebeam(measure: n.measure, voice: n.voice)
    }

    /// 删休止符：后面的音往前挪。
    private func remove(rest id: String) {
        guard let n = note(id), let e = element(id), let bar = e.parent as? XMLElement else { return }
        shiftBackup(in: bar, after: id, by: -(e.int("duration") ?? 0))
        e.detach()
        rebuild()
        rebeam(measure: n.measure, voice: n.voice)
    }

    /// 休止符变成音符，先放在谱表中间一线，再用上下键移动。
    public func fill(_ id: String) {
        guard let n = note(id), n.pitch == nil, let e = element(id) else { return }
        e.remove("rest")
        let d = n.staff == 1 ? 4 * 7 + 6 : 3 * 7 + 1
        e.place(pitchElement(Pitch(step: d % 7, alter: Self.keyAlter(d % 7, measures[n.measure].fifths), octave: d / 7)), order: Order.note)
        if n.type.isEmpty { spell(e, beats: n.beats) }
        rebuild()
        writeAccidentals(measure: n.measure, staff: n.staff)
        rebeam(measure: n.measure, voice: n.voice)
    }

    /// 在同一时刻加一个音，默认高三度。返回新音的编号。
    @discardableResult
    public func addToChord(_ id: String, steps: Int = 2) -> String? {
        guard let n = note(id), let p = n.pitch, !n.isGrace, let last = chord(of: id).last.flatMap(element), let bar = last.parent as? XMLElement,
              let e = element(id)?.copy() as? XMLElement else { return nil }
        var d = p.diatonic + steps
        let taken = Set(chord(of: id).compactMap { note($0)?.pitch?.diatonic })
        while taken.contains(d) { d += steps > 0 ? 1 : -1 }
        e.remove("chord", "beam", "notations", "accidental", "pitch", "tie")
        let new = freshID()
        e.set("id", new)
        e.place(.make("chord"), order: Order.note)
        e.place(pitchElement(Pitch(step: d % 7, alter: Self.keyAlter(d % 7, measures[n.measure].fifths), octave: d / 7)), order: Order.note)
        bar.insertChild(e, at: last.index + 1)
        rebuild()
        writeAccidentals(measure: n.measure, staff: n.staff)
        return new
    }

    /// 在后面插入一个同样长的音。用来补漏认的音。
    @discardableResult
    public func insertAfter(_ id: String) -> String? {
        guard let n = note(id), !n.isGrace, let last = chord(of: id).last, let anchor = element(last), let bar = anchor.parent as? XMLElement,
              let e = element(id)?.copy() as? XMLElement else { return nil }
        e.remove("chord", "beam", "notations", "accidental", "tie")
        let new = freshID()
        e.set("id", new)
        shiftBackup(in: bar, after: last, by: e.int("duration") ?? 0)
        bar.insertChild(e, at: anchor.index + 1)
        rebuild()
        writeAccidentals(measure: n.measure, staff: n.staff)
        rebeam(measure: n.measure, voice: n.voice)
        return new
    }

    /// 与后面同一手的同一个音之间加或去掉延音线。
    public func toggleTie(_ id: String) {
        guard let n = note(id), let p = n.pitch, let e = element(id) else { return }
        let end = (n.measure, n.onset + n.beats)
        guard let next = notes.first(where: { m in
            guard m.staff == n.staff, m.pitch == p, m.id != id else { return false }
            return (m.measure == end.0 && abs(m.onset - end.1) < 0.01) || (m.measure == end.0 + 1 && m.onset < 0.01 && end.1 > measures[n.measure].expected - 0.01)
        }), let f = element(next.id) else { return }
        if n.tiedToNext { untie(id, incoming: false) } else {
            for (x, type) in [(e, "start"), (f, "stop")] {
                x.place(.make("tie", nil, ["type": type]), order: Order.note)
                let t = x.child("notations") ?? x.place(.make("notations"), order: Order.note)
                t.place(.make("tied", nil, ["type": type]), order: Order.notations)
            }
        }
        rebuild()
    }

    private func untie(_ id: String, incoming: Bool = true) {
        guard let n = note(id), let i = index(of: id) else { return }
        func strip(_ e: XMLElement?, _ type: String) {
            guard let e else { return }
            for t in e.elements(forName: "tie") where t.value("type") == type { t.detach() }
            for x in e.elements(forName: "notations") {
                for t in x.elements(forName: "tied") where t.value("type") == type { t.detach() }
                if x.childCount == 0 { x.detach() }
            }
        }
        if n.tiedToNext {
            strip(element(id), "start")
            strip(notes[(i + 1)...].first { $0.staff == n.staff && $0.pitch == n.pitch && $0.tiedFromPrevious }.flatMap { element($0.id) }, "stop")
        }
        if incoming, n.tiedFromPrevious {
            strip(element(id), "stop")
            strip(notes[..<i].last { $0.staff == n.staff && $0.pitch == n.pitch && $0.tiedToNext }.flatMap { element($0.id) }, "start")
        }
    }

    /// 连线少了一头就不完整，两头一起去掉。
    private func dropSlurs(_ e: XMLElement) {
        let staff = e.text("staff"), order = notes.compactMap { element($0.id) }.filter { $0.text("staff") == staff }
        guard let i = order.firstIndex(where: { $0 === e }) else { return }
        for s in e.elements(forName: "notations").flatMap({ $0.elements(forName: "slur") }) {
            let number = s.value("number"), start = s.value("type") == "start"
            let rest = start ? Array(order[(i + 1)...]) : Array(order[..<i].reversed())
            for other in rest {
                let match = other.elements(forName: "notations").flatMap { $0.elements(forName: "slur") }.first { $0.value("number") == number && $0.value("type") == (start ? "stop" : "start") }
                if let match {
                    let holder = match.parent as? XMLElement
                    match.detach()
                    if holder?.childCount == 0 { holder?.detach() }
                    break
                }
            }
        }
    }

    // MARK: 整首和小节

    /// 改调号（整首）。没写临时记号的音跟着新调号走，写了的保持原样。
    public func setKey(_ fifths: Int) {
        guard (-7...7).contains(fifths), !measures.isEmpty else { return }
        for (i, m) in measures.enumerated() {
            for staff in Set(notes.map(\.staff)) {
                var state: [Int: Int] = [:]
                for n in notes.filter({ $0.measure == i && $0.staff == staff && $0.pitch != nil }).sorted(by: { $0.onset < $1.onset }) {
                    guard var p = n.pitch, let e = element(n.id), let old = e.child("pitch") else { continue }
                    if e.has("accidental") || state[p.diatonic] != nil { state[p.diatonic] = p.alter; continue }
                    guard p.alter == Self.keyAlter(p.step, m.fifths) else { continue }
                    p.alter = Self.keyAlter(p.step, fifths)
                    old.remove("alter")
                    if p.alter != 0 { old.insertChild(XMLElement.make("alter", "\(p.alter)"), at: 1) }
                }
            }
        }
        for (i, bar) in bars.enumerated() {
            for a in bar.elements(forName: "attributes") { if i > 0 { a.remove("key") } }
        }
        let a = attributes()
        a.remove("key")
        let k = XMLElement.make("key"); k.addChild(XMLElement.make("fifths", "\(fifths)"))
        a.place(k, order: Order.attributes)
        rebuild()
        for i in measures.indices { for s in Set(notes.map(\.staff)) { writeAccidentals(measure: i, staff: s) } }
        rebuild()
    }

    /// 改拍号（整首）。不动音符，长度对不上的小节会在检查里列出来。
    public func setTime(_ beats: Int, _ beatType: Int) {
        guard beats > 0, [1, 2, 4, 8, 16, 32].contains(beatType) else { return }
        for (i, bar) in bars.enumerated() where i > 0 { for a in bar.elements(forName: "attributes") { a.remove("time") } }
        let a = attributes()
        a.remove("time")
        let t = XMLElement.make("time")
        t.addChild(XMLElement.make("beats", "\(beats)")); t.addChild(XMLElement.make("beat-type", "\(beatType)"))
        a.place(t, order: Order.attributes)
        rebuild()
        for i in measures.indices { for v in Set(notes.map(\.voice)) { rebeam(measure: i, voice: v) } }
    }

    public func setRepeat(_ measure: Int, start: Bool, on: Bool) {
        guard bars.indices.contains(measure) else { return }
        let bar = bars[measure], side = start ? "left" : "right", direction = start ? "forward" : "backward"
        var line = bar.elements(forName: "barline").first { ($0.value("location") ?? "right") == side }
        for r in line?.elements(forName: "repeat") ?? [] { r.detach() }
        if on {
            if line == nil {
                line = .make("barline", nil, ["location": side])
                bar.insertChild(line!, at: start ? 0 : bar.childCount)
            }
            line!.put("bar-style", start ? "heavy-light" : "light-heavy", order: Order.barline)
            line!.place(.make("repeat", nil, ["direction": direction]), order: Order.barline)
        } else if line?.child("ending") == nil {
            line?.detach()
        }
        rebuild()
    }

    public func deleteMeasure(_ i: Int) {
        guard bars.count > 1, bars.indices.contains(i) else { return }
        for id in notes.filter({ $0.measure == i }).map(\.id) { untie(id); if let e = element(id) { dropSlurs(e) } }
        let bar = bars[i]
        // 谱号、调号、拍号写在被删的小节里时，挪到下一小节
        if i + 1 < bars.count, let a = bar.elements(forName: "attributes").first {
            let next = bars[i + 1]
            if let b = next.elements(forName: "attributes").first {
                for e in a.parts where !b.parts.contains(where: { $0.name == e.name && $0.value("number") == e.value("number") }) { e.detach(); b.place(e, order: Order.attributes) }
            } else { a.detach(); next.insertChild(a, at: 0) }
        }
        bar.detach()
        renumber(); rebuild()
    }

    /// 在后面加一个空小节，两只手各放一个整小节休止符。
    public func insertMeasure(after i: Int) {
        guard bars.indices.contains(i), let part = parts.first else { return }
        let bar = XMLElement.make("measure", nil, ["number": "0"]), m = measures[i]
        let ticks = Int((m.expected * divisions(at: i)).rounded()), staves = Set(notes.map(\.staff)).sorted()
        for (k, s) in (staves.isEmpty ? [1] : staves).enumerated() {
            if k > 0 { let b = XMLElement.make("backup"); b.addChild(XMLElement.make("duration", "\(ticks)")); bar.addChild(b) }
            let n = XMLElement.make("note")
            n.addChild(XMLElement.make("rest", nil, ["measure": "yes"])); n.addChild(XMLElement.make("duration", "\(ticks)"))
            n.addChild(XMLElement.make("voice", s == 1 ? "1" : "5")); n.addChild(XMLElement.make("staff", "\(s)"))
            bar.addChild(n)
        }
        part.insertChild(bar, at: bars[i].index + 1)
        renumber(); rebuild()
    }

    // MARK: 内部

    /// 同一个声部、同一时刻的所有音，按文档顺序。
    public func chord(of id: String) -> [String] {
        guard let n = note(id), let at = index(of: id) else { return [] }
        if n.isGrace { return [id] }
        var first = at, last = at
        while first > 0, notes[first].isChordMember { first -= 1 }
        while last + 1 < notes.count, notes[last + 1].isChordMember, notes[last + 1].measure == n.measure { last += 1 }
        return notes[first...last].map(\.id)
    }

    func divisions(at measure: Int) -> Double {
        for bar in bars.prefix(measure + 1).reversed() {
            if let d = bar.elements(forName: "attributes").compactMap({ $0.int("divisions") }).last { return Double(d) }
        }
        return 24
    }

    private func attributes() -> XMLElement {
        let bar = bars[0]
        if let a = bar.child("attributes") { return a }
        let a = XMLElement.make("attributes"); bar.insertChild(a, at: 0); return a
    }

    private func freshID() -> String {
        var i = notes.count
        while note("n\(i)") != nil { i += 1 }
        return "n\(i)"
    }

    private func pitchElement(_ p: Pitch) -> XMLElement {
        let e = XMLElement.make("pitch")
        e.addChild(XMLElement.make("step", Pitch.letters[p.step]))
        if p.alter != 0 { e.addChild(XMLElement.make("alter", "\(p.alter)")) }
        e.addChild(XMLElement.make("octave", "\(p.octave)"))
        return e
    }

    private func spell(_ e: XMLElement, beats: Double) {
        for l in Self.lengths { for dots in 0...1 where abs(l.beats * (dots == 1 ? 1.5 : 1) - beats) < 0.01 {
            e.put("type", l.type, order: Order.note)
            if dots == 1 { e.place(.make("dot"), order: Order.note) }
            return
        } }
    }

    /// 一只手变长或变短后，回到小节开头的那一步要跟着改，另一只手才不会错位。
    private func shiftBackup(in bar: XMLElement, after id: String, by ticks: Int) {
        guard ticks != 0, let e = element(id) else { return }
        for x in bar.parts where x.index > e.index && x.name == "backup" {
            x.child("duration")?.stringValue = "\(max(0, (x.int("duration") ?? 0) + ticks))"
            return
        }
    }

    /// 按拍重新连符杠。只动改过的声部，别处保持原谱的连法。
    func rebeam(measure: Int, voice: String) {
        let m = measures[measure], group = m.beatType == 8 && m.beats % 3 == 0 ? 1.5 : 1.0
        let line = notes.filter { $0.measure == measure && $0.voice == voice && !$0.isChordMember && !$0.isGrace }
        func flags(_ n: Note) -> Int { n.pitch == nil ? 0 : ["eighth": 1, "16th": 2, "32nd": 3][n.type] ?? 0 }
        for n in notes where n.measure == measure && n.voice == voice { element(n.id)?.remove("beam") }
        var i = 0
        while i < line.count {
            let beat = (line[i].onset / group + 1e-6).rounded(.down)
            var j = i
            while j < line.count, flags(line[j]) > 0, (line[j].onset / group + 1e-6).rounded(.down) == beat { j += 1 }
            let run = Array(line[i..<j])
            if run.count > 1 {
                for level in 1...3 {
                    for (k, n) in run.enumerated() where flags(n) >= level {
                        let before = k > 0 && flags(run[k - 1]) >= level, after = k + 1 < run.count && flags(run[k + 1]) >= level
                        let word = before && after ? "continue" : before ? "end" : after ? "begin" : k > 0 ? "backward hook" : "forward hook"
                        element(n.id)?.place(.make("beam", word, ["number": "\(level)"]), order: Order.note)
                    }
                }
            }
            i = max(j, i + 1)
        }
    }
}
