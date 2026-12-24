import Foundation

// 对应安卓端 score/content/CoursePack.kt，格式见 docs/course-format.md。改动时两边一起改。

public typealias JSONObject = [String: Any]

/// 课包的内容（course.json）。
public struct CourseInfo {
    public var id: String, title: String, author = "", about = ""
    /// 曲谱来源和授权。
    public var credits = "", generator = ""
    public var units: [CourseUnit] = [], scores: [String: CourseScore] = [:]
    /// 原文是什么语言，如 zh。
    public var language = ""
    /// 译文：语言 → 原文 → 译文。显示时按原文查，见 Lang。
    public var translations: [String: [String: String]] = [:]
    var format = 1
    public init(id: String, title: String) { self.id = id; self.title = title }

    public var lessons: [CourseLesson] { units.flatMap(\.lessons) }

    init(json o: JSONObject) throws {
        format = try o.need("format", or: 1); id = try o.need("id"); title = try o.need("title")
        author = try o.need("author", or: ""); about = try o.need("about", or: ""); credits = try o.need("credits", or: ""); generator = try o.need("generator", or: "")
        units = try (o.need("units", or: []) as [JSONObject]).map { u in
            CourseUnit(title: try u.need("title", or: ""), lessons: try (u.need("lessons", or: []) as [JSONObject]).map { CourseLesson(id: try $0.need("id"), title: try $0.need("title"), goal: try $0.need("goal", or: ""), steps: try $0.need("steps", or: [])) })
        }
        scores = try (o.need("scores", or: [:]) as [String: JSONObject]).mapValues { CourseScore(file: try $0.need("file"), title: try $0.need("title", or: ""), composer: try $0.need("composer", or: ""), part: try $0.need("part", or: 0)) }
        language = try o.need("language", or: ""); translations = try o.need("translations", or: [:])
    }

    /// 会显示出来的全部文字。
    public func texts() -> Set<String> {
        var all: Set = [title, author, about, credits]
        for c in scores.values { all.insert(c.title); all.insert(c.composer) }
        func walk(_ v: Any) { switch v { case let s as String: all.insert(s); case let a as [Any]: a.forEach(walk); case let o as JSONObject: o.values.forEach(walk); default: break } }
        for u in units { all.insert(u.title); for l in u.lessons { all.insert(l.title); all.insert(l.goal); l.steps.forEach(walk) } }
        return all
    }

    var json: JSONObject {
        var o: JSONObject = ["format": format, "id": id, "title": title, "author": author, "about": about, "credits": credits, "generator": generator,
         "units": units.map { u in ["title": u.title, "lessons": u.lessons.map { ["id": $0.id, "title": $0.title, "goal": $0.goal, "steps": $0.steps] as JSONObject }] as JSONObject },
         "scores": scores.mapValues { ["file": $0.file, "title": $0.title, "composer": $0.composer, "part": $0.part] as JSONObject }]
        if !language.isEmpty { o["language"] = language }
        if !translations.isEmpty { o["translations"] = translations }
        return o
    }
}

public struct CourseUnit { public var title: String, lessons: [CourseLesson]; public init(title: String = "", lessons: [CourseLesson] = []) { self.title = title; self.lessons = lessons } }

public struct CourseScore {
    public var file: String, title: String, composer: String
    /// 曲谱里的第几个声部。
    public var part: Int
    public init(file: String, title: String = "", composer: String = "", part: Int = 0) { self.file = file; self.title = title; self.composer = composer; self.part = part }
}

/// 步骤保留原始 JSON：编辑时不认识的步骤和字段才不会丢。
public struct CourseLesson {
    public var id: String, title: String, goal: String, steps: [JSONObject]

    /// 第一段讲解的文字，编辑用。
    public var explanation: String {
        get { steps.first { $0["type"] as? String == "info" }?["text"] as? String ?? "" }
        set {
            guard let i = steps.firstIndex(where: { $0["type"] as? String == "info" }) else { if !newValue.isBlank { steps.insert(CourseMaker.info(newValue, steps.first { $0["type"] as? String == "play" }?["score"] as? String), at: 0) }; return }
            let plain = ["keys", "staff", "checks"].allSatisfy { (steps[i][$0] as? [Any] ?? []).isEmpty } && !(steps[i]["picture"] is String)
            if newValue.isBlank, plain { steps.remove(at: i) } else { steps[i]["text"] = newValue }
        }
    }
}

private let unreadable = ScoreFormatError("课包内容读不了")

