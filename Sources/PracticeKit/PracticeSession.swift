import Foundation

// 对应安卓端 score/PracticeSession.kt。改动时两边一起改。

public enum PracticeMode: String, Codable, CaseIterable { case listen = "LISTEN", wait = "WAIT", tempo = "TEMPO" }

public enum Judgement: String, CaseIterable { case perfect = "PERFECT", good = "GOOD", early = "EARLY", late = "LATE", missed = "MISSED" }

public struct PracticeConfig {
    public var mode: PracticeMode
    public var hands: Set<Hand>
    public var speed: Double
    /// 循环范围，演奏顺序中的小节序号，含两端。
    public var loop: ClosedRange<Int>?
    /// 只弹一遍 loop 范围就结束，不循环。
    public var once: Bool
    /// 从演奏顺序中的第几个小节开始；设了循环时以循环为准。
    public var from: Int
    public var accompany: Bool
    public var countInBeats: Int
    /// 每遍准确率达标后自动提速。
    public var autoSpeedUp: Bool
    public var targetSpeed: Double
    /// 节奏练习：只看按下的时机，不看音高。
    public var anyPitch: Bool
    /// 声音和按键的固定延迟补偿。
    public var latencyMs: Double

    public init(mode: PracticeMode = .wait, hands: Set<Hand> = [.right, .left], speed: Double = 1, loop: ClosedRange<Int>? = nil, once: Bool = false, from: Int = 0,
                accompany: Bool = true, countInBeats: Int = 0, autoSpeedUp: Bool = false, targetSpeed: Double = 1, anyPitch: Bool = false, latencyMs: Double = 0) {
        self.mode = mode; self.hands = hands; self.speed = speed; self.loop = loop; self.once = once; self.from = from
        self.accompany = accompany; self.countInBeats = countInBeats; self.autoSpeedUp = autoSpeedUp; self.targetSpeed = targetSpeed
        self.anyPitch = anyPitch; self.latencyMs = latencyMs
    }
}

public enum SessionEvent {
    case playNote(PerfNote)
    case stopNote(PerfNote)
    case pedal(Bool)
    case click(downbeat: Bool)
    /// 音符、判定、早晚多少毫秒（负数为早）。
    case judged(PerfNote, Judgement, Double)
    case wrong(midi: Int, expected: [Int])
    case stepChanged(Int)
    /// 上一遍的结果、下一遍的速度。
    case loopRestarted(RunResult, Double)
    case finished(RunResult)
}

public struct MeasureResult {
    public let written: Int, number: Int, expected: Int, hit: Int, wrong: Int
    public init(written: Int, number: Int, expected: Int, hit: Int, wrong: Int) {
        self.written = written; self.number = number; self.expected = expected; self.hit = hit; self.wrong = wrong
    }
    public var accuracy: Double { expected == 0 ? 1 : (Double(hit) / (Double(expected) + Double(wrong) * 0.5)).clamped(0, 1) }
}

public struct RunResult {
    public let expected: Int, hit: Int, perfect: Int, wrong: Int, early: Int, late: Int, measures: [MeasureResult], speed: Double
    public init(expected: Int, hit: Int, perfect: Int, wrong: Int, early: Int, late: Int, measures: [MeasureResult], speed: Double) {
        self.expected = expected; self.hit = hit; self.perfect = perfect; self.wrong = wrong
        self.early = early; self.late = late; self.measures = measures; self.speed = speed
    }
    public var accuracy: Double { expected == 0 ? 0 : (Double(hit) / (Double(expected) + Double(wrong) * 0.5)).clamped(0, 1) }
    public var percent: Int { roundHalfUp(accuracy * 100) }
    public var stars: Int { percent >= 95 ? 3 : percent >= 80 ? 2 : percent >= 60 ? 1 : 0 }

    /// 最需要重练的一段：准确率最低的小节，连同前后各一小节。
    public func weakest() -> ClosedRange<Int>? {
        guard let w = measures.filter({ $0.expected > 0 }).minBy({ $0.accuracy }), w.accuracy < 0.95 else { return nil }
        return max(w.written - 1, 0)...(w.written + 1)
    }
}

