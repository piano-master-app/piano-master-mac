import Foundation
import PracticeKit
import SyncKit

/// 练习进度的读写，规则与安卓端 data/Stores.kt 相同，直接作用在同步用的数据上。
extension Store {
    static let dayFormat: DateFormatter = { let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f }()
    static func key(_ d: Date = Date()) -> String { dayFormat.string(from: d) }
    /// 从 1970-01-01 起的天数，按本地日期。
    static func epochDay(_ d: Date = Date()) -> Int64 { Int64((Double(TimeZone.current.secondsFromGMT(for: d)) + d.timeIntervalSince1970) / 86_400) }

    var progress: ProgressState { state.progress }

    // MARK: 共用设置

    func setting(_ key: String) -> String? { state.settings.values[key] }
    func set(_ key: String, _ value: String) { update { $0.settings.values[key] = value; $0.settings.at = stamp($0.settings.at) } }

    var level: Level { get { Level(name: setting("level")) ?? .zero } set { set("level", newValue.name) } }
    var dailyGoal: Int { get { min(max(Int(setting("dailyGoalMinutes") ?? "") ?? 15, 5), 60) } set { set("dailyGoalMinutes", "\(newValue)") } }
    var naming: Naming { get { Naming(name: setting("naming")) ?? .letter } set { set("naming", newValue.name) } }
    var fingerMode: FingerMode { get { FingerMode(rawValue: setting("fingers") ?? "") ?? .key } set { set("fingers", newValue.rawValue) } }
    var hintMode: HintMode { get { HintMode(rawValue: setting("hints") ?? "") ?? .stuck } set { set("hints", newValue.rawValue) } }
    var namesOnScore: Bool { get { setting("namesOnScore") == "true" } set { set("namesOnScore", "\(newValue)") } }
    var showNoteNames: Bool { get { setting("showNoteNames") != "false" } set { set("showNoteNames", "\(newValue)") } }

    // MARK: 时长

    func minutes(on d: Date) -> Int { Int((progress.days[Self.key(d)]?.values.reduce(0, +) ?? 0) / 60_000) }
    var totalMinutes: Int { Int(progress.days.values.reduce(0) { $0 + $1.values.reduce(0, +) } / 60_000) }
    var streak: Int {
        func practiced(_ d: Date) -> Bool { (progress.days[Self.key(d)]?.values.reduce(0, +) ?? 0) > 0 }
        let day = { (d: Date) in Calendar.current.date(byAdding: .day, value: -1, to: d)! }
        var d = practiced(Date()) ? Date() : day(Date()), n = 0
        while practiced(d) { n += 1; d = day(d) }
        return n
    }

    func addPractice(_ piece: String?, _ ms: Int64) {
        guard ms > 0 else { return }
        update { s in
            s.progress.days[Self.key(), default: [:]][self.deviceID, default: 0] += ms
            if let piece {
                s.progress.pieces[piece, default: PieceState()].practice[self.deviceID, default: 0] += ms
                s.progress.pieces[piece]!.lastPlayedAt = Self.now
            }
        }
    }
    static var now: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    // MARK: 课程

    var doneLessons: Set<String> { Set(progress.lessons.filter { $0.value.value != nil }.keys) }
    var learnedLessons: Set<String> { Set(progress.lessons.filter { $0.value.day != nil }.keys) }

    func finishLesson(_ id: String, review: Bool) {
        let today = Self.epochDay()
        update { s in
            var l = s.progress.lessons[id] ?? LessonState()
            if let day = l.day { if review, day < today { l.day = today; l.round += 1 } } else { l.day = today; l.round = 0 }
            l.value = 1; l.step = 0; l.markedAt = stamp(max(l.markedAt, l.stepAt))
            s.progress.lessons[id] = l
        }
        markPlan(review ? .review : .lesson, id)
    }

    /// 标为已会：跳过课程，但不安排复习。
    func skipLesson(_ id: String, _ skipped: Bool) {
        update { s in
            var l = s.progress.lessons[id] ?? LessonState()
            l.value = skipped ? 0 : nil; l.day = nil; l.round = 0; l.markedAt = stamp(l.markedAt)
            s.progress.lessons[id] = l
        }
    }

    func saveStep(_ id: String, _ step: Int) {
        update { s in
            var l = s.progress.lessons[id] ?? LessonState()
            guard l.currentStep != step else { return }
            l.step = step; l.stepAt = stamp(max(l.stepAt, l.markedAt)); s.progress.lessons[id] = l
        }
    }

