import XCTest
@testable import PracticeKit

/// 课包：与安卓端导出的 courses.json 逐项核对。
final class CourseTests: XCTestCase {
    private let content = try! Content.load(from: repo.appendingPathComponent("Resources/content"))
    private lazy var vectors = try! readJSON("docs/practice-vectors/courses.json") as! [String: Any]

    private func dump(_ l: Lesson, _ p: CoursePack) throws -> [String: Any?] {
        func hands(_ h: Set<Hand>) -> [String] { Hand.allCases.filter(h.contains).map(\.rawValue) }
        func flag(_ b: Bool) -> Int { b ? 1 : 0 }
        return ["id": l.id, "title": l.title, "goal": l.goal, "piece": l.piece, "review": l.reviewSteps.map(\.title), "steps": try l.steps.map { s -> [Any?] in
            switch s {
            case .info(let s): return ["info", s.title, s.text, s.keys.map { [$0.midi, $0.label, $0.hand.rawValue] as [Any?] }, s.staff, s.picture?.rawValue, s.checks, try s.score.map { k in let m = try p.sheet(k); return [m.title, m.range(of: s.measures).map { [$0.lowerBound, $0.upperBound] }] as [Any?] }, s.measures.map { [$0.lowerBound, $0.upperBound] }]
            case .tryKeys(let s): return ["tryKeys", s.title, s.text, s.count]
            case .findKeys(let s): return ["findKeys", s.title, s.prompts.map { [$0.text, $0.midi, flag($0.anyOctave)] as [Any?] }]
            case .readNotes(let s): return ["readNotes", s.title, s.pool, s.count, flag(s.hints)]
            case .play(let s):
                let m = try p.sheet(s.score)
                return ["play", s.title, s.text, hands(s.hands), s.mode.rawValue, flag(s.anyPitch), s.passPercent, s.view.rawValue, s.speed, s.measures.map { [$0.lowerBound, $0.upperBound] },
                        [m.title, m.composer, m.noteCount, m.range(of: s.measures).map { [$0.lowerBound, $0.upperBound] }] as [Any?]]
            }
        }]
    }

    func testPacks() throws {
        for r in vectors["packs"] as! [[String: Any]] {
            let name = r["name"] as! String, data = Data(base64Encoded: r["data"] as! String)!
            do {
                let p = try CoursePack.read(data); try p.verify()
                XCTAssertNil(r["error"], "\(name) 应该被拒绝：\(r["error"] ?? "")")
                XCTAssertTrue(CoursePack.matches(data))
                let i = p.info
                check("课包 \(name)", r["info"], [i.id, i.title, i.author, i.about, i.credits, i.units.map(\.title)] as [Any?])
                check("课 \(name)", r["lessons"], try p.lessons.map { try dump($0, p) })
                check("下一课 \(name)", r["next"], p.next(after: p.lessons[0].id)?.id)
                check("讲解 \(name)", r["explanations"], i.lessons.map(\.explanation))
                check("改讲解 \(name)", r["explained"], ["新的讲解", ""].map { t in i.lessons.map { l -> [JSONObject] in var l = l; l.explanation = t; return l.steps } })
            } catch let e as ScoreFormatError { XCTAssertEqual(r["error"] as? String, e.message, name) }
        }
    }

    func testMadeLessons() throws {
        for r in vectors["made"] as! [[String: Any]] {
            let id = r["score"] as! String, song = content.song(id)!
            let l = CourseMaker.lesson("7", title: song.title, goal: "目标", text: id == "buns" ? "" : "先看右手。", sheet: try content.sheet(song.score))
            check("生成 \(id)", r["lesson"], ["id": l.id, "title": l.title, "goal": l.goal, "steps": l.steps] as [String: Any?])
        }
    }

    func testBuiltinCourse() throws {
        let p = try content.pack(generator: "测试")
        try p.verify()
        XCTAssertEqual(p.lessons.map(\.title), content.allLessons.map(\.title))
        XCTAssertEqual(p.lessons.map { $0.steps.map(\.title) }, content.allLessons.map { $0.steps.map(\.title) })
        let items = try p.contents()
        XCTAssertEqual(items[0].name, "mimetype"); XCTAssertEqual(items.count, 2 + p.info.scores.count)
        let ids = p.lessons.map(\.id)
        XCTAssertEqual([p.upNext(done: [], touched: [:]), p.upNext(done: [ids[3]], touched: [ids[3]: 5]), p.upNext(done: Set(ids.dropFirst()), touched: [ids[3]: 9, ids[1]: 2]), p.upNext(done: Set(ids), touched: [:])].map { $0?.id }, [ids[0], ids[4], ids[0], nil])
        // 去掉一课，它独用的曲谱不再写出
        var i = p.info; i.units = [i.units[0]]
        XCTAssertEqual(try p.edited(i).contents().count, 3)
        let free = CourseMaker.freeKeys(i); XCTAssertEqual([free.next(), free.next()], ["1", "2"])
    }

    /// 检查一个现成的课包文件：TEST_RUNNER_PM_COURSE_FILE=<路径>。演奏内容写在课包旁边，可以和安卓端 CourseFileTest 写的比较；顺便看手势能不能都按到键。
    func testCourseFile() throws {
        guard let path = ProcessInfo.processInfo.environment["PM_COURSE_FILE"], !path.isEmpty else { throw XCTSkip("没有指定 PM_COURSE_FILE") }
        let url = URL(fileURLWithPath: path), p = try CoursePack.read(Data(contentsOf: url)); try p.verify()
        let shape = try HandShape(Data(contentsOf: repo.appendingPathComponent("Resources/hand/shape.json"))), lines = try p.lessons.map { l in (l, Timeline.of(try p.sheet(l.piece!.components(separatedBy: ":")[1]))) }
        var played = "", hands = [String](repeating: "", count: lines.count)
        for (l, t) in lines { for n in t.notes { played += "\(l.id.components(separatedBy: ":")[1]) \(n.tick) \(n.midi) \(n.hand.rawValue) \(Int(n.startMs.rounded())) \(Int(n.endMs.rounded())) \(n.velocity) \(n.shownFinger ?? "-") \(n.measure)\(n.strokes.map { " \($0.midi)@\(Int($0.startMs.rounded()))-\(Int($0.endMs.rounded()))/\($0.finger ?? "-")" }.joined())\n" } }
        try played.write(to: url.deletingLastPathComponent().appendingPathComponent("played-mac.txt"), atomically: true, encoding: .utf8)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: lines.count) { k in
            let h = HandPerformer(shape.notes(lines[k].1), shape); var missed = 0
            for e in h.events.prefix(120) { h.at(e.time); if abs(h.keys(e.time)[e.note.pitch - 21]) < 0.99 || !(e.note.right ? h.right : h.left).tips[e.finger - 1].touch { missed += 1 } }
            lock.lock(); hands[k] = missed == 0 ? "" : "\(lines[k].0.title)：\(missed) 个音没按准"; lock.unlock()
        }
        print("手势：", hands.filter { !$0.isEmpty })
    }
}
