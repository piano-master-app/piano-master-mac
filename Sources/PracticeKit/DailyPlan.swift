import Foundation

// 对应安卓端 score/DailyPlan.kt。改动时两边一起改。

/// 枚举的原始值就是安卓端的枚举名，写进文件和同步数据时用它。
public enum Level: String, Codable, CaseIterable {
    case zero = "ZERO", some = "SOME", reader = "READER"
    public var name: String { rawValue }
    public init?(name: String?) { guard let name, let v = Level(rawValue: name) else { return nil }; self = v }
    public var label: String { switch self { case .zero: "完全没学过"; case .some: "会一点"; case .reader: "能看谱慢慢弹" } }
    public var note: String { switch self { case .zero: "从坐姿和找琴键开始"; case .some: "认得琴键，想学看五线谱"; case .reader: "想练双手配合和和弦" } }
    public var firstLesson: String { switch self { case .zero: "start-1"; case .some: "staff-1"; case .reader: "both-1" } }
}

public struct PlanItem: Codable, Equatable {
    public enum Kind: String, Codable, CaseIterable {
        case warmup = "WARMUP", review = "REVIEW", lesson = "LESSON", piece = "PIECE", reading = "READING"
        public var name: String { rawValue }
        public init?(name: String) { self.init(rawValue: name) }
    }
    public let kind: Kind, target: String, title: String, reason: String, minutes: Int
    public init(kind: Kind, target: String, title: String, reason: String, minutes: Int) {
        self.kind = kind; self.target = target; self.title = title; self.reason = reason; self.minutes = minutes
    }
    public var key: String { "\(kind.name):\(target)" }
}

public struct Learned {
    public let lesson: String
    /// 学会或上次复习的日期（从某天起的天数）。
    public let day: Int
    /// 已复习几轮。
    public let round: Int
    public init(lesson: String, day: Int, round: Int) { self.lesson = lesson; self.day = day; self.round = round }
}

/// 正在学的课包里的下一课。
public struct CourseNext {
    public let lesson: String, title: String, course: String
    public init(lesson: String, title: String, course: String) { self.lesson = lesson; self.title = title; self.course = course }
}

/// 安排每天练什么：热身、到期的复习、新课、正在学的曲子、识谱，按可用时间取舍。
public enum DailyPlan {
    /// 间隔复习：学会后第 1、3、7、16、35 天各复习一次。
    public static let INTERVALS = [1, 3, 7, 16, 35]

    /// 热身用的曲目和曲名。安卓端直接查曲目表；这里写死，测试里会核对与 songs.json 一致。
    static let WARMUPS = ["scale-C": "C 大调音阶（两个八度）", "hanon1": "哈农练习 第 1 条", "scale-G": "G 大调音阶（两个八度）", "scale-F": "F 大调音阶（两个八度）", "five": "五指热身"]

    public static func due(_ l: Learned, today: Int) -> Bool { l.round < INTERVALS.count && today - l.day >= INTERVALS[l.round] }

    /// 下一课：从起点往后找；后面的都学完了，再回头补前面的。lessons 为 Content.units。
    public static func nextLessons(level: Level, done: Set<String>, lessons: [LessonUnit]) -> [Lesson] {
        let all = lessons.flatMap(\.lessons)
        let start = all.firstIndex { $0.id == level.firstLesson } ?? 0
        return (all[start...] + all[..<start]).filter { !done.contains($0.id) }
    }

