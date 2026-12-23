import AppKit
import PracticeKit

enum KeyState { case none, user, ok, bad, autoRight, autoLeft }

/// 键盘每个键的显示状态。在练习线程和 MIDI 线程写，在主线程绘制时读。
final class KeyboardState {
    private let lock = NSLock()
    private var keys = [KeyState](repeating: .none, count: 128)
    private var hints: [Int: (finger: String?, hand: Hand)] = [:]
    /// 有变化时在主线程调用，同一轮里多次变化只调一次。
    var onChange: () -> Void = {}
    private var posted = false

    private func touch() {
        guard !posted else { return }
        posted = true
        DispatchQueue.main.async { self.lock.lock(); self.posted = false; self.lock.unlock(); self.onChange() }
    }
    func set(_ midi: Int, _ s: KeyState) { lock.lock(); defer { lock.unlock() }; if keys[midi] != s { keys[midi] = s; touch() } }
    subscript(_ midi: Int) -> KeyState { lock.lock(); defer { lock.unlock() }; return keys[midi] }
    func setHints(_ n: [(midi: Int, finger: String?, hand: Hand)]) { lock.lock(); defer { lock.unlock() }; hints = Dictionary(n.map { ($0.midi, ($0.finger, $0.hand)) }, uniquingKeysWith: { a, _ in a }); touch() }
    func clear() { lock.lock(); defer { lock.unlock() }; keys = [KeyState](repeating: .none, count: 128); hints = [:]; touch() }
    func snapshot() -> (keys: [KeyState], hints: [Int: (finger: String?, hand: Hand)]) { lock.lock(); defer { lock.unlock() }; return (keys, hints) }
}

/// 把判定、声音、键盘和曲谱显示接在一起，与安卓端 PracticeController 相同的行为。
/// 判定在单独的高优先级队列里按约 4 毫秒的间隔推进，不受界面卡顿影响。
final class PracticeController: KeyListener {
    let sheet: SheetMusic, timeline: Timeline
    private let pieceID: String?
    /// 只练曲谱上的这几个小节，弹一遍就结束；分步学习用。
    private let range: ClosedRange<Int>?
    private let anyPitch: Bool
    let keys = KeyboardState()
    let usedHands: Set<Hand>

    // 以下只在主线程上改，界面直接读
    private(set) var mode: PracticeMode
    private(set) var hands: Set<Hand>
    private(set) var speed: Double
    /// 循环范围，曲谱上的小节序号。
    private(set) var loop: ClosedRange<Int>?
    private(set) var metronome = false
    private(set) var autoSpeedUp = false
    private(set) var hintMode: HintMode
    private(set) var beat = 0, beatsPerMeasure = 4
    /// 试听完整放完的次数。
    private(set) var listened = 0
    private(set) var playing = false
    private(set) var countdown = 0
    var result: RunResult? { didSet { if result != nil { runs += 1 }; onChange() } }
    /// 完整弹完的次数，用来分辨是不是新的一遍。
    private(set) var runs = 0
    private(set) var lastLoop: RunResult?
    private(set) var loopCount = 0
    private(set) var feedback: Judgement?
    /// 以上任何一项变化后调用。
    var onChange: () -> Void = {}
    /// 弹完一遍；试听放完为 nil。
    var onRun: (RunResult?) -> Void = { _ in }
    /// 发给曲谱页面的指令。
    var draw: (String) -> Void = { _ in }

