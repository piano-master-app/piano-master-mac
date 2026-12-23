import Foundation

// 与安卓端 score/Model.kt 一一对应。改动时两边一起改。

/// 每个四分音符的 tick 数。10080 = 2^5·3^2·5·7，常见的三、五、六、七、九连音都能整除。
public let TPQ = 10080

public enum NoteType: String, CaseIterable {
    case long, breve, whole, half, quarter, eighth, n16 = "16th", n32 = "32nd", n64 = "64th", n128 = "128th"

    public var ticks: Int {
        switch self {
        case .long: TPQ * 16
        case .breve: TPQ * 8
        case .whole: TPQ * 4
        case .half: TPQ * 2
        case .quarter: TPQ
        case .eighth: TPQ / 2
        case .n16: TPQ / 4
        case .n32: TPQ / 8
        case .n64: TPQ / 16
        case .n128: TPQ / 32
        }
    }
    public var flags: Int { switch self { case .eighth: 1; case .n16: 2; case .n32: 3; case .n64: 4; case .n128: 5; default: 0 } }
    public func withDots(_ dots: Int) -> Int {
        var total = ticks, add = ticks
        for _ in 0..<max(0, dots) { add /= 2; total += add }
        return total
    }
    public static func of(_ name: String?) -> NoteType? { name.flatMap(NoteType.init) }
}

public enum Artic: String, CaseIterable {
    case staccato, staccatissimo, tenuto, accent, marcato = "strong-accent", trill = "trill-mark", turn, mordent, shortTrill = "inverted-mordent", fermata
    /// 在 MusicXML 里属于哪一组；fermata 不分组。
    public var group: String {
        switch self {
        case .staccato, .staccatissimo, .tenuto, .accent, .marcato: "articulations"
        case .trill, .turn, .mordent, .shortTrill: "ornaments"
        case .fermata: ""
        }
    }
}

public enum Grace { case acciaccatura, appoggiatura }
public enum BeamMode { case auto, none, begin, mid, end }
/// 同一组连音里的各个音共用一个对象；写谱时靠它分清前后两组。
public final class Tuplet: Equatable {
    public let actual: Int, normal: Int
    public init(_ actual: Int, _ normal: Int) { self.actual = actual; self.normal = normal }
    public static func == (a: Tuplet, b: Tuplet) -> Bool { a.actual == b.actual && a.normal == b.normal }
}
public enum TremoloKind { case single, start, stop }
/// marks 为斜杠条数。
public struct Tremolo: Equatable { public var kind: TremoloKind, marks: Int; public init(_ kind: TremoloKind, _ marks: Int) { self.kind = kind; self.marks = marks } }

public struct ScoreNote {
    public var id: String
    public var midi: Int
    /// 五度圈音名编号（14 = C，每加 1 升一个五度），用来区分升 C 与降 D。
    public var tpc: Int
    public var accidental: String?
    public var tieStart = false
    public var tieStop = false
    public var finger: String?
    public var silent = false
    /// 颤音、波音标了几根手指时，按弹的先后排列。
    public var fingers: [Int] = []
    public init(id: String, midi: Int, tpc: Int, accidental: String? = nil, tieStart: Bool = false, tieStop: Bool = false, finger: String? = nil, silent: Bool = false) {
        self.id = id; self.midi = midi; self.tpc = tpc; self.accidental = accidental; self.tieStart = tieStart; self.tieStop = tieStop; self.finger = finger; self.silent = silent
    }
}

/// 一个和弦或休止符。tick 相对所在小节开头；notes 为空表示休止符。
public struct ScoreEvent {
    public var id: String
    public var staff: Int
    public var voice: Int
    public var measure: Int
    public var tick: Int
    public var dur: Int
    public var type: NoteType
    public var dots = 0
    public var notes: [ScoreNote] = []
    public var grace: Grace?
    public var tuplets: [Tuplet] = []
    public var beamMode = BeamMode.auto
    public var beamGroup: String?
    public var stemUp: Bool?
    public var artics: Set<Artic> = []
    public var staffMove = 0
    public var arpeggio = false
    public var wholeMeasure = false
    public var lyrics: [String] = []
    public var tremolo: Tremolo?
    /// 颤音上方的升降号：1 升、-1 降、0 还原；没写为空。
    public var ornamentAlter: Int?
    public init(id: String, staff: Int, voice: Int, measure: Int, tick: Int, dur: Int, type: NoteType) {
        self.id = id; self.staff = staff; self.voice = voice; self.measure = measure; self.tick = tick; self.dur = dur; self.type = type
    }
    public var isRest: Bool { notes.isEmpty }
    public var displayStaff: Int { staff + staffMove }
}

public struct ClefChange { public var staff: Int, tick: Int, clef: Clef; public init(staff: Int, tick: Int, clef: Clef) { self.staff = staff; self.tick = tick; self.clef = clef } }