    /// today：从某天起的天数。pieces：正在学的曲子，最近练的在前，next 为下一步的名称。lessons 为 Content.units。
    /// courses：正在学的课包，最近学的在前。titleOf：课名，用来找要复习的课；找不到的（课包已删除）不安排。
    public static func build(level: Level, minutes: Int, today: Int, done: Set<String>, learned: [Learned],
                             pieces: [(id: String, title: String, next: String)], lessons units: [LessonUnit],
                             courses: [CourseNext] = [], titleOf: ((String) -> String?)? = nil) -> [PlanItem] {
        let titleOf = titleOf ?? { id in units.lazy.flatMap(\.lessons).first { $0.id == id }?.title }
        var out: [PlanItem] = []
        func total() -> Int { out.reduce(0) { $0 + $1.minutes } }
        let lessons = nextLessons(level: level, done: done, lessons: units)
        let knowsFingers = level != .zero || done.contains("right-1")
        let knowsStaff = level != .zero || done.contains("staff-1")
        // 刚入门、还没有东西可热身和复习时，直接上课
        if knowsFingers && minutes >= 10 {
            let list = done.contains("chord-3") || level == .reader ? ["scale-C", "hanon1", "scale-G", "scale-F"] : ["five"]
            let id = list[floorMod(today, list.count)]
            out.append(PlanItem(kind: .warmup, target: id, title: WARMUPS[id]!, reason: "热身，让手指先活动开", minutes: 3))
        }
        for l in learned.filter({ due($0, today: today) && titleOf($0.lesson) != nil }).stableSorted(on: { $0.day + INTERVALS[$0.round] }).prefix(minutes >= 20 ? 2 : 1) {
            let reason = today - l.day <= 1 ? "昨天学的，趁热巩固" : "\(today - l.day) 天没练了，防止忘记"
            out.append(PlanItem(kind: .review, target: l.lesson, title: "复习：\(titleOf(l.lesson)!)", reason: reason, minutes: 3))
        }
        // 入门课程和课包都在学：时间够就各一课，不够就隔天轮换
        let next = lessons.first, course = courses.first, both = next != nil && course != nil && minutes >= 20
        if let next, course == nil || both || floorMod(today, 2) == 0 { out.append(PlanItem(kind: .lesson, target: next.id, title: next.title, reason: next.goal, minutes: 6)) }
        if let course, next == nil || both || floorMod(today, 2) == 1 { out.append(PlanItem(kind: .lesson, target: course.lesson, title: course.title, reason: course.course, minutes: 8)) }
        for p in pieces.prefix(minutes >= 30 ? 2 : 1) { out.append(PlanItem(kind: .piece, target: p.id, title: p.title, reason: "接着学：\(p.next)", minutes: 6)) }
        if knowsStaff && minutes >= 15 { out.append(PlanItem(kind: .reading, target: "quick", title: "识谱 20 题", reason: "看谱越快，学新曲子越轻松", minutes: 2)) }
        // 时间不够时按重要性去掉：识谱、热身、第二个复习
        var drop: [PlanItem.Kind] = [.reading, .warmup, .review]
        while total() > minutes + 3 && !drop.isEmpty && out.count > 1 {
            if let i = out.lastIndex(where: { $0.kind == drop[0] }) { out.remove(at: i) } else { drop.removeFirst() }
        }
        // 时间还有富余（多半是刚入门，没什么可复习的）就多上一课
        if course == nil, let l = lessons[safe: 1], total() + 6 <= minutes {
            out.insert(PlanItem(kind: .lesson, target: l.id, title: l.title, reason: l.goal, minutes: 6), at: (out.firstIndex { $0.kind == .lesson } ?? -1) + 1)
        }
        return out
    }
}

/// 用平板测出来的一组提前 / 延后量，求固定延迟。去掉明显打错的，取中位数。
public func latencyFrom(_ deltas: [Double]) -> Int? {
    if deltas.count < 6 { return nil }
    let s = deltas.sorted()
    let mid = s[s.count / 2]
    let near = s.filter { abs($0 - mid) <= 80 }
    // 忽快忽慢说明没跟上节拍，结果不可信
    if Double(near.count) < Double(deltas.count) * 0.7 { return nil }
    return roundHalfUp((near.reduce(0, +) / Double(near.count)).clamped(0, 180) / 5) * 5
}

public enum Naming: String, Codable, CaseIterable {
    case letter = "LETTER", solfege = "SOLFEGE"
    public var name: String { rawValue }
    public init?(name: String?) { guard let name, let v = Naming(rawValue: name) else { return nil }; self = v }
    public var label: String { self == .letter ? "C D E" : "哆 来 咪" }

    /// 白键名；黑键带升降号。
    public func of(_ midi: Int) -> String {
        let s = spell(midi, guessTpc(midi, 0))
        return of(s.step) + (s.alter > 0 ? "♯" : s.alter < 0 ? "♭" : "")
    }

    public func of(_ step: Character) -> String {
        if self == .letter { return String(step) }
        switch step {
        case "C": return "哆"
        case "D": return "来"
        case "E": return "咪"
        case "F": return "发"
        case "G": return "唆"
        case "A": return "拉"
        default: return "西"
        }
    }
}
