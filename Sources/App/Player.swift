import AVFoundation
import ScoreKit

/// 试听。用系统自带的钢琴音色。
@MainActor
final class Player {
    private let engine = AVAudioEngine()
    private let piano = AVAudioUnitSampler()
    private var timer: Timer?
    private var queue: [(time: Double, on: Bool, sound: Sound)] = []
    private var started = Date()
    private var sounding: [String: Int] = [:]
    private(set) var isPlaying = false
    var onChange: (([String]) -> Void)?  // 正在响的音
    var onStop: (() -> Void)?

    private func prepare() throws {
        guard !engine.isRunning else { return }
        if piano.engine == nil {
            engine.attach(piano)
            engine.connect(piano, to: engine.mainMixerNode, format: nil)
            let bank = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")
            try piano.loadSoundBankInstrument(at: bank, program: 0, bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: 0)
        }
        try engine.start()
    }

    func play(_ sounds: [Sound], from: Double, bpm: Int) throws {
        stop()
        try prepare()
        let beat = 60 / Double(max(bpm, 20))
        for s in sounds where s.start >= from - 0.001 {
            let t = (s.start - from) * beat
            queue.append((t, true, s)); queue.append((t + max(s.length * beat - 0.03, 0.05), false, s))
        }
        guard !queue.isEmpty else { return }
        // 同一时刻先松后按，重复的音才听得出来
        queue.sort { ($0.time, $0.on ? 1 : 0) < ($1.time, $1.on ? 1 : 0) }
        isPlaying = true
        started = Date().addingTimeInterval(0.1)
        let t = Timer(timeInterval: 0.005, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// 点选或修改一个音时响一下。
    func tap(_ midi: Int) {
        guard !isPlaying, (try? prepare()) != nil else { return }
        piano.startNote(UInt8(clamping: midi), withVelocity: 80, onChannel: 1)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [piano] in piano.stopNote(UInt8(clamping: midi), onChannel: 1) }
    }

    private func tick() {
        let now = Date().timeIntervalSince(started)
        var changed = false
        while let e = queue.first, e.time <= now {
            queue.removeFirst(); changed = true
            let key = UInt8(clamping: e.sound.midi)
            if e.on { piano.startNote(key, withVelocity: e.sound.staff == 1 ? 88 : 72, onChannel: 0); sounding[e.sound.id] = e.sound.midi }
            else { piano.stopNote(key, onChannel: 0); sounding[e.sound.id] = nil }
        }
        if changed { onChange?(Array(sounding.keys)) }
        if queue.isEmpty { stop() }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        for m in sounding.values { piano.stopNote(UInt8(clamping: m), onChannel: 0) }
        queue = []; sounding = [:]
        guard isPlaying else { return }
        isPlaying = false
        onChange?([]); onStop?()
    }
}