/// 一次练习的全部判定逻辑。不碰线程、声音和界面：外部按时钟调用 advance，按键时调用 press，
/// 产生的结果通过返回的事件列表交出去。
///
/// - 等待：走到下一组音之前停住，全部按对才继续。
/// - 跟拍：时间照常走，按下时与最近的目标音比较时机。
/// - 试听：全部由应用演奏。
public final class PracticeSession {
    public let timeline: Timeline
    public private(set) var config: PracticeConfig
    public private(set) var position = 0.0
    public private(set) var finished = false
    /// 当前高亮的步，用于光标。
    public private(set) var currentStep = -1

    private let startMs: Double
    private let endMs: Double
    private let required: [Step]
    private var nextRequired = 0
    /// 当前这一组里还没按对的音，次序与 Step.notes 相同（从低到高）。
    private var remaining: [PerfNote] = []
    private var stepClean = true
    /// 等待模式里，当前这一组音已经弹错几次。用来决定要不要给提示。
    public private(set) var missesOnStep = 0

    // 应用负责发声的音，按时间推进
    private let auto: [PerfNote]
    private var autoPtr = 0
    private var sounding: [PerfNote] = []
    private let pedals: [PedalMark]
    private var pedalPtr = 0
    private let beats: [Beat]
    private var beatPtr = 0

    // 跟拍模式里还没有结果的目标音；done 里存音符在时间轴上的序号
    private let targets: [PerfNote]
    private var missPtr = 0
    private var done = Set<Int>()

    private var expectedBy: [Int: Int] = [:]
    private var hitBy: [Int: Int] = [:]
    private var wrongBy: [Int: Int] = [:]
    private var perfect = 0
    private var early = 0
    private var late = 0

    public init(_ timeline: Timeline, _ config: PracticeConfig) {
        self.timeline = timeline
        self.config = config
        let end = timeline.measures.count - 1
        let first = (config.loop?.lowerBound ?? config.from).clamped(0, max(0, end))
        let last = config.loop?.upperBound.clamped(first, max(first, end)) ?? end
        func inRange(_ m: Int) -> Bool { m >= first && m <= last }
        startMs = timeline.measures[safe: first]?.startMs ?? 0
        endMs = timeline.measures[safe: last]?.endMs ?? 0
        func mine(_ n: PerfNote) -> Bool { config.hands.contains(n.hand) && inRange(n.measure) }
        targets = config.mode == .listen ? [] : timeline.notes.filter { mine($0) && !$0.grace }.stableSorted { $0.startMs < $1.startMs }
        required = timeline.steps.compactMap { s in
            guard inRange(s.measure) else { return nil }
            let notes = s.notes.filter(mine)
            return notes.isEmpty ? nil : Step(index: s.index, tick: s.tick, timeMs: s.timeMs, measure: s.measure, notes: notes)
        }
        auto = timeline.notes.filter {
            inRange($0.measure) && (config.mode == .listen || (config.accompany && !config.hands.contains($0.hand)))
        }.flatMap { $0.strokes.isEmpty ? [$0] : $0.strokes }.stableSorted { $0.startMs < $1.startMs }
        let (a, b) = (startMs, endMs)
        pedals = auto.isEmpty ? [] : timeline.pedals.filter { $0.timeMs >= a - 1 && $0.timeMs <= b }
        beats = timeline.beats.filter { $0.timeMs >= a - 0.01 && $0.timeMs < b - 0.01 }
        reset()
    }

    /// 一拍的长度（曲谱时间），用于预备拍。
    private var beatMs: Double { beats.count >= 2 ? beats[1].timeMs - beats[0].timeMs : 600 }

    /// 等待模式停在第一组音之前一点，伴奏要等按对了才响。
    private var origin: Double { config.mode == .wait ? startMs - Self.HOLD_MS : startMs - Double(config.countInBeats) * beatMs }

    private func reset() {
        position = origin
        countInLeft = config.mode == .wait ? 0 : config.countInBeats
        nextRequired = 0
        autoPtr = 0; pedalPtr = 0; beatPtr = 0; missPtr = 0
        done.removeAll()
        expectedBy.removeAll(); hitBy.removeAll(); wrongBy.removeAll()
        perfect = 0; early = 0; late = 0
        finished = false
        loadStep()
        for n in targets { expectedBy[written(n.measure), default: 0] += 1 }
        currentStep = timeline.steps.first { $0.timeMs >= startMs - 0.01 }?.index ?? -1
    }

    private var countInLeft = 0

    private func loadStep() {
        remaining = required[safe: nextRequired]?.notes ?? []
        stepClean = true
        missesOnStep = 0
    }

