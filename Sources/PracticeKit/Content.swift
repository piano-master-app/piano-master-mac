import Foundation

// 课程和内置曲目。数据由安卓工程导出到 Resources/content（见 docs/practice-content.md），不要手改。
// 类型对应安卓端 score/content/Lessons.kt 和 Songs.kt。

public struct KeyHint: Codable, Equatable { public let midi: Int, label: String, hand: Hand }

public enum Picture: String, Codable, CaseIterable {
    case posture = "POSTURE", handShape = "HAND_SHAPE", rightFingers = "RIGHT_FINGERS", leftFingers = "LEFT_FINGERS", bothHands = "BOTH_HANDS"
    case noteValues = "NOTE_VALUES", eighths = "EIGHTHS", dotted = "DOTTED", grandStaff = "GRAND_STAFF"
}

/// 讲解页，可附插图、键盘图和五线谱图。checks 是需要学习者自己确认的动作，应用看不到姿势，只能提醒。
/// 课包里还可以附曲谱（score 是曲谱键），标出 measures 那几小节。
public struct InfoStep: Codable {
    public let title: String, text: String, keys: [KeyHint], staff: [Int], picture: Picture?, checks: [String]
    public var score: String? = nil, measures: ClosedRange<Int>? = nil
}

/// 随便按几个键，听听高低。
public struct TryKeysStep: Codable { public let title: String, text: String, count: Int }

/// 找琴键：依次提示，按对进入下一个。
public struct FindKeysStep: Codable {
    /// anyOctave：任意八度的同名键都算对。
    public struct Prompt: Codable { public let text: String, midi: Int, anyOctave: Bool }
    public let title: String, prompts: [Prompt]
}

/// 识谱：看五线谱上的音，按对应琴键。
public struct ReadNotesStep: Codable { public let title: String, pool: [Int], count: Int, hints: Bool }

public enum PlayView: String, Codable, CaseIterable { case fall = "FALL", both = "BOTH", staff = "STAFF" }

/// 弹一小段。view：还没学五线谱时用下落音符，学过之后逐步换成只看五线谱。
public struct PlayStep: Codable {
    public let title: String, text: String, hands: Set<Hand>, mode: PracticeMode, anyPitch: Bool, passPercent: Int, view: PlayView, speed: Double
    /// 曲谱的键。内置课程用 Content.sheet 取，课包用 CoursePack.sheet 取。
    public let score: String
    /// 只弹其中几小节：曲谱上标的小节号，含两端；空为整首。
    public var measures: ClosedRange<Int>? = nil
}

extension SheetMusic {
    /// 曲谱上标的小节号 → 小节序号。空是整首，返回空；一个都对不上也返回空。
    public func range(of numbers: ClosedRange<Int>?) -> ClosedRange<Int>? {
        guard let n = numbers, let a = measures.first(where: { n.contains($0.number) }), let b = measures.last(where: { n.contains($0.number) }) else { return nil }
        return a.index...b.index
    }
}

/// 在 JSON 里用 type 字段区分种类。
public enum LessonStep: Codable {
    case info(InfoStep), tryKeys(TryKeysStep), findKeys(FindKeysStep), readNotes(ReadNotesStep), play(PlayStep)

    public var title: String {
        switch self {
        case .info(let s): s.title
        case .tryKeys(let s): s.title
        case .findKeys(let s): s.title
        case .readNotes(let s): s.title
        case .play(let s): s.title
        }
    }

    private enum Key: String, CodingKey { case type }
    private enum Kind: String, Codable { case info, tryKeys, findKeys, readNotes, play }

    public init(from decoder: Decoder) throws {
        switch try decoder.container(keyedBy: Key.self).decode(Kind.self, forKey: .type) {
        case .info: self = .info(try InfoStep(from: decoder))
        case .tryKeys: self = .tryKeys(try TryKeysStep(from: decoder))
        case .findKeys: self = .findKeys(try FindKeysStep(from: decoder))
        case .readNotes: self = .readNotes(try ReadNotesStep(from: decoder))
        case .play: self = .play(try PlayStep(from: decoder))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .info(let s): try c.encode(Kind.info, forKey: .type); try s.encode(to: encoder)
        case .tryKeys(let s): try c.encode(Kind.tryKeys, forKey: .type); try s.encode(to: encoder)
        case .findKeys(let s): try c.encode(Kind.findKeys, forKey: .type); try s.encode(to: encoder)
        case .readNotes(let s): try c.encode(Kind.readNotes, forKey: .type); try s.encode(to: encoder)
        case .play(let s): try c.encode(Kind.play, forKey: .type); try s.encode(to: encoder)
        }
    }
}