public enum Clef: CaseIterable {
    case g, g8va, g8vb, g15ma, g15mb, f, f8va, f8vb, f15mb, c3, c4, c1
    public var sign: String { switch self { case .g, .g8va, .g8vb, .g15ma, .g15mb: "G"; case .f, .f8va, .f8vb, .f15mb: "F"; default: "C" } }
    public var line: Int { switch self { case .g, .g8va, .g8vb, .g15ma, .g15mb: 2; case .c3: 3; case .c1: 1; default: 4 } }
    public var octave: Int { switch self { case .g8va, .f8va: 1; case .g8vb, .f8vb: -1; case .g15ma: 2; case .g15mb, .f15mb: -2; default: 0 } }

    public static func ofMuseScore(_ s: String) -> Clef {
        switch s {
        case "G", "0": .g
        case "G8va": .g8va
        case "G8vb", "G8vbp", "G8vbo", "G8vbc": .g8vb
        case "G15ma": .g15ma
        case "G15mb": .g15mb
        case "F", "4": .f
        case "F8va", "F_8va": .f8va
        case "F8vb": .f8vb
        case "F15mb": .f15mb
        case "C1": .c1
        case "C3": .c3
        case "C4": .c4
        default: s.hasPrefix("F") ? .f : .g
        }
    }
}

public struct TempoMark { public var tick: Int, qpm: Double, text: String?; public init(tick: Int, qpm: Double, text: String? = nil) { self.tick = tick; self.qpm = qpm; self.text = text } }
public struct DynamicMark { public var staff: Int, tick: Int, name: String, velocity: Int; public init(staff: Int, tick: Int, name: String, velocity: Int) { self.staff = staff; self.tick = tick; self.name = name; self.velocity = velocity } }
public struct HarmonyMark {
    public var staff: Int, tick: Int, rootTpc: Int?, bassTpc: Int?, kind: String
    public init(staff: Int, tick: Int, rootTpc: Int?, bassTpc: Int?, kind: String) { self.staff = staff; self.tick = tick; self.rootTpc = rootTpc; self.bassTpc = bassTpc; self.kind = kind }
}
public struct TextMark { public var staff: Int, tick: Int, text: String; public init(staff: Int, tick: Int, text: String) { self.staff = staff; self.tick = tick; self.text = text } }

public enum JumpUntil { case end, fine, coda }
public struct Jump {
    public var text: String, toSegno: Bool, until: JumpUntil, playRepeats: Bool
    public init(text: String, toSegno: Bool, until: JumpUntil, playRepeats: Bool) { self.text = text; self.toSegno = toSegno; self.until = until; self.playRepeats = playRepeats }
}

public final class Measure {
    public let index: Int, start: Int, length: Int, beats: Int, beatType: Int, fifths: Int
    public var events: [ScoreEvent] = []
    public var clefs: [ClefChange] = []
    public var tempos: [TempoMark] = []
    public var dynamics: [DynamicMark] = []
    public var harmonies: [HarmonyMark] = []
    public var texts: [TextMark] = []
    public var startRepeat = false
    /// 0 表示没有反复；否则为总演奏次数。
    public var endRepeat = 0
    public var endings: Set<Int> = []
    public var segno = false, coda = false, toCoda = false, fine = false
    public var jump: Jump?
    public var doubleBar = false
    /// 弱起或被拆分的小节，不占小节号。
    public var irregular = false
    /// 显示用的小节号；弱起小节为 0。
    public var number = 0
    public init(index: Int, start: Int, length: Int, beats: Int, beatType: Int, fifths: Int) {
        self.index = index; self.start = start; self.length = length; self.beats = beats; self.beatType = beatType; self.fifths = fifths
    }
    public var end: Int { start + length }
    public var nominal: Int { beats * TPQ * 4 / beatType }
    /// 一拍（按拍号分母，复拍子按附点）的长度。
    public var beatTicks: Int { beatType >= 8 && beats % 3 == 0 ? TPQ * 4 / beatType * 3 : TPQ * 4 / beatType }
}

public enum SpanKind { case pedal, crescendo, diminuendo, ottava }
/// 跨越一段范围的记号，起止都是曲谱绝对 tick（未展开反复）。
public struct Span { public var kind: SpanKind, staff: Int, start: Int, end: Int, octaves: Int; public init(kind: SpanKind, staff: Int, start: Int, end: Int, octaves: Int = 0) { self.kind = kind; self.staff = staff; self.start = start; self.end = end; self.octaves = octaves } }
public struct Slur { public var startEvent: String, endEvent: String; public init(startEvent: String, endEvent: String) { self.startEvent = startEvent; self.endEvent = endEvent } }