    private func written(_ played: Int) -> Int { timeline.measures[played].written.index }

    /// 光标应该停在哪一步：等待模式指向正在等的那一组。
    public var cursorStep: Int { config.mode == .wait ? required[safe: nextRequired]?.index ?? currentStep : currentStep }

    /// 预备拍还剩几拍；0 表示已经开始。
    public var countInRemaining: Int {
        position >= startMs || config.countInBeats == 0 ? 0 : truncated(((startMs - position) / beatMs - 1e-6).rounded(.up))
    }

    /// 当前应该按下的音（等待模式是整组，跟拍模式是下一组）。
    public func expected() -> [PerfNote] {
        switch config.mode {
        case .listen: return []
        case .wait: return remaining
        case .tempo:
            guard let f = targets.first(where: { !done.contains($0.index) && $0.startMs >= position - windowMs }) else { return [] }
            return targets.filter { $0.tick == f.tick && !done.contains($0.index) }
        }
    }

    public func setSpeed(_ speed: Double) { config.speed = speed.clamped(0.1, 2) }

    /// 真实时间过去 realMs 毫秒。
    public func advance(_ realMs: Double) -> [SessionEvent] {
        if finished { return [] }
        var out: [SessionEvent] = []
        var target = position + realMs * config.speed
        if config.mode == .wait, let s = required[safe: nextRequired] { target = min(target, max(position, s.timeMs - Self.HOLD_MS)) }
        moveTo(target, &out)
        if config.mode == .tempo { collectMisses(&out) }
        // 循环不等最后一个音的判定窗口，否则节拍会断开
        if position >= endMs { complete(&out) }
        return out
    }

    public func press(_ midi: Int) -> [SessionEvent] {
        if finished { return [] }
        var out: [SessionEvent] = []
        switch config.mode {
        case .listen: break
        case .wait: pressWait(midi, &out)
        case .tempo: pressTempo(midi, &out)
        }
        return out
    }

    private func pressWait(_ midi: Int, _ out: inout [SessionEvent]) {
        guard let step = required[safe: nextRequired] else { return }
        guard let at = remaining.firstIndex(where: { config.anyPitch || $0.midi == midi }) else {
            // 重按本组已经按对的音、弹倚音，都不算错
            if step.notes.contains(where: { $0.midi == midi }) { return }
            if timeline.notes.contains(where: { $0.grace && $0.midi == midi && abs($0.startMs - step.timeMs) < 500 }) { return }
            if ornament(midi, step.timeMs, 500) { return }
            stepClean = false
            missesOnStep += 1
            wrongBy[written(step.measure), default: 0] += 1
            out.append(.wrong(midi: midi, expected: remaining.map(\.midi)))
            return
        }
        let hit = remaining.remove(at: at)
        // 两手同音只需按一次
        for n in remaining where n.midi == hit.midi { judge(n, .perfect, 0, &out) }
        remaining.removeAll { $0.midi == hit.midi }
        judge(hit, stepClean ? .perfect : .good, 0, &out)
        if remaining.isEmpty {
            nextRequired += 1
            moveTo(max(position, step.timeMs), &out)
            loadStep()
        }
    }

    /// 正在弹颤音、波音时，来回弹到的音不算错。
    private func ornament(_ midi: Int, _ ms: Double, _ slack: Double) -> Bool {
        timeline.notes.contains { n in n.startMs - slack < ms && ms < n.endMs + slack && n.strokes.contains { $0.midi == midi } }
    }

    private var windowMs: Double { Self.WINDOW * config.speed }

    private func pressTempo(_ midi: Int, _ out: inout [SessionEvent]) {
        let now = position - config.latencyMs * config.speed
        let near = targets.filter { !done.contains($0.index) && (config.anyPitch || $0.midi == midi) && abs($0.startMs - now) <= windowMs }
            .minBy { abs($0.startMs - now) }
        guard let near else {
            if position < startMs - windowMs { return }           // 预备拍里试音
            if timeline.notes.contains(where: { $0.grace && $0.midi == midi && abs($0.startMs - now) < windowMs * 2 }) { return }
            if ornament(midi, now, windowMs) { return }
            if targets.contains(where: { done.contains($0.index) && $0.midi == midi && abs($0.startMs - now) <= windowMs }) { return }
            if let at = timeline.measures.last(where: { $0.startMs <= now }) ?? timeline.measures.first { wrongBy[at.written.index, default: 0] += 1 }
            out.append(.wrong(midi: midi, expected: expected().map(\.midi)))
            return
        }
        let delta = (now - near.startMs) / config.speed
        let j: Judgement = abs(delta) <= Self.PERFECT ? .perfect : abs(delta) <= Self.GOOD ? .good : delta < 0 ? .early : .late
        let same = targets.filter { !done.contains($0.index) && $0.tick == near.tick && (config.anyPitch || $0.midi == near.midi) }
        for n in same { judge(n, j, delta, &out) }
    }