public struct Lesson: Codable {
    public let id: String, title: String, goal: String, steps: [LessonStep]
    /// 课包里这一课主要弹的曲子，可以打开它的主页分段细练；内置课程没有。
    public var piece: String? = nil

    /// 复习时做的部分：只动手，不重看讲解。课包一课的步骤多，只做最后两步。
    public var reviewSteps: [LessonStep] {
        let hands = steps.filter { switch $0 { case .info, .tryKeys: false; case .play(let p): p.mode != .listen; default: true } }
        let some = piece != nil ? Array(hands.suffix(2)) : hands
        return some.isEmpty ? steps : some
    }
}
public struct LessonUnit: Codable { public let title: String, lessons: [Lesson] }

public enum Shelf: String, Codable, CaseIterable {
    case song = "SONG", technique = "TECHNIQUE"
    public var label: String { self == .song ? "曲目" : "基本功" }
}

/// 内置曲目，对应安卓端的 BuiltinPiece。
public struct Song: Codable {
    public let id: String, title: String, composer: String, difficulty: Int, shelf: Shelf
    /// 曲谱文件名（不带扩展名），用 Content.sheet 取。
    public let score: String
}

public enum Songs {
    /// 按学到的程度推荐还没学会的曲目，由易到难。
    public static func recommended(_ all: [Song], lessonsDone: Set<String>, finished: Set<String>, level: Level) -> [Song] {
        let max = lessonsDone.contains("chord-2") ? 5
            : lessonsDone.contains("both-2") || level == .reader ? 3
            : lessonsDone.contains("both-1") ? 2
            : lessonsDone.contains("right-2") || level == .some ? 1
            : 0
        return all.filter { $0.shelf == .song && $0.difficulty <= max && !finished.contains($0.id) }
    }
}

/// 课程、曲目和它们的曲谱。可以在多个线程里同时读取。
public final class Content: @unchecked Sendable {
    public let units: [LessonUnit]
    /// 与 units 相同。
    public var lessons: [LessonUnit] { units }
    public let allLessons: [Lesson]
    public let songs: [Song]
    private let scores: URL
    private var cache: [String: SheetMusic] = [:]
    private let lock = NSLock()

    private init(units: [LessonUnit], songs: [Song], scores: URL) {
        self.units = units; allLessons = units.flatMap(\.lessons); self.songs = songs; self.scores = scores
    }

    /// directory：程序包里的 content 目录。
    public static func load(from directory: URL) throws -> Content {
        func read<T: Decodable>(_ name: String) throws -> T { try JSONDecoder().decode(T.self, from: Data(contentsOf: directory.appendingPathComponent(name))) }
        return Content(units: try read("lessons.json"), songs: try read("songs.json"), scores: directory.appendingPathComponent("scores"))
    }

    public func lesson(_ id: String) -> Lesson? { allLessons.first { $0.id == id } }
    /// 下一课；id 不认识时返回第一课，与安卓端一致。
    public func next(after id: String) -> Lesson? { allLessons[safe: (allLessons.firstIndex { $0.id == id } ?? -1) + 1] }
    public func song(_ id: String) -> Song? { songs.first { $0.id == id } }

    public func recommended(lessons: Set<String>, finished: Set<String>, level: Level) -> [Song] {
        Songs.recommended(songs, lessonsDone: lessons, finished: finished, level: level)
    }

    /// 按曲谱文件名（不带扩展名）取曲谱，读过的会留在内存里。
    public func sheet(_ file: String) throws -> SheetMusic {
        lock.lock(); defer { lock.unlock() }
        if let s = cache[file] { return s }
        let s = try MusicXMLParser(file).parse(data(file))
        _ = s.engravingXML // 提前算好，之后各线程只读
        cache[file] = s
        return s
    }

    public func data(_ file: String) throws -> Data {
        guard let d = try? Data(contentsOf: scores.appendingPathComponent(file + ".musicxml")) else { throw ScoreFormatError("找不到内置曲谱“\(file)”") }
        return d
    }
}
