import Foundation

// 对应安卓端 score/MidiStream.kt。改动时两边一起改。

/// 解析 MIDI 键盘发来的实时数据，支持省略状态字节、力度为 0 的松键、插在中间的实时消息。
public final class MidiStream {
    public enum Event: Equatable {
        case noteOn(midi: Int, velocity: Int)
        case noteOff(midi: Int)
        case sustain(down: Bool)
    }

    private let sink: (Event) -> Void
    private var status = 0
    private var d1 = -1
    private var sysex = false

    public init(_ sink: @escaping (Event) -> Void) { self.sink = sink }

    public func feed<S: Sequence>(_ bytes: S) where S.Element == UInt8 {
        for byte in bytes {
            let b = Int(byte)
            if b >= 0xF8 { continue }
            if b == 0xF0 { sysex = true; status = 0; d1 = -1 }
            else if b >= 0xF1 { sysex = false; status = 0; d1 = -1 }
            else if b >= 0x80 { sysex = false; status = b; d1 = -1 }
            else if sysex || status == 0 { continue }
            else { data(b) }
        }
    }

    private func data(_ b: Int) {
        let cmd = status & 0xF0
        if cmd == 0xC0 || cmd == 0xD0 { return }
        if d1 < 0 { d1 = b; return }
        let first = d1
        d1 = -1
        switch cmd {
        case 0x90: sink(b > 0 ? .noteOn(midi: first, velocity: b) : .noteOff(midi: first))
        case 0x80: sink(.noteOff(midi: first))
        case 0xB0: if first == 64 { sink(.sustain(down: b >= 64)) }
        default: break
        }
    }
}