    private func judge(_ n: PerfNote, _ j: Judgement, _ delta: Double, _ out: inout [SessionEvent]) {
        done.insert(n.index)
        if j != .missed { hitBy[written(n.measure), default: 0] += 1 }
        switch j {
        case .perfect: perfect += 1
        case .early: early += 1
        case .late: late += 1
        default: break
        }
        out.append(.judged(n, j, delta))
    }

    private func collectMisses(_ out: inout [SessionEvent], all: Bool = false) {
        let limit = position - (Self.WINDOW + config.latencyMs) * config.speed
        while missPtr < targets.count && (all || targets[missPtr].startMs < limit) {
            let n = targets[missPtr]
            missPtr += 1
            if !done.contains(n.index) { judge(n, .missed, 0, &out) }
        }
    }

    private func moveTo(_ target: Double, _ out: inout [SessionEvent]) {
        position = target
        while countInLeft > 0 && target >= startMs - Double(countInLeft) * beatMs {
            out.append(.click(downbeat: countInLeft == config.countInBeats)); countInLeft -= 1
        }
        while beatPtr < beats.count && beats[beatPtr].timeMs <= target { out.append(.click(downbeat: beats[beatPtr].downbeat)); beatPtr += 1 }
        while pedalPtr < pedals.count && pedals[pedalPtr].timeMs <= target { out.append(.pedal(pedals[pedalPtr].down)); pedalPtr += 1 }
        sounding.removeAll { n in
            guard n.endMs - Self.RELEASE_GAP <= target else { return false }
            out.append(.stopNote(n))
            return true
        }
        while autoPtr < auto.count && auto[autoPtr].startMs <= target {
            let n = auto[autoPtr]
            autoPtr += 1
            out.append(.playNote(n)); sounding.append(n)
        }
        let step = timeline.stepAt(target + 0.01)
        if step > currentStep || (step >= 0 && step < currentStep && target >= startMs) {
            currentStep = step
            out.append(.stepChanged(step))
        }
    }

    private func complete(_ out: inout [SessionEvent]) {
        for n in sounding { out.append(.stopNote(n)) }
        sounding.removeAll()
        if !pedals.isEmpty { out.append(.pedal(false)) }
        collectMissesAtEnd(&out)
        let result = result()
        if config.loop != nil && !config.once {
            if config.autoSpeedUp && config.mode == .tempo && result.percent >= 90 {
                config.speed = min(config.speed + 0.05, max(config.targetSpeed, config.speed))
            }
            reset()
            // 循环衔接处不再数预备拍
            position = config.mode == .wait ? origin : startMs
            countInLeft = 0
            out.append(.loopRestarted(result, config.speed))
            out.append(.stepChanged(currentStep))
        } else {
            finished = true
            out.append(.finished(result))
        }
    }

    private func collectMissesAtEnd(_ out: inout [SessionEvent]) {
        if config.mode == .tempo { collectMisses(&out, all: true) }
    }

    public func result() -> RunResult {
        let measures = Set(expectedBy.keys).union(wrongBy.keys).sorted().map { w in
            MeasureResult(written: w, number: timeline.measures.first { $0.written.index == w }!.written.number,
                          expected: expectedBy[w] ?? 0, hit: hitBy[w] ?? 0, wrong: wrongBy[w] ?? 0)
        }
        return RunResult(expected: targets.count, hit: hitBy.values.reduce(0, +), perfect: perfect, wrong: wrongBy.values.reduce(0, +),
                         early: early, late: late, measures: measures, speed: config.speed)
    }

    public static let PERFECT = 70.0
    public static let GOOD = 140.0
    public static let WINDOW = 220.0
    private static let HOLD_MS = 1.0
    private static let RELEASE_GAP = 12.0
}
