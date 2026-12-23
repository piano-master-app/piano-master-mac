import AVFoundation
import os

/// 采样钢琴，与安卓端 PianoSynth 相同的声音。混音在音频线程里完成，循环内不分配内存、不等锁；
/// 其他线程把指令放进队列，可以在 MIDI 回调里直接调用。
final class PianoSynth {
    static let shared = PianoSynth()
    enum Channel: Int { case user = 0, auto = 1 }

    private struct Command { var type: Int32, channel: Int32, a: Int32, b: Int32 }
    private struct Voice {
        var root = -1, midi = 0, channel = 0
        var pcm: Pcm?
        var pos = 0.0, step = 1.0
        var gain: Float = 0, level: Float = 1, lowpass: Float = 1, memory: Float = 0, left: Float = 0.7, right: Float = 0.7
        var releasing = false, sustained = false
        var age: Int64 = 0
    }
    private struct Pcm { var data: UnsafePointer<Int16>, count: Int }

    var volume: Float = 0.8
    var clickVolume: Float = 0.6
    private let engine = AVAudioEngine()
    private var node: AVAudioSourceNode?
    private var rate = 48_000.0

    // 指令队列：多个线程写，音频线程读。音频线程只尝试加锁，拿不到就下一周期再取，绝不等待
    private let lock = OSAllocatedUnfairLock()
    private let queue = UnsafeMutablePointer<Command>.allocate(capacity: 512)
    private var head = 0, tail = 0

    // 只在音频线程上读写
    private let voices = UnsafeMutablePointer<Voice>.allocate(capacity: maxVoices)
    private let sustain = UnsafeMutablePointer<Bool>.allocate(capacity: 16)
    private var clock: Int64 = 0
    private var clickPos = -1, clickHigh = false
    private var release: Float = 0, releaseFree: Float = 0
    /// 音高 → 最近的采样。载入期间逐步补全；指针换上后不再释放，音频线程随时可读。
    private let table = UnsafeMutablePointer<Pcm>.allocate(capacity: 128)
    private let roots = UnsafeMutablePointer<Int>.allocate(capacity: 128)

    private static let maxVoices = 56
    private static let sampleRate = 44_100.0