    // MARK: 曲目

    func finishStage(_ piece: String, _ stage: String, _ percent: Int, _ path: LearningPath) {
        update { s in
            var p = s.progress.pieces[piece] ?? PieceState()
            p.stages[stage] = max(p.stages[stage] ?? 0, percent)
            let next = path.next(Set(p.stages.keys))
            p.nextStage = next.map { path.name(of: $0) } ?? ""
            p.learnedAll = next == nil; p.lastPlayedAt = Self.now
            s.progress.pieces[piece] = p
        }
    }

    func saveResult(_ piece: String, _ r: RunResult, whole: Bool) {
        update { s in
            var p = s.progress.pieces[piece] ?? PieceState()
            // 准确率乘以速度系数后更高，才算刷新成绩
            if whole, Double(r.percent) * min(r.speed, 1) > Double(p.bestPercent) * min(p.bestSpeed, 1) { p.bestPercent = r.percent; p.bestSpeed = r.speed }
            p.lastPlayedAt = Self.now
            for m in r.measures where m.expected > 0 { p.measures["\(m.written)"] = Int((m.accuracy * 100).rounded()) }
            s.progress.pieces[piece] = p
        }
    }

    func saveSpeed(_ piece: String, _ speed: Double) {
        guard (progress.pieces[piece]?.speed ?? 1) != speed else { return }
        update { $0.progress.pieces[piece, default: PieceState()].speed = speed; $0.progress.pieces[piece]!.lastPlayedAt = Self.now }
    }

    // MARK: 今天的计划

    var plan: (items: [PlanItem], done: Set<String>)? {
        guard let p = progress.plan, p.day == Self.epochDay() else { return nil }
        let items = p.items.compactMap(PlanItem.init(json:))
        return items.count == p.items.count ? (items, Set(p.done)) : nil
    }

    func markPlan(_ kind: PlanItem.Kind, _ target: String) {
        guard let p = plan, let item = p.items.first(where: { $0.kind == kind && $0.target == target }), !p.done.contains(item.key) else { return }
        update { $0.progress.plan!.done = (p.done.union([item.key])).sorted() }
    }

    /// 日期、起点或时长变了才重新安排；当天做完的保留。
    func ensurePlan() {
        let today = Self.epochDay(), basis = "\(level.name)/\(dailyGoal)", old = plan
        if old != nil, progress.plan?.basis == basis { return }
        let active = progress.pieces.filter { !$0.value.nextStage.isEmpty }.sorted { $0.value.lastPlayedAt > $1.value.lastPlayedAt }
            .compactMap { id, p in Library.title(id).map { (id: id, title: $0, next: p.nextStage) } }
        let finished = Set(progress.pieces.filter { $0.value.learnedAll || $0.value.bestPercent >= 90 }.keys)
        let pieces = active.isEmpty ? Library.content.recommended(lessons: doneLessons, finished: finished, level: level).prefix(1).map { (id: $0.id, title: $0.title, next: "听一遍") } : active
        let learned = progress.lessons.compactMap { id, l in l.day.map { Learned(lesson: id, day: Int($0), round: l.round) } }.sorted { $0.lesson < $1.lesson }
        let kept = old.map { o in o.items.filter { o.done.contains($0.key) } } ?? []
        let fresh = DailyPlan.build(level: level, minutes: max(dailyGoal - kept.reduce(0) { $0 + $1.minutes }, 5), today: Int(today), done: doneLessons, learned: learned, pieces: pieces.map { ($0.id, $0.title, $0.next) }, lessons: Library.content.lessons,
                                    courses: Library.studying, titleOf: { Library.lesson($0)?.title })
            .filter { i in !kept.contains { $0.key == i.key } }
        update { $0.progress.plan = PlanState(day: today, basis: basis, madeAt: stamp($0.progress.plan?.madeAt ?? 0), items: (kept + fresh).map(\.json), done: kept.map(\.key).sorted()) }
    }
}

/// 推荐指法显示多少。曲谱原有的标注始终显示。取值与安卓端一致。
enum FingerMode: String, CaseIterable { case off = "OFF", key = "KEY", all = "ALL"; var label: String { switch self { case .off: "关闭‖选项"; case .key: "关键处"; case .all: "全部" } } }
enum HintMode: String, CaseIterable { case always = "ALWAYS", stuck = "STUCK", off = "OFF"; var label: String { switch self { case .always: "一直"; case .stuck: "卡住时"; case .off: "关闭‖选项" } } }

