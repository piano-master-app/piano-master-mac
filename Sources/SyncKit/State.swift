import Foundation

/// 两端交换的全部内容，也是 Mac 端自己的存储格式。
/// 合并规则见 docs/sync-protocol.md，必须与安卓端 sync/State.kt 一致（docs/sync-vectors 有共用测试数据）。
public struct SyncState: Codable, Equatable {
    public var items: [String: ItemRecord] = [:]
    public var progress = ProgressState()
    public var settings = SharedSettings()
    public init() {}

    public func merged(_ o: SyncState) -> SyncState {
        var r = SyncState()
        r.items = items.merging(o.items) { ItemRecord.newer($0, $1) }
        r.progress = progress.merged(o.progress)
        r.settings = settings.merged(o.settings)
        return r
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([String: ItemRecord].self, forKey: .items) ?? [:]
        progress = try c.decodeIfPresent(ProgressState.self, forKey: .progress) ?? .init()
        settings = try c.decodeIfPresent(SharedSettings.self, forKey: .settings) ?? .init()
    }
}

/// 依次比较，第一个不相等的说了算。字符串按 UTF-16 比，与 Kotlin 一致。
enum Rank {
    static func text(_ a: String, _ b: String) -> Int { a == b ? 0 : a.utf16.lexicographicallyPrecedes(b.utf16) ? -1 : 1 }
    static func number<T: Comparable>(_ a: T, _ b: T) -> Int { a < b ? -1 : a > b ? 1 : 0 }
    static func flag(_ a: Bool, _ b: Bool) -> Int { number(a ? 1 : 0, b ? 1 : 0) }
    /// 相等时取前者，与 Kotlin 的 maxOf 一致。
    static func larger<T>(_ a: T, _ b: T, _ steps: ((T, T) -> Int)...) -> T {
        for s in steps { let r = s(a, b); if r != 0 { return r > 0 ? a : b } }
        return a
    }
}

public struct ItemRecord: Codable, Equatable {
    public var title = "", composer = "", sha = "", ext = ""
    public var difficulty = 0, seconds = 0, measures = 0
    public var addedAt: Int64 = 0
    public var partIndex = 0
    public var partNames: [String] = []
    public var updatedAt: Int64 = 0
    public var deleted = false
    public init() {}

    static func newer(_ a: ItemRecord, _ b: ItemRecord) -> ItemRecord {
        Rank.larger(a, b, { Rank.number($0.updatedAt, $1.updatedAt) }, { Rank.flag($0.deleted, $1.deleted) }, { Rank.text($0.sha, $1.sha) },
                    { Rank.text($0.title, $1.title) }, { Rank.text($0.composer, $1.composer) }, { Rank.number($0.partIndex, $1.partIndex) })
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""; composer = try c.decodeIfPresent(String.self, forKey: .composer) ?? ""
        sha = try c.decodeIfPresent(String.self, forKey: .sha) ?? ""; ext = try c.decodeIfPresent(String.self, forKey: .ext) ?? ""
        difficulty = try c.decodeIfPresent(Int.self, forKey: .difficulty) ?? 0; seconds = try c.decodeIfPresent(Int.self, forKey: .seconds) ?? 0
        measures = try c.decodeIfPresent(Int.self, forKey: .measures) ?? 0; addedAt = try c.decodeIfPresent(Int64.self, forKey: .addedAt) ?? 0
        partIndex = try c.decodeIfPresent(Int.self, forKey: .partIndex) ?? 0; partNames = try c.decodeIfPresent([String].self, forKey: .partNames) ?? []
        updatedAt = try c.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? 0; deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
    }
}

public struct ProgressState: Codable, Equatable {
    /// 日期 → 设备 → 练习毫秒数。
    public var days: [String: [String: Int64]] = [:]
    public var pieces: [String: PieceState] = [:]
    public var lessons: [String: LessonState] = [:]
    public var plan: PlanState?
    public init() {}

    func merged(_ o: ProgressState) -> ProgressState {
        var r = ProgressState()
        r.days = days.merging(o.days) { $0.merging($1, uniquingKeysWith: max) }
        r.pieces = pieces.merging(o.pieces) { $0.merged($1) }
        r.lessons = lessons.merging(o.lessons) { $0.merged($1) }
        if let a = plan, let b = o.plan { r.plan = a.merged(b) } else { r.plan = plan ?? o.plan }
        return r
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        days = try c.decodeIfPresent([String: [String: Int64]].self, forKey: .days) ?? [:]
        pieces = try c.decodeIfPresent([String: PieceState].self, forKey: .pieces) ?? [:]
        lessons = try c.decodeIfPresent([String: LessonState].self, forKey: .lessons) ?? [:]
        plan = try c.decodeIfPresent(PlanState.self, forKey: .plan)
    }
}

public struct PieceState: Codable, Equatable {
    public var bestPercent = 0
    public var bestSpeed = 0.0
    /// 设备 → 累计练习毫秒数。
    public var practice: [String: Int64] = [:]
    public var lastPlayedAt: Int64 = 0
    public var measures: [String: Int] = [:]
    public var speed = 1.0
    public var stages: [String: Int] = [:]
    public var nextStage = ""
    public var learnedAll = false
    public init() {}

    private var quality: Double { Double(bestPercent) * min(bestSpeed, 1) }

