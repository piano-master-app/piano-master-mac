import XCTest
@testable import PracticeKit

/// 与安卓端导出的结果逐项核对。数据怎么生成见 docs/practice-content.md。
final class VectorTests: XCTestCase {
    static let content = try! Content.load(from: repo.appendingPathComponent("Resources/content"))
    private var content: Content { Self.content }
    private static let importers = try! readJSON("docs/practice-vectors/importers.json") as! [[String: Any]]
    private static let logic = try! readJSON("docs/practice-vectors/logic.json") as! [String: Any]
    private func logic(_ key: String) -> [Any] { Self.logic[key] as! [Any] }

    // ---- 内置曲目、课程曲谱：从导出的 MusicXML 读回来，结果要与安卓端直接构造的一样 ----

    func testPieces() throws {
        let rows = try readJSON("docs/practice-vectors/pieces.json") as! [[String: Any]]
        XCTAssertEqual(rows.count, 41)
        for r in rows {
            let id = r["name"] as! String, s = try content.sheet(id), t = Timeline.of(s)
            check(id, r, ["name": id, "title": s.title, "composer": s.composer, "timeline": dump(t), "fingers": dumpFingers(t), "difficulty": Difficulty.of(s, t), "path": dumpPath(s, t, r["path"])])
        }
    }