    private let lock = NSRecursiveLock()
    private let queue = DispatchQueue(label: "practice", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var session: PracticeSession!
    private var startMeasure = 0
    private var running = false
    private var lastTime = 0.0, stepSince = 0.0, lastInput = -1e9
    private var shownCursor = -2, shownCounting = false, shownMeasure = -1, shownExpect = "", shownHints: [Int] = [], stuckShown = false
    private var visited: Set<Int> = []
    private var practiced = 0.0
    private var js = ""
    private let keyPoints: Set<Int>
    /// 已判定音符的颜色，曲谱重新载入后要补画。
    private var marks: [String: String] = [:]
    private var prefs: Store.Prefs

    init(_ sheet: SheetMusic, _ timeline: Timeline, pieceID: String?, mode: PracticeMode, hands: Set<Hand> = [.right, .left], speed: Double = 1, anyPitch: Bool = false, range: ClosedRange<Int>? = nil, hints: HintMode = .always) {
        self.sheet = sheet; self.timeline = timeline; self.pieceID = pieceID; self.mode = mode; self.hands = hands; self.speed = speed; self.anyPitch = anyPitch; self.range = range; hintMode = hints
        usedHands = Set(timeline.notes.map(\.hand))
        let fingering = Fingering.recommend(timeline)
        timeline.notes.forEach { $0.suggested = fingering[$0.index] }
        keyPoints = Fingering.keyPoints(timeline, fingering)
        prefs = MainActor.assumeIsolated { Store.shared.prefs }
        session = PracticeSession(timeline, config())
        PianoSynth.shared.start()
        MidiHub.shared.add(self)
        locked { updateScore() }
    }

    private static func time() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
    private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
    var position: Double { locked { session.position } }

    private func config() -> PracticeConfig {
        let area = loop ?? range
        let first = timeline.measures[area.map { playedRange($0).lowerBound } ?? startMeasure].written
        return PracticeConfig(mode: mode, hands: hands, speed: speed, loop: area.map(playedRange), once: loop == nil && range != nil, from: startMeasure,
                              countInBeats: mode == .tempo ? min(max(first.nominal / first.beatTicks, 2), 4) : 0, autoSpeedUp: autoSpeedUp, targetSpeed: 1, anyPitch: anyPitch, latencyMs: Double(prefs.latencyMs))
    }

    /// 曲谱小节 → 演奏顺序中第一次出现的位置。
    private func playedRange(_ r: ClosedRange<Int>) -> ClosedRange<Int> {
        let a = timeline.measures.firstIndex { $0.written.index == r.lowerBound } ?? 0
        return a...((a..<timeline.measures.count).first { timeline.measures[$0].written.index == r.upperBound } ?? a)
    }

    /// 要标在音符旁的音名。
    func names(_ naming: Naming) -> [String: String] { Dictionary(timeline.notes.flatMap { n in n.ids.map { ($0, naming.of(n.midi)) } }, uniquingKeysWith: { a, _ in a }) }

    /// 要画到曲谱上的推荐指法：音符 id → 手指。反复演奏的同一个音只取第一次。
    func fingers(_ m: FingerMode) -> [String: Int] {
        guard m != .off else { return [:] }
        var out: [String: Int] = [:]
        for n in timeline.notes where n.finger == nil && (m == .all || keyPoints.contains(n.index)) { if let f = n.suggested, out[n.ids[0]] == nil { out[n.ids[0]] = f } }
        return out
    }

    // MARK: 设置（主线程）

    private func rebuild(_ change: () -> Void) {
        pause()
        change()
        locked {
            prefs = MainActor.assumeIsolated { Store.shared.prefs }
            session = PracticeSession(timeline, config())
            shownCursor = -2; shownMeasure = -1; shownExpect = ""; shownHints = []; visited = []; marks = [:]
            keys.clear()
        }
        lastLoop = nil; loopCount = 0; feedback = nil; beat = 0; countdown = 0
        draw("pm.clearMarks();pm.expect([],[]);pm.setWeak([]);")
        result = nil
        locked { updateScore() }
    }

    func setMode(_ m: PracticeMode) { rebuild { mode = m } }
    func setHands(_ h: Set<Hand>) { rebuild { hands = h; draw("pm.setDim(\(dim))") } }
    private var dim: String { hands.count == 2 || usedHands.count < 2 ? "null" : hands.contains(.right) ? "1" : "0" }

    func setLoop(_ r: ClosedRange<Int>?) {
        rebuild { loop = r; startMeasure = 0; draw(r.map { "pm.setLoop(\($0.lowerBound),\($0.upperBound));pm.toMeasure(\($0.lowerBound))" } ?? rangeBand) }
    }
    private var rangeBand: String { range.map { $0.count >= sheet.measures.count ? "pm.setLoop(null)" : "pm.setLoop(\($0.lowerBound),\($0.upperBound))" } ?? "pm.setLoop(null)" }

    func start(from written: Int) { rebuild { startMeasure = timeline.measures.firstIndex { $0.written.index == written } ?? 0 } }
    func restart() { rebuild { startMeasure = 0; draw("pm.toMeasure(\(loop?.lowerBound ?? range?.lowerBound ?? 0))") } }

    func setSpeed(_ s: Double) {
        speed = min(max((s * 100).rounded() / 100, 0.2), 1.5)
        locked { session.setSpeed(speed); shownCursor = -2 }
        onChange()
    }
    func toggleMetronome() { metronome.toggle(); onChange() }
    func setHints(_ m: HintMode) { hintMode = m; locked { updateScore() }; onChange() }
    func toggleAutoSpeedUp() { rebuild { autoSpeedUp.toggle() } }

    func practiceWeakSpot(_ r: ClosedRange<Int>) {
        mode = .wait
        setLoop(max(r.lowerBound, 0)...min(r.upperBound, sheet.measures.count - 1))
        play()
    }

    /// 曲谱排好版之后调用，补上光标和选区。
    func scoreReady() {
        locked {
            shownCursor = -2; shownExpect = ""
            for (cls, ids) in Dictionary(grouping: marks.keys, by: { marks[$0]! }) { js += "pm.mark([\(Self.list(ids))],'\(cls)');" }
        }
        draw("pm.setDim(\(dim));" + (loop.map { "pm.setLoop(\($0.lowerBound),\($0.upperBound))" } ?? rangeBand) + ";pm.toMeasure(\(loop?.lowerBound ?? range?.lowerBound ?? 0))")
        locked { updateScore() }
    }
    private static func list(_ ids: [String]) -> String { ids.map { "'\($0)'" }.joined(separator: ",") }

    func toggle() { playing ? pause() : play() }

    func play() {
        guard !playing else { return }
        if locked({ session.finished }) { rebuild { startMeasure = 0 } }
        playing = true
        locked { running = true; lastTime = Self.time(); shownCursor = -2 }
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(4), leeway: .microseconds(500))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume(); timer = t
        result = nil
    }