/// 可以演奏的曲谱，相当于安卓端的 Score。（ScoreKit.Score 是另一回事：核对照片时直接修改的 MusicXML 文档。）
public final class SheetMusic {
    public let title: String, composer: String, staffCount: Int, initialClefs: [Clef], measures: [Measure], spans: [Span], slurs: [Slur]
    /// 原始文件里全部乐器的名称，以及当前用的是哪一个。
    public let partNames: [String], partIndex: Int
    let sourceXML: String?
    public init(title: String, composer: String, staffCount: Int, initialClefs: [Clef], measures: [Measure], spans: [Span] = [], slurs: [Slur] = [], partNames: [String] = [], partIndex: Int = 0, sourceXML: String? = nil) {
        self.title = title; self.composer = composer; self.staffCount = staffCount; self.initialClefs = initialClefs; self.measures = measures; self.spans = spans; self.slurs = slurs
        self.partNames = partNames; self.partIndex = partIndex; self.sourceXML = sourceXML
    }

    /// 交给排版引擎的 MusicXML，其中每个音符的 id 与 ScoreNote.id 一致。
    public private(set) lazy var engravingXML: String = sourceXML ?? MusicXMLWriter(self).write()

    /// 附上推荐指法的版本。fingers 为音符 id → 手指。
    public func engravingXML(fingers: [String: Int]) -> String {
        if fingers.isEmpty { return engravingXML }
        if let sourceXML { return MusicXMLParser.addFingers(sourceXML, fingers) }
        return MusicXMLWriter(self, fingers: fingers).write()
    }

    /// 换掉曲名和作者，其余不变。
    public func withInfo(title: String, composer: String) -> SheetMusic {
        SheetMusic(title: title, composer: composer, staffCount: staffCount, initialClefs: initialClefs, measures: measures, spans: spans, slurs: slurs,
                   partNames: partNames, partIndex: partIndex, sourceXML: sourceXML)
    }

    public var noteCount: Int { measures.reduce(0) { $0 + $1.events.reduce(0) { $0 + $1.notes.count } } }

    /// 踏板的起止，按先后排好。换踩时前后两段常有重叠，前一段在后一段踩下时就结束，否则会把新踩的踏板松开；同一处标了两遍的只留长的。
    public private(set) lazy var pedals: [Span] = {
        let all = spans.filter { $0.kind == .pedal }.grouped { $0.start }.map { g in g.items.dropFirst().reduce(g.items[0]) { $1.end > $0.end ? $1 : $0 } }.stableSorted { $0.start < $1.start }
        return all.enumerated().map { i, s in Span(kind: s.kind, staff: s.staff, start: s.start, end: min(s.end, all[safe: i + 1]?.start ?? s.end)) }
    }()

    /// 八度记号带来的实际音高偏移（半音）。
    public func ottavaShift(staff: Int, at tick: Int) -> Int {
        12 * spans.filter { $0.kind == .ottava && $0.staff == staff && tick >= $0.start && tick < $0.end }.reduce(0) { $0 + $1.octaves }
    }
}

/// message 可直接给用户看。
public struct ScoreFormatError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

func floorMod(_ a: Int, _ b: Int) -> Int { let r = a % b; return r != 0 && (r < 0) != (b < 0) ? r + b : r }
func floorDiv(_ a: Int, _ b: Int) -> Int { let q = a / b; return a % b != 0 && (a < 0) != (b < 0) ? q - 1 : q }

private let fifthsOrder = Array("FCGDAEB")
/// 音名、升降（半音）、八度。
public struct Spelling: Equatable { public var step: Character, alter: Int, octave: Int }
public func spell(_ midi: Int, _ tpc: Int) -> Spelling {
    let alter = floorDiv(tpc + 1, 7) - 2
    return Spelling(step: fifthsOrder[floorMod(tpc + 1, 7)], alter: alter, octave: floorDiv(midi - alter, 12) - 1)
}
public func tpcOf(_ step: Character, _ alter: Int) -> Int { (fifthsOrder.firstIndex(of: step) ?? -1) - 1 + (alter + 2) * 7 }

/// 调号给某个音名带来的升降。
public func keyAlter(_ fifths: Int, _ step: Character) -> Int {
    let i = fifthsOrder.firstIndex(of: step) ?? 7
    return fifths > 0 && i < fifths ? 1 : fifths < 0 && 6 - i < -fifths ? -1 : 0
}

/// 按调号给一个 MIDI 音高选最自然的写法：以主音为中心，在五度圈上取 [-5, +6] 范围内的写法。
public func guessTpc(_ midi: Int, _ fifths: Int) -> Int {
    let center = 14 + fifths
    var t = 14 + floorMod(midi * 7, 12)
    while t > center + 6 { t -= 12 }
    while t < center - 5 { t += 12 }
    return t
}