    /// 课程数据读进来没有丢字段；每份曲谱都有人用，用到的曲谱都在。
    func testContentIsComplete() throws {
        func sorted(_ v: Any) -> Any {
            if let a = v as? [Any] { return a.map(sorted) }
            guard var d = v as? [String: Any] else { return v }
            for (k, x) in d { d[k] = k == "hands" ? (x as! [String]).sorted() : sorted(x) }
            return d
        }
        func encoded<T: Encodable>(_ v: T) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(v)) }
        check("课程", sorted(try readJSON("Resources/content/lessons.json")), sorted(try encoded(content.units)))
        check("曲目", try readJSON("Resources/content/songs.json"), try encoded(content.songs))
        XCTAssertEqual([content.units.count, content.allLessons.count, content.songs.count], [8, 23, 29])
        let used = content.songs.map(\.score) + content.allLessons.flatMap(\.steps).compactMap { if case .play(let p) = $0 { p.score } else { nil } }
        let files = try FileManager.default.contentsOfDirectory(atPath: repo.appendingPathComponent("Resources/content/scores").path).filter { $0.hasSuffix(".musicxml") }
        XCTAssertEqual(Set(used.map { $0 + ".musicxml" }), Set(files))
    }

    /// 每首曲目、每个弹奏步骤都能从头弹到尾，全部按对时准确率是 100%。
    func testEverythingIsPlayable() throws {
        let steps = content.allLessons.flatMap(\.steps).compactMap { if case .play(let p) = $0 { p } else { nil } }
        for (file, hands) in content.songs.map({ ($0.score, Set(Hand.allCases)) }) + steps.map({ ($0.score, $0.hands) }) {
            let s = PracticeSession(Timeline.of(try content.sheet(file)), PracticeConfig(hands: hands))
            for _ in 0..<20_000 where !s.finished { for n in s.expected() { _ = s.press(n.midi) }; _ = s.advance(50) }
            XCTAssertTrue(s.finished, file)
            XCTAssertEqual(s.result().percent, 100, file)
        }
    }

    // ---- 导入 ----

    func testImporters() throws {
        for r in Self.importers {
            let id = r["name"] as! String
            let data = Data(base64Encoded: r["data"] as! String)!
            let result = Result { try ScoreImporter.load(data, fileName: r["file"] as! String, partIndex: r["part"] as? Int) }
            if let message = r["error"] as? String {
                switch result {
                case .success: XCTFail("差异 \(id) 应当报错：\(message)")
                case .failure(let e): XCTAssertEqual(e.localizedDescription, message, "差异 \(id)")
                }
                continue
            }
            let s = try result.get(), t = Timeline.of(s)
            check(id, r["score"], dump(s))
            check(id, r["timeline"], dump(t))
            check(id, r["fingers"], dumpFingers(t))
            check(id, r["difficulty"], Difficulty.of(s, t))
            check(id, r["path"], dumpPath(s, t, r["path"]))
            // 自带实体定义的文件走另一条路，元素之间的空白不保留，其余相同
            let loose = String(decoding: data.prefix(1000), as: UTF8.self).contains("<!ENTITY")
            func text(_ x: String) -> String { loose ? x.replacingOccurrences(of: ">\\s+<", with: "><", options: .regularExpression) : x }
            checkText(id + " 排版", text(r["xml"] as! String), steady(s.engravingXML))
            checkText(id + " 带指法", text(r["fingersXml"] as! String), steady(withFingers(s, t)))
            let back = try MusicXMLParser().parse(Data(s.engravingXML.utf8))
            check(id + " 写出再读入", r["back"], dump(back))
            check(id + " 写出再读入", r["backTimeline"], dump(Timeline.of(back)))
        }
    }

    // ---- 练习过程 ----

    private func timeline(_ r: [String: Any]) throws -> Timeline {
        if let s = r["score"] as? String { return Timeline.of(try content.sheet(s)) }
        let i = Self.importers.first { $0["name"] as? String == r["input"] as? String }!
        return Timeline.of(try ScoreImporter.load(Data(base64Encoded: i["data"] as! String)!, fileName: i["file"] as! String, partIndex: i["part"] as? Int))
    }

    private func result(_ r: RunResult) -> [Any?] {
        [r.expected, r.hit, r.perfect, r.wrong, r.early, r.late, r.speed, r.accuracy, r.percent, r.stars, r.weakest().map { [$0.lowerBound, $0.upperBound] },
         r.measures.map { [$0.written, $0.number, $0.expected, $0.hit, $0.wrong, $0.accuracy] as [Any?] }]
    }

    func testSessions() throws {
        let rows = try readJSON("docs/practice-vectors/sessions.json") as! [[String: Any]]
        XCTAssertGreaterThan(rows.count, 25)
        for r in rows {
            let c = r["config"] as! [String: Any]
            let loop = (c["loop"] as? [Int]).map { $0[0]...$0[1] }
            let config = PracticeConfig(
                mode: PracticeMode(rawValue: c["mode"] as! String)!, hands: Set((c["hands"] as! [String]).map { Hand(rawValue: $0)! }), speed: c["speed"] as! Double, loop: loop,
                once: c["once"] as! Bool, from: c["from"] as! Int, accompany: c["accompany"] as! Bool, countInBeats: c["countIn"] as! Int, autoSpeedUp: c["autoSpeedUp"] as! Bool,
                targetSpeed: c["targetSpeed"] as! Double, anyPitch: c["anyPitch"] as! Bool, latencyMs: c["latency"] as! Double)
            let s = PracticeSession(try timeline(r), config)
            var log: [[Any?]] = []
            var calls = 0
            func note(_ events: [SessionEvent], _ state: Bool) {
                if events.isEmpty && !state { return }
                var turned = false
                var rows = events.map { e -> [Any?] in
                    switch e {
                    case .playNote(let n): return ["on", n.index]
                    case .stopNote(let n): return ["off", n.index]
                    case .pedal(let d): return ["pedal", d ? 1 : 0]
                    case .click(let d): return ["click", d ? 1 : 0]
                    case .judged(let n, let j, let d): return ["judged", n.index, j.rawValue, d]
                    case .wrong(let m, let x): return ["wrong", m, x]
                    case .stepChanged(let i): return ["step", i]
                    case .loopRestarted(let r, let v): turned = true; return ["loop", result(r), v]
                    case .finished(let r): turned = true; return ["end", result(r)]
                    }
                }
                if config.mode == .wait {
                    // 安卓端等待模式里同时按对几个音时先后不固定，导出时排过序
                    let judged = rows.filter { $0[0] as? String == "judged" }.sorted { ($0[1] as! Int) < ($1[1] as! Int) }
                    rows = judged + rows.filter { $0[0] as? String != "judged" }
                }
                if state || turned {
                    rows.append(["state", s.position, s.currentStep, s.cursorStep, s.countInRemaining, s.missesOnStep, s.config.speed, config.mode == .wait ? s.expected().map(\.index).sorted() : s.expected().map(\.index), s.finished ? 1 : 0])
                }
                log.append([calls, rows])
            }
            note([], true)
            for a in r["actions"] as! [[NSNumber]] {
                switch a[0].intValue {
                case 0: for _ in 0..<a[2].intValue { let e = s.advance(a[1].doubleValue); calls += 1; note(e, calls % 40 == 0) }
                case 1: let e = s.press(a[1].intValue); calls += 1; note(e, true)
                default: s.setSpeed(a[1].doubleValue); calls += 1; note([], true)
                }
            }
            check("练习“\(r["name"]!)”", r["log"], log)
        }
    }

    // ---- 建议、每日计划 ----

    func testAdvice() {
        for (i, x) in logic("advice").enumerated() {
            let r = x as! [String: Any]
            let m = (r["measures"] as! [[Int]]).map { MeasureResult(written: $0[0], number: $0[1], expected: $0[2], hit: $0[3], wrong: $0[4]) }
            func sum(_ f: (MeasureResult) -> Int) -> Int { m.reduce(0) { $0 + f($1) } }
            let run = RunResult(expected: sum(\.expected), hit: sum(\.hit), perfect: sum(\.hit), wrong: sum(\.wrong), early: r["early"] as! Int, late: r["late"] as! Int, measures: m, speed: r["speed"] as! Double)
            let n = NextStep.after(run, PracticeMode(rawValue: r["mode"] as! String)!) { $0 + 1 }
            let (kind, value): (String, Any?)
            switch n {
            case .slowDown(let v, _): (kind, value) = ("SlowDown", v)
            case .speedUp(let v, _): (kind, value) = ("SpeedUp", v)
            case .tryTempo(let v, _): (kind, value) = ("TryTempo", v)
            case .fixMeasures(let w, _): (kind, value) = ("FixMeasures", [w.lowerBound, w.upperBound])
            case .backToWait: (kind, value) = ("BackToWait", nil)
            case .nothingHeard: (kind, value) = ("NothingHeard", nil)
            case .done: (kind, value) = ("Done", nil)
            }
            check("建议 \(i)", [r["percent"], r["stars"], r["weakest"], r["kind"], r["value"], r["advice"]] as [Any?],
                  [run.percent, run.stars, run.weakest().map { [$0.lowerBound, $0.upperBound] }, kind, value, n.advice] as [Any?])
        }
    }

    func testDailyPlans() {
        let ids = content.allLessons.map(\.id)
        for (i, x) in logic("plans").enumerated() {
            let r = x as! [String: Any]
            let n = r["done"] as! Int, done = n >= 0 ? Set(ids.prefix(n)) : Set(ids.suffix(-n))
            let level = Level(name: r["level"] as? String)!
            let plan = DailyPlan.build(
                level: level, minutes: r["minutes"] as! Int, today: r["today"] as! Int, done: done,
                learned: (r["learned"] as! [[Any]]).map { Learned(lesson: $0[0] as! String, day: $0[1] as! Int, round: $0[2] as! Int) },
                pieces: (r["pieces"] as! [[String]]).map { (id: $0[0], title: $0[1], next: $0[2]) }, lessons: content.lessons,
                courses: (r["courses"] as! [[String]]).map { CourseNext(lesson: $0[0], title: $0[1], course: $0[2]) })
            check("计划 \(i)", r["plan"], plan.map { [$0.kind.name, $0.target, $0.title, $0.reason, $0.minutes, $0.key] as [Any?] })
            check("下一课 \(i)", r["next"], DailyPlan.nextLessons(level: level, done: done, lessons: content.lessons).prefix(3).map(\.id))
        }
        for x in logic("due") as! [[Int]] { XCTAssertEqual(DailyPlan.due(Learned(lesson: "x", day: 10, round: x[0]), today: 10 + x[1]), x[2] == 1, "差异 复习 \(x)") }
        for (id, title) in DailyPlan.WARMUPS { XCTAssertEqual(content.song(id)?.title, title) }
    }

    // ---- 反复展开、名称与其他小项 ----

    func testRepeatOrders() {
        for (i, x) in logic("orders").enumerated() {
            let r = x as! [String: Any]
            let ms = (r["measures"] as! [[Any]]).enumerated().map { i, v -> Measure in
                let m = Measure(index: i, start: i * TPQ * 4, length: TPQ * 4, beats: 4, beatType: 4, fifths: 0)
                func on(_ k: Int) -> Bool { v[k] as! Int == 1 }
                m.startRepeat = on(0); m.endRepeat = v[1] as! Int; m.endings = Set(v[2] as! [Int]); m.segno = on(3); m.coda = on(4); m.toCoda = on(5); m.fine = on(6)
                if let j = v[7] as? [Any] { m.jump = Jump(text: "", toSegno: j[0] as! Int == 1, until: ["END": .end, "FINE": .fine, "CODA": .coda][j[1] as! String]!, playRepeats: j[2] as! Int == 1) }
                return m
            }
            check("展开 \(i)", r["order"], RepeatExpander.expand(ms))
        }
    }

    func testNames() {
        for x in logic("chords") as! [[Any]] {
            let bass = x[0] as! Int, mask = x[1] as! Int
            check("和弦 \(x)", x[2], ChordNames.of((0..<12).filter { mask >> $0 & 1 == 1 }.map { bass + $0 }))
        }
        // 数据里只存了认得出的和弦，其余都应当没有名字
        let known = Set((logic("chords") as! [[Any]]).map { "\($0[0]):\($0[1])" })
        for mask in 0..<4096 where mask & 1 == 1 && (2...6).contains(mask.nonzeroBitCount) {
            for bass in [48, 55, 70] where !known.contains("\(bass):\(mask)") { XCTAssertNil(ChordNames.of((0..<12).filter { mask >> $0 & 1 == 1 }.map { bass + $0 })) }
        }
        check("音名", logic("names"), (0...127).map { [$0, ChordNames.pitchName($0), Naming.letter.of($0), Naming.solfege.of($0)] as [Any?] })
        check("写法", logic("spelling"), (-7...7).flatMap { f in (21...108).map { m -> [Any?] in let t = guessTpc(m, f), s = spell(m, t); return [f, m, t, String(s.step), s.alter, s.octave] } })
        check("起点", logic("levels"), Level.allCases.map { [$0.name, $0.label, $0.note, $0.firstLesson] })
        check("音名写法", logic("namings"), Naming.allCases.map { [$0.name, $0.label] })
        check("台阶", logic("stages"), Stage.Kind.allCases.map { [$0.rawValue, $0.label, $0.tip] })
        check("谱号", logic("clefs"), (logic("clefs") as! [[Any]]).map { x -> [Any?] in let c = Clef.ofMuseScore(x[0] as! String); return [x[0], kotlinName(c), c.sign, c.line, c.octave] })
        XCTAssertNil(Level(name: nil)); XCTAssertNil(Naming(name: "没有")); XCTAssertEqual(PlanItem.Kind(name: "REVIEW"), .review)
    }

    func testSmallLogic() {
        for x in logic("latency") as! [[String: Any]] { check("延迟 \(x["deltas"]!)", x["value"], latencyFrom(x["deltas"] as! [Double])) }
        for x in logic("streams") as! [[String: Any]] {
            var log: [[Any?]] = []
            let m = MidiStream { e in
                switch e {
                case .noteOn(let n, let v): log.append(["on", n, v])
                case .noteOff(let n): log.append(["off", n])
                case .sustain(let d): log.append(["pedal", d ? 1 : 0])
                }
            }
            for p in x["packets"] as! [[Int]] { m.feed(p.map { UInt8($0) }) }
            check("MIDI 数据", x["log"], log)
        }
        let ids = content.allLessons.map(\.id)
        for x in logic("recommended") as! [[String: Any]] {
            let songs = content.recommended(lessons: Set(ids.prefix(x["done"] as! Int)), finished: ["mary", "ode"], level: Level(name: x["level"] as? String)!)
            check("推荐 \(x["level"]!) \(x["done"]!)", x["songs"], songs.map(\.id))
        }
        for x in logic("nextLesson") as! [[Any]] { check("下一课 \(x[0])", x[1], content.next(after: x[0] as! String)?.id) }
    }

    // ---- 比较方法本身、坏文件 ----

    func testDifferenceFindsMistakes() throws {
        let r = (try readJSON("docs/practice-vectors/pieces.json") as! [[String: Any]])[0], t = r["timeline"] as! [String: Any]
        XCTAssertNil(difference(t, dump(Timeline.of(try content.sheet(r["name"] as! String)))))
        for (key, at, field) in [("notes", 3, 0), ("notes", 5, 4), ("steps", 2, 1), ("beats", 4, 1), ("measures", 1, 3)] {
            var bad = t, rows = t[key] as! [[Any]]
            rows[at][field] = (rows[at][field] as! Double) + 0.001
            bad[key] = rows
            XCTAssertNotNil(difference(bad, t))
            bad[key] = Array(rows.dropLast())
            XCTAssertNotNil(difference(bad, t))
        }
        XCTAssertNotNil(difference(["a": nil] as [String: Any?], ["a": 0])); XCTAssertNotNil(difference("a", "b")); XCTAssertNotNil(difference([1], ["1"]))
    }

    /// 改坏的文件只许报错，不许崩溃。随机数固定，每次改法相同；TEST_RUNNER_PM_DAMAGED=<次数> 可以多试一些。
    func testDamagedFilesDoNotCrash() {
        var seed: UInt64 = 20_261_223
        func random(_ n: Int) -> Int { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int((seed >> 33) % UInt64(n)) }
        let odd = ["0", "-1", "-7", "1", "3", "999", "65535", "2147483647", "-2147483648", "99999999999999999999", "1e30", "0/0", "-3/4", "x", ""]
        var readable = 0, total = 0
        let rounds = ProcessInfo.processInfo.environment["PM_DAMAGED"].flatMap(Int.init) ?? 60
        for r in Self.importers where r["error"] == nil {
            let original = [UInt8](Data(base64Encoded: r["data"] as! String)!), binary = !(r["file"] as! String).contains("x") || original.starts(with: [0x50, 0x4B])
            // 文字格式里所有数字的位置
            var numbers: [Range<Int>] = []
            var i = 0
            while i < original.count {
                var j = i
                while j < original.count, (48...57).contains(original[j]) { j += 1 }
                if j > i { numbers.append(i..<j) }
                i = max(j, i + 1)
            }
            for round in 0..<(original.count < 1500 ? rounds / 4 : rounds) {
                var b = original
                if binary || round % 5 == 4 {
                    for _ in 0...random(4) { b[random(b.count)] = UInt8(random(256)) }
                    if round % 3 == 0 { b.removeSubrange(random(b.count)...) }
                } else {
                    let picked = Set((0...random(3)).map { _ in random(numbers.count) }).sorted(by: >)
                    for n in picked { b.replaceSubrange(numbers[n], with: Array(odd[random(odd.count)].utf8)) }
                }
                total += 1
                guard let s = try? ScoreImporter.load(Data(b), fileName: r["file"] as! String, partIndex: r["part"] as? Int) else { continue }
                readable += 1
                let t = Timeline.of(s)
                _ = Fingering.keyPoints(t, Fingering.recommend(t))
                _ = Difficulty.of(s, t)
                _ = LearningPath.of(s, t).next([])
                _ = withFingers(s, t)
                for mode in PracticeMode.allCases {
                    let p = PracticeSession(t, PracticeConfig(mode: mode, loop: 1...3, countInBeats: 2))
                    for k in 0..<30 { _ = p.advance(100); _ = p.press(p.expected().first?.midi ?? 60 + k % 5); _ = p.countInRemaining }
                }
            }
        }
        print("改坏 \(total) 份，其中 \(readable) 份仍能读出内容")
        XCTAssertGreaterThan(readable, total / 3)
    }

    // ---- 真实曲谱：TEST_RUNNER_PM_REAL_SCORES=<目录>，先用安卓端导出 build/real-vectors ----

    func testRealScores() throws {
        guard let dir = ProcessInfo.processInfo.environment["PM_REAL_SCORES"], !dir.isEmpty else { throw XCTSkip("没有指定 PM_REAL_SCORES") }
        let vectors = repo.appendingPathComponent("build/real-vectors")
        let names = try FileManager.default.contentsOfDirectory(atPath: vectors.path).filter { $0.hasSuffix(".json") && !$0.hasSuffix(".back.json") }.sorted().map { String($0.dropLast(5)) }
        XCTAssertFalse(names.isEmpty)
        var slowest: [String: Double] = [:]
        func time<T>(_ what: String, _ f: () throws -> T) rethrows -> T { let t0 = Date(); defer { slowest[what] = max(slowest[what] ?? 0, Date().timeIntervalSince(t0)) }; return try f() }
        for n in names {
            func text(_ suffix: String) throws -> String { try String(contentsOf: vectors.appendingPathComponent(n + suffix), encoding: .utf8) }
            let r = try readJSON("build/real-vectors/\(n).json") as! [String: Any], id = n + " " + (r["file"] as! String)
            let data = try Data(contentsOf: URL(fileURLWithPath: dir).appendingPathComponent(r["file"] as! String))
            let s = try time("导入") { try ScoreImporter.load(data, fileName: r["file"] as! String) }, t = time("时间轴") { Timeline.of(s) }
            _ = time("排版用的 MusicXML") { s.engravingXML }
            _ = time("推荐指法") { Fingering.recommend(t) }
            check(id, r["score"], dump(s))
            check(id, r["timeline"], dump(t))
            check(id, r["fingers"], dumpFingers(t))
            check(id, r["difficulty"], Difficulty.of(s, t))
            check(id, r["path"], dumpPath(s, t, r["path"]))
            checkText(id + " 排版", try text(".xml"), steady(s.engravingXML))
            checkText(id + " 带指法", try text(".fingers.xml"), steady(withFingers(s, t)))
            // 自己写出的 MusicXML 再读回来：既要和安卓端一致，演奏内容也要和原来一样
            let back = try MusicXMLParser().parse(Data(s.engravingXML.utf8)), bt = Timeline.of(back)
            let rb = try readJSON("build/real-vectors/\(n).back.json") as! [String: Any]
            check(id + " 写出再读入", rb["score"], dump(back))
            check(id + " 写出再读入", rb["timeline"], dump(bt))
            checkText(id + " 写出再读入带指法", try text(".back.xml"), steady(withFingers(back, bt)))
            if let d = samePlaying(t, bt) { XCTFail("差异 \(id) 写出再读入后演奏内容变了\(d)") }
        }
        print("真实曲谱核对 \(names.count) 份。单份最慢（秒）：" + slowest.sorted { $0.key < $1.key }.map { "\($0.key) \(String(format: "%.2f", $0.value))" }.joined(separator: "，"))
    }

    /// 自己弹颤音时来回弹到的邻音不算错，别的音照样算错；示范时每一下都有起有止。
    func testPlayingOrnaments() throws {
        let row = (try readJSON("docs/practice-vectors/importers.json") as! [[String: Any]]).first { $0["name"] as? String == "musicxml-expression" }!
        let t = Timeline.of(try ScoreImporter.load(Data(base64Encoded: row["data"] as! String)!, fileName: "a.musicxml"))
        let n = t.notes.first { !$0.strokes.isEmpty }!
        var c = PracticeConfig(); c.mode = .tempo; c.hands = [n.hand]
        let p = PracticeSession(t, c)
        while p.position < n.startMs { _ = p.advance(5) }
        func wrong(_ e: [SessionEvent]) -> Int { e.filter { if case .wrong = $0 { true } else { false } }.count }
        XCTAssertEqual(wrong(p.press(n.midi) + p.press(n.strokes[1].midi) + p.press(n.midi) + p.press(n.strokes[1].midi)), 0)
        XCTAssertEqual(wrong(p.press(30)), 1)
        c.mode = .listen
        let q = PracticeSession(t, c); var on = 0, off = 0
        while !q.finished { for e in q.advance(5) { if case .playNote = e { on += 1 }; if case .stopNote = e { off += 1 } } }
        XCTAssertGreaterThan(on, t.notes.filter { $0.hand == n.hand }.count + 20); XCTAssertEqual(on, off)
    }
}