    func pause() {
        guard playing else { return }
        playing = false
        locked { running = false }
        timer?.cancel(); timer = nil
        silence()
        draw("pm.freeze()")
        flush()
        onChange()
    }

    func close() {
        pause()
        MidiHub.shared.remove(self)
        silence()
        onChange = {}; onRun = { _ in }; draw = { _ in }; keys.onChange = {}
    }

    private func silence() {
        PianoSynth.shared.allOff()
        if prefs.playOnInstrument { MidiHub.shared.allOff() }
        for i in 0..<128 where keys[i] == .autoLeft || keys[i] == .autoRight { keys.set(i, .none) }
    }

    private func flush() {
        let ms = locked { let p = practiced; practiced = 0; return p }
        // 课程里的弹奏没有曲目编号，时间由课程页统一计，这里不重复算
        if ms > 1000, let pieceID { MainActor.assumeIsolated { Store.shared.addPractice(pieceID, Int64(ms)) } }
    }

    // MARK: 练习队列

    private func tick() {
        lock.lock(); defer { lock.unlock() }
        guard running else { return }
        let now = Self.time()
        // 电脑睡眠后恢复时，不一次跳过很长一段
        let dt = min(max(now - lastTime, 0), 100)
        lastTime = now
        handle(session.advance(dt))
        if hintMode == .stuck, mode == .wait, stuck != stuckShown { updateScore() }
        let c = session.countInRemaining
        if c != countShown { countShown = c; main { $0.countdown = c } }
        if mode != .listen, now - lastInput < 15_000 { practiced += dt }
    }
    private var countShown = 0

    private func main(_ f: @escaping (PracticeController) -> Void) { DispatchQueue.main.async { [weak self] in if let self { f(self); self.onChange() } } }

    private func handle(_ events: [SessionEvent]) {
        for e in events {
            switch e {
            case .playNote(let n):
                let v = min(max(Int(Double(n.velocity) * 0.9), 1), 127)
                if prefs.playOnInstrument { MidiHub.shared.playNote(n.midi, v) } else { PianoSynth.shared.noteOn(n.midi, v, .auto) }
                keys.set(n.midi, n.hand == .right ? .autoRight : .autoLeft)
            case .stopNote(let n):
                if prefs.playOnInstrument { MidiHub.shared.stopNote(n.midi) } else { PianoSynth.shared.noteOff(n.midi, .auto) }
                if keys[n.midi] == .autoLeft || keys[n.midi] == .autoRight { keys.set(n.midi, .none) }
            case .pedal(let down): if prefs.playOnInstrument { MidiHub.shared.playPedal(down) } else { PianoSynth.shared.pedal(down, .auto) }
            case .click(let downbeat):
                let m = timeline.measures.last { $0.startMs <= session.position + 1 }?.written
                main { $0.beat = downbeat ? 1 : $0.beat + 1; if let m { $0.beatsPerMeasure = m.nominal / m.beatTicks } }
                if metronome || session.countInRemaining > 0 { PianoSynth.shared.click(downbeat) }
            case .judged(let n, let j, _):
                let cls = j == .missed ? "bad" : "ok"
                n.ids.forEach { marks[$0] = cls }
                js += "pm.mark([\(Self.list(n.ids))],'\(cls)');"
                if mode == .tempo { main { $0.feedback = j } }
            case .wrong, .stepChanged: break
            case .loopRestarted(let r, let v):
                js += "pm.clearMarks();"; marks = [:]; shownCursor = -2; visited = []
                main { c in
                    c.lastLoop = r; c.loopCount += 1; c.speed = v
                    if c.mode != .listen, r.hit > 0, let id = c.pieceID { MainActor.assumeIsolated { Store.shared.saveResult(id, r, whole: false) } }
                }
            case .finished(let r): DispatchQueue.main.async { [weak self] in self?.finish(r) }
            }
        }
        updateScore()
    }