    func merged(_ o: PieceState) -> PieceState {
        var r = PieceState()
        let best = Rank.larger(self, o, { Rank.number($0.quality, $1.quality) }, { Rank.number($0.bestPercent, $1.bestPercent) }, { Rank.number($0.bestSpeed, $1.bestSpeed) })
        let order = Rank.number(lastPlayedAt, o.lastPlayedAt)
        let ahead = Rank.larger(self, o, { Rank.number($0.stages.count, $1.stages.count) }, { Rank.number($0.lastPlayedAt, $1.lastPlayedAt) }, { Rank.text($0.nextStage, $1.nextStage) })
        r.bestPercent = best.bestPercent; r.bestSpeed = best.bestSpeed
        r.practice = practice.merging(o.practice, uniquingKeysWith: max)
        r.lastPlayedAt = max(lastPlayedAt, o.lastPlayedAt)
        r.measures = measures.merging(o.measures) { order > 0 ? $0 : order < 0 ? $1 : max($0, $1) }
        r.speed = order > 0 ? speed : order < 0 ? o.speed : max(speed, o.speed)
        r.stages = stages.merging(o.stages, uniquingKeysWith: max)
        r.learnedAll = learnedAll || o.learnedAll
        r.nextStage = r.learnedAll ? "" : ahead.nextStage
        return r
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        bestPercent = try c.decodeIfPresent(Int.self, forKey: .bestPercent) ?? 0; bestSpeed = try c.decodeIfPresent(Double.self, forKey: .bestSpeed) ?? 0
        practice = try c.decodeIfPresent([String: Int64].self, forKey: .practice) ?? [:]; lastPlayedAt = try c.decodeIfPresent(Int64.self, forKey: .lastPlayedAt) ?? 0
        measures = try c.decodeIfPresent([String: Int].self, forKey: .measures) ?? [:]; speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? 1
        stages = try c.decodeIfPresent([String: Int].self, forKey: .stages) ?? [:]; nextStage = try c.decodeIfPresent(String.self, forKey: .nextStage) ?? ""
        learnedAll = try c.decodeIfPresent(Bool.self, forKey: .learnedAll) ?? false
    }
}

public struct LessonState: Codable, Equatable {
    /// 1 学会，0 跳过，nil 没学过。
    public var value: Int?
    public var day: Int64?
    public var round = 0
    public var markedAt: Int64 = 0
    public var step = 0
    public var stepAt: Int64 = 0
    public init() {}

    func merged(_ o: LessonState) -> LessonState {
        let mark = Rank.larger(self, o, { Rank.number($0.markedAt, $1.markedAt) }, { Rank.number($0.value ?? -1, $1.value ?? -1) }, { Rank.number($0.round, $1.round) }, { Rank.number($0.day ?? -1, $1.day ?? -1) })
        let at = Rank.larger(self, o, { Rank.number($0.stepAt, $1.stepAt) }, { Rank.number($0.step, $1.step) })
        var r = mark
        r.step = at.step; r.stepAt = at.stepAt
        return r
    }

    /// 学完以后，之前停在第几步就没有意义了。
    public var currentStep: Int { markedAt > stepAt ? 0 : step }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        value = try c.decodeIfPresent(Int.self, forKey: .value); day = try c.decodeIfPresent(Int64.self, forKey: .day)
        round = try c.decodeIfPresent(Int.self, forKey: .round) ?? 0; markedAt = try c.decodeIfPresent(Int64.self, forKey: .markedAt) ?? 0
        step = try c.decodeIfPresent(Int.self, forKey: .step) ?? 0; stepAt = try c.decodeIfPresent(Int64.self, forKey: .stepAt) ?? 0
    }
}

/// 条目内容两端原样传递，只有“哪些做完了”需要合并。
public struct PlanState: Codable, Equatable {
    public var day: Int64
    public var basis: String
    public var madeAt: Int64
    public var items: [JSONValue]
    public var done: [String]
    public init(day: Int64, basis: String, madeAt: Int64, items: [JSONValue], done: [String]) { self.day = day; self.basis = basis; self.madeAt = madeAt; self.items = items; self.done = done }

    func merged(_ o: PlanState) -> PlanState {
        var last = Rank.larger(self, o, { Rank.number($0.day, $1.day) }, { Rank.number($0.madeAt, $1.madeAt) }, { Rank.text($0.basis, $1.basis) }, { Rank.number($0.items.count, $1.items.count) })
        if day == o.day { last.done = Set(done + o.done).sorted { Rank.text($0, $1) < 0 } }
        return last
    }
}

public struct SharedSettings: Codable, Equatable {
    public var values: [String: String] = [:]
    public var at: Int64 = 0
    public init() {}
    private var flat: String { values.sorted { Rank.text($0.key, $1.key) < 0 }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n") }
    func merged(_ o: SharedSettings) -> SharedSettings {
        Rank.larger(self, o, { Rank.number($0.at, $1.at) }, { Rank.number($0.values.count, $1.values.count) }, { Rank.text($0.flat, $1.flat) })
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        values = try c.decodeIfPresent([String: String].self, forKey: .values) ?? [:]; at = try c.decodeIfPresent(Int64.self, forKey: .at) ?? 0
    }
}

/// 修改时间：保证比旧值新，不受时钟回拨影响。
public func stamp(_ old: Int64) -> Int64 { max(Int64(Date().timeIntervalSince1970 * 1000), old + 1) }

/// 任意 JSON。
public enum JSONValue: Codable, Equatable {
    case null, bool(Bool), int(Int64), double(Double), string(String), array([JSONValue]), object([String: JSONValue])

    public init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if c.decodeNil() { self = .null } else if let v = try? c.decode(Bool.self) { self = .bool(v) } else if let v = try? c.decode(Int64.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) } else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) } else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to e: Encoder) throws {
        var c = e.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    public subscript(_ key: String) -> JSONValue? { if case .object(let o) = self { return o[key] }; return nil }
    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var int: Int? { if case .int(let i) = self { return Int(i) }; return nil }
    public var double: Double? { switch self { case .double(let d): return d; case .int(let i): return Double(i); default: return nil } }
    public var array: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
}