private extension JSONObject {
    /// 必需的字段；给了 or 就可以不写。写了但类型不对算读不了。
    func need<T>(_ k: String, or fallback: T? = nil) throws -> T {
        guard let v = self[k] else { if let fallback { return fallback }; throw unreadable }
        guard let t = v as? T else { throw unreadable }
        return t
    }
    func text(_ k: String) -> String? { self[k] as? String }
    func int(_ k: String) -> Int? { self[k] as? Int }
    func flag(_ k: String) -> Bool { self[k] as? Bool ?? false }
    func list(_ k: String) -> [Any] { self[k] as? [Any] ?? [] }
    func objects(_ k: String) -> [JSONObject] { list(k).compactMap { $0 as? JSONObject } }
}

/// 一个课包：课程内容和曲谱。可以在多个线程里同时读取。
public final class CoursePack: @unchecked Sendable {
    public static let fileExtension = "pmcourse", mime = "application/vnd.pianomaster.course+zip"
    private static let course = "course.json", format = 1, maxLessons = 1000, keys = 21...108

    public let info: CourseInfo
    public let units: [LessonUnit]
    public let lessons: [Lesson]
    public var id: String { info.id }
    public var title: String { info.title }
    private let files: [String: Data]
    private var sheets: [String: SheetMusic] = [:]
    private let lock = NSLock()

    public init(_ info: CourseInfo, files: [String: Data]) {
        self.info = info; self.files = files
        units = info.units.map { u in LessonUnit(title: u.title, lessons: u.lessons.map { Self.lesson($0, info) }) }
        lessons = units.flatMap(\.lessons)
    }

    /// 按曲谱键取曲谱，读过的会留在内存里。
    public func sheet(_ key: String) throws -> SheetMusic {
        lock.lock(); defer { lock.unlock() }
        if let s = sheets[key] { return s }
        guard let c = info.scores[key], let data = files[c.file] else { throw ScoreFormatError("找不到曲谱“\(key)”") }
        let raw = try ScoreImporter.load(data, fileName: c.file, partIndex: c.part)
        let s = raw.withInfo(title: c.title.isBlank ? raw.title : c.title, composer: c.composer.isBlank ? raw.composer : c.composer)
        _ = s.engravingXML // 提前算好，之后各线程只读
        sheets[key] = s
        return s
    }

    public func find(_ lesson: String) -> Lesson? { lessons.first { $0.id == lesson } }
    /// 下一课：从最近学的那课往后找没学过的；后面都学完了，再回头补前面的。touched 是各课最近学的时间。
    public func upNext(done: Set<String>, touched: [String: Int64]) -> Lesson? {
        var last = 0, at: Int64 = 0
        for (i, l) in lessons.enumerated() { if let t = touched[l.id], t > at { last = i; at = t } }
        return (lessons[last...] + lessons[..<last]).first { !done.contains($0.id) }
    }
    public func next(after lesson: String) -> Lesson? { lessons[safe: (lessons.firstIndex { $0.id == lesson } ?? -1) + 1] }