    private func finish(_ r: RunResult) {
        pause()
        locked { shownHints = []; shownExpect = ""; keys.setHints([]) }
        draw("pm.hideCursor();pm.expect([],[])")
        if mode == .listen { rebuild { startMeasure = 0 }; listened += 1; onChange(); onRun(nil); return }
        MainActor.assumeIsolated {
            guard let pieceID else { return }
            Store.shared.markPlan(.warmup, pieceID)
            if r.hit > 0 { Store.shared.saveResult(pieceID, r, whole: startMeasure == 0 && range == nil && hands.isSuperset(of: usedHands)) }
        }
        draw("pm.setWeak([\(r.measures.filter { $0.expected > 0 && $0.accuracy < 0.8 }.map { "\($0.written)" }.joined(separator: ","))])")
        result = r
        onRun(r)
    }

    /// 同步光标、提示音和琴键提示。持有锁时调用。
    private func updateScore() {
        let step = session.cursorStep, expected = session.expected()
        // 预备拍期间光标停在第一个音上，数完才开始往前滑
        let counting = session.countInRemaining > 0
        if step != shownCursor || counting != shownCounting, timeline.steps.indices.contains(step) {
            shownCursor = step; shownCounting = counting; stepSince = Self.time()
            let st = timeline.steps[step]
            if st.measure != shownMeasure {
                shownMeasure = st.measure
                let w = timeline.measures[st.measure].written.index
                // 反复到同一小节时，擦掉上一遍留下的颜色
                if !visited.insert(w).inserted {
                    let ids = Array(Set(timeline.notes.filter { timeline.measures[$0.measure].written.index == w }.flatMap(\.ids)))
                    ids.forEach { marks[$0] = nil }
                    js += "pm.clearMarks([\(Self.list(ids))]);"
                }
            }
            let next = timeline.steps.indices.contains(step + 1) ? timeline.steps[step + 1].timeMs : timeline.durationMs
            let ms = running && mode != .wait && !counting ? Int(max((next - max(session.position, st.timeMs)) / speed, 0)) : 0
            js += "pm.place(\(step),\(ms));"
        }
        if mode == .wait {
            func ids(_ h: Hand) -> String { Self.list(expected.filter { $0.hand == h }.map { $0.ids[0] }) }
            let call = "pm.expect([\(ids(.right))],[\(ids(.left))]);"
            if call != shownExpect { js += call; shownExpect = call }
        }
        stuckShown = stuck
        let hints = mode == .wait && (hintMode == .always || stuckShown) ? expected : []
        if hints.map(\.index) != shownHints { shownHints = hints.map(\.index); keys.setHints(hints.map { ($0.midi, $0.shownFinger, $0.hand) }) }
        if !js.isEmpty { let s = js; js = ""; DispatchQueue.main.async { [weak self] in self?.draw(s) } }
    }

    /// 卡住了：还没开始弹（告诉从哪个键起手）、同一组弹错两次，或停了五秒。
    private var stuck: Bool { hintMode == .stuck && mode == .wait && (!running || session.missesOnStep >= 2 || Self.time() - max(stepSince, lastInput) > 5000) }

    // MARK: 按键

    func keyDown(_ midi: Int, velocity: Int) { if prefs.monitorMidi { PianoSynth.shared.noteOn(midi, velocity) }; press(midi) }
    func keyUp(_ midi: Int) { if prefs.monitorMidi { PianoSynth.shared.noteOff(midi) }; keys.set(midi, .none) }
    func pedal(_ down: Bool) { if prefs.monitorMidi { PianoSynth.shared.pedal(down) } }

    /// 屏幕键盘和电脑键盘：必须由电脑发声。
    func touchDown(_ midi: Int) { PianoSynth.shared.noteOn(midi, 88); press(midi) }
    func touchUp(_ midi: Int) { PianoSynth.shared.noteOff(midi); keys.set(midi, .none) }

    private func press(_ midi: Int) {
        let events: [SessionEvent] = locked {
            lastInput = Self.time()
            // 等待模式下直接弹就开始，不用先去点播放
            if !running, mode == .wait, !session.finished, session.expected().contains(where: { anyPitch || $0.midi == midi }) { DispatchQueue.main.async { [weak self] in if self?.result == nil { self?.play() } } }
            let ev = running || mode == .wait ? session.press(midi) : []
            handle(ev)
            return ev
        }
        var s = KeyState.user
        for e in events {
            if case .judged(_, let j, _) = e, j != .missed { s = .ok; break }
            if case .wrong = e { s = .bad }
        }
        keys.set(midi, s)
    }
}
