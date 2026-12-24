import XCTest
@testable import PracticeKit

/// 译文齐不齐：从源代码里找出每一句中文，和译文文件逐句对。缺了、多了都算不通过，并列出来。
final class LangTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private var folder: URL { root.appendingPathComponent("Resources/lang") }
    override func tearDown() { Lang.use(Lang.source, directory: nil); Lang.learn(pack: "a", [:]) }

    private func sources(_ dir: String, except: Set<String> = []) -> [(name: String, text: String)] {
        let files = FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)!.compactMap { $0 as? URL }
        return files.filter { $0.pathExtension == "swift" && !except.contains($0.lastPathComponent) }.sorted { $0.path < $1.path }.map { ($0.lastPathComponent, try! String(contentsOf: $0, encoding: .utf8)) }
    }
    /// 不显示的：界面状态的内部标记、自检用的；写死的热身曲名靠“{0} 大调音阶”翻译。
    private let marks: Set = ["听完", "结果{0}", "平时", "自检", "C 大调音阶（两个八度）", "G 大调音阶（两个八度）", "F 大调音阶（两个八度）"]

    func testEverythingIsTranslated() throws {
        let app = sources("Sources", except: ["SelfTest.swift", "main.swift", "Lang.swift"]).flatMap { SwiftStrings($0.text).chinese.map(\.text) }
        for l in Lang.all.map(\.code) where l != Lang.source {
            let content = Lang.read("content", l, folder), own = Lang.read("app", l, folder)
            XCTAssertGreaterThan(content.count, 300)
            let keys = Set(app).subtracting(marks).subtracting(content.keys)
            XCTAssertEqual(keys.subtracting(own.keys).sorted(), [], "缺 \(l) 译文")
            XCTAssertEqual(Set(own.keys).subtracting(keys).sorted(), [], "有多余的 \(l) 译文")
            for (zh, x) in content.merging(own, uniquingKeysWith: { $1 }) {
                XCTAssertFalse(x.trimmingCharacters(in: .whitespaces).isEmpty, "译文是空的：\(zh)")
                XCTAssertFalse(Lang.hasHan(x.replacingOccurrences(of: "“", with: "").replacingOccurrences(of: "”", with: "")), "译文里还有中文：\(zh) → \(x)")
                XCTAssertEqual(slots(zh), slots(x), "占位对不上：\(zh) → \(x)")
            }
        }
    }
    private func slots(_ s: String) -> Set<String> {
        Set(try! NSRegularExpression(pattern: #"\{(\d)[|}]"#).matches(in: s, range: NSRange(s.startIndex..., in: s)).map { String(s[Range($0.range(at: 1), in: s)!]) })
    }

    /// 界面代码里的中文都要经过 loc()；枚举的原始值、报错和存盘的除外，它们显示时用 tr()。
    func testNothingIsLeftUntranslated() {
        let raw: Set = ["弹琴者", "俯视", "侧面", "今天", "课程", "曲库", "识谱练习", "自由弹奏", "练习记录", "听一遍", "第 {0} 段 · ", "等待", "开始",
                        "全部", "我的曲谱", "内置曲目", "基本功", "五线谱", "下落", "两者", "关闭‖选项", "关键处", "一直", "卡住时"]
        let bare = sources("Sources/App", except: ["SelfTest.swift", "main.swift", "Engine.swift"]).flatMap { f in
            SwiftStrings(f.text).chinese.filter { !$0.wrapped && !marks.contains($0.text) && !raw.contains($0.text) }.map { "\(f.name)：\($0.text)" }
        }
        XCTAssertEqual(bare.filter { !$0.contains("SyncError") }, [])
    }

    func testLookup() {
        XCTAssertEqual(["zh-Hans-CN", "en"].first.map { Lang.pick([$0]) }, "zh"); XCTAssertEqual(Lang.pick(["fr-FR", "de"]), "en"); XCTAssertEqual(Lang.pick(["ja", "zh_TW"]), "zh")
        XCTAssertEqual(loc("第 \(3) 段 · \("右手")"), "第 3 段 · 右手"); XCTAssertEqual(loc("一‖数拍子"), "一")
        Lang.use("en", directory: folder)
        XCTAssertEqual(Lang.fill("a{0}c", ["$b\\{1}"]), "a$b\\{1}c")
        XCTAssertEqual(Lang.fill("{0} {0|bar|bars}, {1} {1|bar|bars}", ["1", "2"]), "1 bar, 2 bars")
        XCTAssertEqual(loc("已导入 \(1) 首曲谱"), Lang.hasHan(loc("已导入 \(1) 首曲谱")) ? "已导入 1 首曲谱" : "Imported 1 score")
        // 存盘的、模块抛出的整句，反过来也能翻
        for s in ["第 3 段 · 右手", "跟拍 60%", "复习：小星星", "12 天没练了，防止忘记", "接着学：第 2 段 · 双手慢合", "C 大调音阶（两个八度）", "第 3 小节右手多了 1 又 1/2 拍", "第 3 小节左手 C4：指法数字看不太清", "“甲乙”读不了：文件太大"] {
            XCTAssertFalse(Lang.hasHan(tr(s).replacingOccurrences(of: "“甲乙”", with: "")), "\(s) → \(tr(s))")
        }
        XCTAssertEqual(tr("第 3 小节右手多了 1 又 1/2 拍"), "Bar 3, Right hand: 1 1/2 beats too many")
        XCTAssertEqual(tr("My 曲子"), "My 曲子")
        // 课包自带的译文
        Lang.learn(pack: "a", ["en": ["我的课": "My lesson"]]); XCTAssertEqual(tr("我的课"), "My lesson")
        Lang.learn(pack: "a", [:]); XCTAssertEqual(tr("我的课"), "我的课")
    }

    /// 课包里的译文：读写都在；原文改掉后，那一句的译文不再写出去。
    func testPackCarriesTranslations() throws {
        var info = CourseInfo(id: "6f0d8a52-3c1b-4f7e-8a90-2b7c5d1e4f36", title: "我的课包")
        info.units = [CourseUnit(lessons: [CourseLesson(id: "1", title: "第一课", goal: "", steps: [["type": "info", "title": "讲解", "text": "一段话", "checks": ["手腕放平"]]])])]
        info.language = "zh"; info.translations = ["en": ["我的课包": "My pack", "第一课": "One", "手腕放平": "Level wrist", "早就没有的句子": "gone"]]
        func written(_ i: CourseInfo) throws -> CourseInfo { try CourseInfo(json: JSONSerialization.jsonObject(with: CoursePack(i, files: [:]).contents()[1].data) as! JSONObject) }
        var back = try written(info)
        XCTAssertEqual(back.language, "zh"); XCTAssertEqual(back.translations, ["en": ["我的课包": "My pack", "第一课": "One", "手腕放平": "Level wrist"]])
        back.units[0].lessons[0].title = "改了名"
        XCTAssertEqual(try written(back).translations["en"]?.keys.sorted(), ["我的课包", "手腕放平"].sorted())
        var plain = info; plain.language = ""; plain.translations = [:]
        XCTAssertFalse(String(decoding: try CoursePack(plain, files: [:]).contents()[1].data, as: UTF8.self).contains("translations"))
    }
}

/// 从 Swift 源代码里取出带中文的字符串；插值换成 {0}、{1}。跳过注释和写日志的。
struct SwiftStrings {
    struct Literal { let text: String, wrapped: Bool }
    private(set) var chinese: [Literal] = []
    private let s: [Character]

    init(_ source: String) { s = Array(source); _ = code(0, nested: false) }

    private func has(_ t: String, _ i: Int) -> Bool { i + t.count <= s.count && zip(t, s[i...]).allSatisfy { $0 == $1 } }
    private func find(_ t: String, _ from: Int) -> Int { var i = from; while i < s.count, !has(t, i) { i += 1 }; return i }

    private mutating func code(_ from: Int, nested: Bool) -> Int {
        var i = from, depth = 0
        while i < s.count {
            if has("//", i) { i = find("\n", i) } else if has("/*", i) { i = find("*/", i) + 2 } else if has("#\"", i) { i = find("\"#", i + 2) + 2 } else if s[i] == "\"" { i = string(i) } else {
                if nested, s[i] == "(" { depth += 1 }
                if nested, s[i] == ")" { if depth == 0 { return i }; depth -= 1 }
                i += 1
            }
        }
        return i
    }

    private mutating func string(_ start: Int) -> Int {
        let multi = has("\"\"\"", start); var i = start + (multi ? 3 : 1), out = "", n = 0
        while multi ? !has("\"\"\"", i) : s[i] != "\"" {
            if has("\\(", i) { out += "{\(n)}"; n += 1; i = code(i + 2, nested: true) + 1; continue }
            if s[i] == "\\" { switch s[i + 1] { case "n": out += "\n"; case "\n": break; default: out.append(s[i + 1]) }; i += 2; continue }
            out.append(s[i]); i += 1
        }
        if multi {
            var lines = out.components(separatedBy: "\n").dropFirst(); let indent = lines.popLast()!.count
            out = lines.map { String($0.dropFirst($0.prefix(indent).allSatisfy { $0 == " " } ? indent : 0)) }.joined(separator: "\n")
        }
        var a = start; while a > 0, s[a - 1] != "\n" { a -= 1 }
        let before = String(s[a..<start])
        if Lang.hasHan(out), before.range(of: #"\b(NSLog|print|fatalError|preconditionFailure|precondition|assertionFailure|assert)\([^()]*(\([^()]*\)[^()]*)*$"#, options: .regularExpression) == nil {
            chinese.append(Literal(text: out, wrapped: before.hasSuffix("loc(") || before.range(of: #"\btr\(|SyncError\($|SyncError\("\w+", $|^\s*case \w+ = "#, options: .regularExpression) != nil))
        }
        return i + (multi ? 3 : 1)
    }
}