    private init() {
        voices.initialize(repeating: Voice(), count: Self.maxVoices)
        sustain.initialize(repeating: false, count: 16)
        queue.initialize(repeating: Command(type: 0, channel: 0, a: 0, b: 0), count: 512)
        let silent = UnsafeMutablePointer<Int16>.allocate(capacity: 2); silent.initialize(repeating: 0, count: 2)
        table.initialize(repeating: Pcm(data: silent, count: 0), count: 128)
        roots.initialize(repeating: -1, count: 128)
        DispatchQueue.global(qos: .userInitiated).async { self.loadSamples() }
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in self?.restart() }
    }

    // MARK: 控制

    private func send(_ type: Int32, _ channel: Int, _ a: Int, _ b: Int) {
        lock.lock(); defer { lock.unlock() }
        let next = (tail + 1) % 512
        guard next != head else { return }
        queue[tail] = Command(type: type, channel: Int32(channel), a: Int32(a), b: Int32(b)); tail = next
    }
    func noteOn(_ midi: Int, _ velocity: Int, _ c: Channel = .user) { send(1, c.rawValue, min(max(midi, 0), 127), min(max(velocity, 1), 127)) }
    func noteOff(_ midi: Int, _ c: Channel = .user) { send(2, c.rawValue, min(max(midi, 0), 127), 0) }
    func pedal(_ down: Bool, _ c: Channel = .user) { send(3, c.rawValue, down ? 1 : 0, 0) }
    func click(_ downbeat: Bool) { send(4, 0, downbeat ? 1 : 0, 0) }
    func allOff() { send(5, 0, 0, 0) }

    /// 打开练习窗口时调用。重复调用没有影响。
    func start() {
        guard !engine.isRunning else { return }
        let hardware = engine.outputNode.outputFormat(forBus: 0).sampleRate
        rate = hardware > 0 ? hardware : 48_000
        release = Float(exp(-1 / (rate * 0.085))); releaseFree = Float(exp(-1 / (rate * 0.9)))
        if let node { engine.detach(node) }
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let n = AVAudioSourceNode(format: format) { [unowned self] _, _, frames, list in
            let b = UnsafeMutableAudioBufferListPointer(list)
            self.render(b[0].mData!.assumingMemoryBound(to: Float.self), b[1].mData!.assumingMemoryBound(to: Float.self), Int(frames))
            return noErr
        }
        node = n
        engine.attach(n)
        engine.connect(n, to: engine.mainMixerNode, format: format)
        shortenBuffer()
        do { try engine.start() } catch { NSLog("声音启动失败：%@", error.localizedDescription) }
    }

    /// 换了耳机、音箱后重新启动。
    private func restart() { engine.stop(); start() }

    /// 把这个程序的输出缓冲缩短到约 5 毫秒，按键到出声更跟手。
    private func shortenBuffer() {
        guard let unit = engine.outputNode.audioUnit else { return }
        var frames: UInt32 = 256
        AudioUnitSetProperty(unit, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, &frames, UInt32(MemoryLayout<UInt32>.size))
    }

    // MARK: 混音（音频线程）

    private func render(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, _ frames: Int) {
        if lock.lockIfAvailable() {
            while head != tail { run(queue[head]); head = (head + 1) % 512 }
            lock.unlock()
        }
        for i in 0..<frames { left[i] = 0; right[i] = 0 }
        clock += Int64(frames)
        for k in 0..<Self.maxVoices where voices[k].root >= 0 {
            var v = voices[k]
            let pcm = v.pcm!, fade = v.midi >= 89 ? releaseFree : release // 高音区没有制音器，松键后自然衰减
            let gl = v.gain * v.left / 32_768, gr = v.gain * v.right / 32_768
            for i in 0..<frames {
                let p = Int(v.pos)
                if p + 1 >= pcm.count { v.level = 0; break }
                let f = Float(v.pos - Double(p)), a = Float(pcm.data[p]), x = a + (Float(pcm.data[p + 1]) - a) * f
                v.memory += (x - v.memory) * v.lowpass
                if v.releasing { v.level *= fade }
                let y = v.memory * v.level
                left[i] += y * gl; right[i] += y * gr
                v.pos += v.step
            }
            if v.level < 0.0006 { v.root = -1 }
            voices[k] = v
        }
        let vol = volume * 1.5
        for i in 0..<frames { // 柔和限幅，和弦密集时不爆音
            let l = left[i] * vol, r = right[i] * vol
            left[i] = l / (1 + abs(l) * 0.35); right[i] = r / (1 + abs(r) * 0.35)
        }
        if clickPos >= 0 {
            let freq = clickHigh ? 1760.0 : 1175.0
            for i in 0..<frames {
                let t = Double(clickPos) / rate
                clickPos += 1
                let y = Float(sin(2 * .pi * freq * t) * exp(-t * 70)) * clickVolume * 0.55
                left[i] += y; right[i] += y
                if t > 0.08 { clickPos = -1; break }
            }
        }
        for i in 0..<frames { left[i] = min(max(left[i], -1), 1); right[i] = min(max(right[i], -1), 1) }
    }

    private func run(_ c: Command) {
        let ch = Int(c.channel), a = Int(c.a)
        switch c.type {
        case 1: begin(ch, a, Int(c.b))
        case 2: for k in 0..<Self.maxVoices where voices[k].root >= 0 && voices[k].midi == a && voices[k].channel == ch && !voices[k].releasing {
                if sustain[ch] { voices[k].sustained = true } else { voices[k].releasing = true }
            }
        case 3:
            sustain[ch] = a == 1
            if a == 0 { for k in 0..<Self.maxVoices where voices[k].sustained && voices[k].channel == ch { voices[k].sustained = false; voices[k].releasing = true } }
        case 4: clickPos = 0; clickHigh = a == 1
        default: for i in 0..<16 { sustain[i] = false }; for k in 0..<Self.maxVoices { voices[k].releasing = true }
        }
    }

    private func begin(_ channel: Int, _ midi: Int, _ velocity: Int) {
        let root = roots[midi]
        guard root >= 0 else { return }
        var slot = 0, worst = Float.greatestFiniteMagnitude
        for k in 0..<Self.maxVoices {
            // 同一个键再次按下，前一次的余音快速收掉
            if voices[k].root >= 0, voices[k].midi == midi, voices[k].channel == channel { voices[k].releasing = true; voices[k].sustained = false }
            let v = voices[k]
            let score = v.root < 0 ? -1 : v.level * v.gain * (v.releasing ? 0.2 : 1) + 1 / Float(1 + clock - v.age)
            if score < worst { worst = score; slot = k }
        }
        let vel = Float(velocity) / 127, pan = min(max(Float(midi - 64) / 44, -1), 1) * 0.35
        voices[slot] = Voice(root: root, midi: midi, channel: channel, pcm: table[midi], pos: 0, step: pow(2, Double(midi - root) / 12) * Self.sampleRate / rate,
                             gain: pow(vel, 1.6) * 0.55, level: 1, lowpass: min(0.18 + 0.82 * pow(vel, 1.3), 1), memory: 0, left: 0.707 * (1 - pan), right: 0.707 * (1 + pan), age: clock)
    }

    // MARK: 采样

    private func loadSamples() {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("piano"), let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        let steps: [Character: Int] = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]
        let named = files.filter { $0.pathExtension == "wav" }.compactMap { u -> (URL, Int)? in
            let n = u.deletingPathExtension().lastPathComponent
            guard let s = steps[n.first!], let o = n.last?.wholeNumberValue else { return nil }
            return (u, (o + 1) * 12 + s + (n.contains("s") ? 1 : 0))
        }.sorted { abs($0.1 - 62) < abs($1.1 - 62) }
        var loaded: [(root: Int, pcm: Pcm)] = []
        let guarded = NSLock()
        DispatchQueue.concurrentPerform(iterations: named.count) { i in
            guard let d = try? Data(contentsOf: named[i].0), let pcm = Self.decode(d) else { NSLog("采样 %@ 读不了", named[i].0.lastPathComponent); return }
            guarded.lock(); defer { guarded.unlock() }
            loaded.append((named[i].1, pcm))
            // 每好一个就能用，不必等全部载入。先换数据再换音高，音频线程不会读到不配套的
            lock.lock(); defer { lock.unlock() }
            for m in 0..<128 { let best = loaded.min { abs($0.root - m) < abs($1.root - m) }!; table[m] = best.pcm; roots[m] = best.root }
        }
    }

    private static let index = [-1, -1, -1, -1, 2, 4, 6, 8]
    private static let stepTable = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143,
        157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552,
        1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487,
        12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767,
    ]

    /// 解开单声道 IMA ADPCM 的 WAV。
    private static func decode(_ data: Data) -> Pcm? {
        let b = [UInt8](data)
        func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        var block = 1024, at = 12
        while at + 8 <= b.count {
            let id = String(decoding: b[at..<(at + 4)], as: UTF8.self), size = u32(at + 4)
            at += 8
            if id == "fmt " { guard u16(at) == 0x11, u16(at + 2) == 1, u32(at + 4) == Int(sampleRate) else { return nil }; block = u16(at + 12) }
            if id == "data" {
                let end = min(at + size, b.count), room = ((end - at + block - 1) / block) * ((block - 4) * 2 + 1)
                let out = UnsafeMutablePointer<Int16>.allocate(capacity: room)
                var n = 0, p = at
                while p + 4 <= end {
                    var value = Int(Int16(bitPattern: UInt16(u16(p)))), idx = min(max(Int(Int8(bitPattern: b[p + 2])), 0), 88)
                    out[n] = Int16(value); n += 1
                    let stop = min(p + block, end)
                    for k in 0..<max((stop - p - 4) * 2, 0) {
                        let code = Int(b[p + 4 + k >> 1] >> UInt8((k & 1) << 2)) & 0xF, step = stepTable[idx]
                        var diff = step >> 3
                        if code & 1 != 0 { diff += step >> 2 }
                        if code & 2 != 0 { diff += step >> 1 }
                        if code & 4 != 0 { diff += step }
                        value = min(max(code & 8 != 0 ? value - diff : value + diff, -32_768), 32_767)
                        idx = min(max(idx + index[code & 7], 0), 88)
                        out[n] = Int16(value); n += 1
                    }
                    p += block
                }
                return Pcm(data: UnsafePointer(out), count: n)
            }
            at += size + (size & 1)
        }
        return nil
    }
}