    /// 要写进 zip 的各项，第一项是 mimetype。没有用到的曲谱、原文已经改掉的译文不写。
    public func contents() throws -> [(name: String, data: Data)] {
        var i = info
        let used = Set(info.lessons.flatMap { $0.steps.compactMap { $0.text("score") } })
        i.scores = i.scores.filter { used.contains($0.key) }
        let texts = i.texts()
        i.translations = i.translations.mapValues { $0.filter { texts.contains($0.key) } }.filter { !$0.value.isEmpty }
        let json = try JSONSerialization.data(withJSONObject: i.json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        var out: [(name: String, data: Data)] = [("mimetype", Data(Self.mime.utf8)), (Self.course, json)]
        for f in Set(i.scores.values.map(\.file)).sorted() {
            guard let d = files[f] else { throw ScoreFormatError("找不到曲谱“\(f)”") }
            out.append((f, d))
        }
        return out
    }

    /// 换成改过的内容；added 是新加的曲谱文件。
    public func edited(_ info: CourseInfo, added: [String: Data] = [:]) -> CoursePack { CoursePack(info, files: files.merging(added) { $1 }) }

    /// 导入时把每份曲谱读一遍，确认每一步都弹得了。
    public func verify() throws {
        for (key, s) in info.scores.sorted(by: { $0.key < $1.key }) {
            let name = s.title.isBlank ? key : s.title
            do { _ = try sheet(key) } catch let e as ScoreFormatError { throw ScoreFormatError("“\(name)”读不了：\(e.message)") } catch { throw ScoreFormatError("“\(name)”读不了") }
        }
        for l in lessons { for case .info(let i) in l.steps { if let k = i.score, let m = i.measures, try sheet(k).range(of: m) == nil { throw ScoreFormatError("“\(l.title)”里要讲的小节，曲谱里没有") } } }
        for l in lessons { for case .play(let p) in l.steps {
            let s = try sheet(p.score), range = s.range(of: p.measures)
            if p.measures != nil, range == nil { throw ScoreFormatError("“\(l.title)”里要弹的小节，曲谱里没有") }
            let t = Timeline.of(s)
            if !t.notes.contains(where: { n in p.hands.contains(n.hand) && range?.contains(t.measures[n.measure].written.index) ?? true }) { throw ScoreFormatError("“\(l.title)”的“\(p.title)”里没有可以弹的音") }
        } }
    }

    // MARK: 读取

    /// 是不是课包：看内容，不看扩展名。
    public static func matches(_ data: Data) -> Bool { data.starts(with: Data("PK".utf8)) && (try? Unzip(data))?.entries.contains { $0.name == course } == true }

    public static func read(_ data: Data) throws -> CoursePack {
        if data.count > ScoreImporter.MAX_BYTES { throw ScoreFormatError("文件太大") }
        guard data.starts(with: Data("PK".utf8)) else { throw ScoreFormatError("这不是课包文件") }
        guard let zip = try? Unzip(data) else { throw ScoreFormatError("课包文件不完整") }
        var files: [String: Data] = [:]
        do { for e in try zip.read(zip.entries.filter { $0.name == course || $0.name.hasPrefix("scores/") }, limit: ScoreImporter.MAX_BYTES * 4) { files[e.name] = e.data } }
        catch let e as ScoreFormatError where e.message == "压缩包解压后过大" { throw e } catch { throw ScoreFormatError("课包文件不完整") }
        guard let text = files.removeValue(forKey: course) else { throw ScoreFormatError("这不是课包文件") }
        guard let o = (try? JSONSerialization.jsonObject(with: text)) as? JSONObject else { throw unreadable }
        let info = try CourseInfo(json: o), all = info.lessons
        if info.format > format { throw ScoreFormatError("这个课包是用更新的版本做的，请先升级应用") }
        if info.id.range(of: "^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$", options: .regularExpression) == nil || info.id.count != 36 { throw ScoreFormatError("课包的编号不对") }
        if info.title.isBlank { throw ScoreFormatError("课包没有名称") }
        if all.isEmpty { throw ScoreFormatError("课包里没有课") }
        if all.count > maxLessons { throw ScoreFormatError("课包里的课太多了，最多 \(maxLessons) 节") }
        if !all.allSatisfy({ named($0.id) }) || Set(all.map(\.id)).count != all.count { throw ScoreFormatError("课的编号不对或有重复") }
        for (key, s) in info.scores.sorted(by: { $0.key < $1.key }) where !named(key) || files[s.file] == nil { throw ScoreFormatError("缺少曲谱“\(s.title.isBlank ? key : s.title)”") }
        let pack = CoursePack(info, files: files)
        if let l = pack.lessons.first(where: { $0.steps.isEmpty }) { throw ScoreFormatError("“\(l.title)”里没有内容") }
        return pack
    }

    private static func named(_ s: String) -> Bool { (1...40).contains(s.utf8.count) && s.utf8.allSatisfy { UInt8(ascii: "a")...UInt8(ascii: "z") ~= $0 || UInt8(ascii: "A")...UInt8(ascii: "Z") ~= $0 || UInt8(ascii: "0")...UInt8(ascii: "9") ~= $0 || "._-".utf8.contains($0) } }

    private static func lesson(_ l: CourseLesson, _ info: CourseInfo) -> Lesson {
        let main = l.steps.first { $0.text("type") == "play" && info.scores[$0.text("score") ?? ""] != nil }?.text("score")
        return Lesson(id: "\(info.id):\(l.id)", title: l.title, goal: l.goal, steps: l.steps.compactMap { step($0, info) }, piece: main.map { "\(info.id):\($0)" })
    }

    private static func step(_ o: JSONObject, _ info: CourseInfo) -> LessonStep? {
        let title = o.text("title") ?? "", text = o.text("text") ?? ""
        func notes(_ k: String) -> [Int] { o.list(k).compactMap { $0 as? Int }.filter(keys.contains) }
        func note(_ d: JSONObject) -> Int? { d.int("midi").flatMap { keys.contains($0) ? $0 : nil } }
        let key = o.text("score").flatMap { info.scores[$0] == nil ? nil : $0 }, m = o.list("measures").compactMap { $0 as? Int }, range = m.count == 2 && m[0] <= m[1] ? m[0]...m[1] : nil
        switch o.text("type") {
        case "info":
            let hints = o.objects("keys").compactMap { d in note(d).map { KeyHint(midi: $0, label: d.text("label") ?? "", hand: d.text("hand").flatMap(Hand.init(rawValue:)) ?? .right) } }
            return .info(InfoStep(title: title, text: text, keys: hints, staff: notes("staff"), picture: o.text("picture").flatMap(Picture.init(rawValue:)), checks: o.list("checks").compactMap { $0 as? String }, score: key, measures: range))
        case "tryKeys": return .tryKeys(TryKeysStep(title: title, text: text, count: (o.int("count") ?? 6).clamped(1, 50)))
        case "findKeys":
            let p = o.objects("prompts").compactMap { d in note(d).map { FindKeysStep.Prompt(text: d.text("text") ?? "", midi: $0, anyOctave: d.flag("anyOctave")) } }
            return p.isEmpty ? nil : .findKeys(FindKeysStep(title: title, prompts: p))
        case "readNotes":
            let pool = notes("pool")
            return Set(pool).count < 2 ? nil : .readNotes(ReadNotesStep(title: title, pool: pool, count: (o.int("count") ?? 10).clamped(1, 100), hints: o.flag("hints")))
        case "play":
            guard let key else { return nil }
            let hands = Set(o.list("hands").compactMap { ($0 as? String).flatMap(Hand.init(rawValue:)) })
            return .play(PlayStep(title: title, text: text, hands: hands.isEmpty ? Set(Hand.allCases) : hands, mode: o.text("mode").flatMap(PracticeMode.init(rawValue:)) ?? .wait, anyPitch: o.flag("anyPitch"),
                                  passPercent: (o.int("passPercent") ?? 80).clamped(0, 100), view: o.text("view").flatMap(PlayView.init(rawValue:)) ?? .staff, speed: (o["speed"] as? Double ?? 1).clamped(0.25, 2), score: key,
                                  measures: range))
        default: return nil
        }
    }
}

/// 由曲谱生成一课：讲解、听、分手、双手、跟拍。
public enum CourseMaker {
    /// key：旁边显示的曲谱。
    public static func info(_ text: String, _ key: String?) -> JSONObject { var o: JSONObject = ["type": "info", "title": "讲解", "text": text]; o["score"] = key; return o }