extension PlanItem {
    init?(json j: JSONValue) {
        guard let k = j["kind"]?.string.flatMap(Kind.init(name:)), let t = j["target"]?.string, let title = j["title"]?.string else { return nil }
        self.init(kind: k, target: t, title: title, reason: j["reason"]?.string ?? "", minutes: j["minutes"]?.int ?? 0)
    }
    var json: JSONValue { .object(["kind": .string(kind.name), "target": .string(target), "title": .string(title), "reason": .string(reason), "minutes": .int(Int64(minutes))]) }
}

extension LearningPath {
    /// “第 2 段 · 右手”。
    func name(of s: Stage) -> String { (sections.first { $0.stages.contains { $0.id == s.id } }.map { "第 \($0.index + 1) 段 · " } ?? "") + s.title }
}

/// 一首可以练的曲子。
final class Piece {
    let id: String, title: String, composer: String, difficulty: Int, sheet: SheetMusic, timeline: Timeline
    lazy var path = LearningPath.of(sheet, timeline)
    init(id: String, title: String, composer: String, difficulty: Int?, sheet: SheetMusic) {
        self.id = id; self.title = title; self.composer = composer; self.sheet = sheet
        timeline = Timeline.of(sheet)
        self.difficulty = difficulty ?? Difficulty.of(sheet, timeline)
    }
}

/// 内置内容和曲库合在一起查。
enum Library {
    static let content: Content = {
        do { return try Content.load(from: Bundle.main.resourceURL!.appendingPathComponent("content")) } catch { fatalError("课程数据读不了：\(error)") }
    }()

    /// 内置曲目的难度，按曲谱实际算，和曲目主页一致；算一次后留在内存里。
    static func difficulty(_ s: Song) -> Int {
        lock.lock(); defer { lock.unlock() }
        if let d = computed[s.id] { return d }
        let d = (try? content.sheet(s.score)).map { min(Difficulty.of($0, Timeline.of($0)), s.difficulty * 2) } ?? s.difficulty * 2
        computed[s.id] = d
        return d
    }
    private static let lock = NSLock()
    private static var computed: [String: Int] = [:]

    @MainActor static func title(_ id: String) -> String? { Store.shared.state.items[id].flatMap { $0.deleted ? nil : $0.title } ?? content.song(id)?.title ?? coursePiece(id).map { p, k in let t = p.info.scores[k]!.title; return t.isEmpty ? p.title : t } }

    /// 显示用的曲名：自己导入的照原名，内置的和课包里的翻译。
    @MainActor static func shown(_ id: String) -> String? { title(id).map { Store.shared.state.items[id] == nil ? tr($0) : $0 } }

    /// 在后台读入一首曲子。
    @MainActor static func load(_ id: String) async throws -> Piece {
        if let r = Store.shared.state.items[id], !r.deleted, let url = Store.shared.url(id) {
            guard FileManager.default.fileExists(atPath: url.path) else { throw ScoreFormatError(loc("这份曲谱还在从平板传来，请稍等")) }
            return try await Task.detached(priority: .userInitiated) {
                let sheet = try ScoreImporter.load(Data(contentsOf: url), fileName: url.lastPathComponent, partIndex: r.partIndex)
                _ = sheet.engravingXML
                return Piece(id: id, title: r.title, composer: r.composer, difficulty: r.difficulty > 0 ? r.difficulty : nil, sheet: sheet)
            }.value
        }
        if let (p, key) = coursePiece(id) {
            return try await Task.detached(priority: .userInitiated) { let s = try p.sheet(key); return Piece(id: id, title: tr(s.title), composer: tr(s.composer), difficulty: nil, sheet: s) }.value
        }
        guard let song = content.song(id) else { throw ScoreFormatError(loc("找不到这首曲子")) }
        return try await Task.detached(priority: .userInitiated) {
            let sheet = try content.sheet(song.score)
            let p = Piece(id: id, title: tr(song.title), composer: tr(song.composer), difficulty: nil, sheet: sheet)
            return Piece(id: id, title: tr(song.title), composer: tr(song.composer), difficulty: min(p.difficulty, song.difficulty * 2), sheet: sheet)
        }.value
    }
}