    /// key：曲谱键，同时用作课的编号。
    public static func lesson(_ key: String, title: String, goal: String, text: String, sheet: SheetMusic) -> CourseLesson {
        func play(_ kind: Stage.Kind, _ mode: PracticeMode, _ hands: Set<Hand>, _ pass: Int, _ speed: Double = 1) -> JSONObject {
            ["type": "play", "title": mode == .tempo ? "\(kind.label) \(Int((speed * 100).rounded()))%" : kind.label, "text": kind.tip, "score": key,
             "hands": Hand.allCases.filter(hands.contains).map(\.rawValue), "mode": mode.rawValue, "speed": speed, "passPercent": pass]
        }
        let used = Set(Timeline.of(sheet).notes.map(\.hand))
        var steps = text.isBlank ? [] : [info(text, key)]
        steps.append(play(.listen, .listen, used, 0))
        if used.count == 2 { steps += [play(.right, .wait, [.right], 85), play(.left, .wait, [.left], 85), play(.together, .wait, used, 80)] } else { steps.append(play(.single, .wait, used, 85)) }
        steps.append(play(.slow, .tempo, used, 75, 0.7))
        return CourseLesson(id: key, title: title, goal: goal, steps: steps)
    }

    /// 还没用过的编号：1、2、3……
    public static func freeKeys(_ info: CourseInfo) -> AnyIterator<String> {
        let used = Set(info.lessons.map(\.id)).union(info.scores.keys)
        var n = 0
        return AnyIterator { repeat { n += 1 } while used.contains("\(n)"); return "\(n)" }
    }
}

extension Content {
    /// 内置入门课程的课包编号，与安卓端相同。
    public static let builtinCourse = "3f6b1d52-8a47-4c0e-9d15-7e2c4b9a6f01", builtinTitle = "入门课程"

    /// 把内置的入门课程写成课包，导出给别人。
    public func pack(generator: String) throws -> CoursePack {
        var info = CourseInfo(id: Self.builtinCourse, title: Self.builtinTitle), files: [String: Data] = [:]
        info.author = "Piano Master"; info.about = "从坐姿和找琴键开始，学到双手合奏、和弦与调。"; info.generator = generator
        info.units = try units.map { u in
            CourseUnit(title: u.title, lessons: try u.lessons.map { l in
                CourseLesson(id: l.id, title: l.title, goal: l.goal, steps: try l.steps.map { s in
                    if case .play(let p) = s, info.scores[p.score] == nil {
                        let sheet = try sheet(p.score), file = "scores/\(p.score).musicxml"
                        info.scores[p.score] = CourseScore(file: file, title: sheet.title, composer: sheet.composer); files[file] = try data(p.score)
                    }
                    return try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as! JSONObject
                })
            })
        }
        return CoursePack(info, files: files)
    }
}
