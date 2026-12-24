import CoreMIDI
import Foundation
import PracticeKit

protocol KeyListener: AnyObject {
    /// 在 MIDI 线程上调用。
    func keyDown(_ midi: Int, velocity: Int)
    func keyUp(_ midi: Int)
    func pedal(_ down: Bool)
}

/// 自动连接全部 MIDI 键盘（USB 和已配对的蓝牙），插上即用、拔掉自动断开。
final class MidiHub {
    static let shared = MidiHub()
    struct Device: Equatable { var id: MIDIUniqueID, name: String, canPlay: Bool }

    private(set) var devices: [Device] = []
    var onChange: [() -> Void] = []
    private var client = MIDIClientRef(), input = MIDIPortRef(), output = MIDIPortRef()
    private var connected: Set<MIDIEndpointRef> = []
    private var targets: [MIDIEndpointRef] = []
    private let lock = NSLock()
    private var listeners: [ObjectIdentifier: Weak] = [:]
    private struct Weak { weak var value: KeyListener? }

    private init() {}

    func start() {
        guard client == 0 else { return }
        MIDIClientCreateWithBlock("Piano Master" as CFString, &client) { [weak self] n in
            if n.pointee.messageID == .msgSetupChanged { DispatchQueue.main.async { self?.refresh() } }
        }
        MIDIInputPortCreateWithProtocol(client, loc("输入") as CFString, ._1_0, &input) { [weak self] list, _ in self?.receive(list) }
        MIDIOutputPortCreate(client, loc("输出") as CFString, &output)
        refresh()
    }

    func add(_ l: KeyListener) { lock.lock(); listeners[ObjectIdentifier(l)] = Weak(value: l); lock.unlock() }
    func remove(_ l: KeyListener) { lock.lock(); listeners[ObjectIdentifier(l)] = nil; lock.unlock() }
    private var all: [KeyListener] { lock.lock(); defer { lock.unlock() }; return listeners.values.compactMap(\.value) }

    private func text(_ o: MIDIObjectRef, _ key: CFString) -> String {
        var v: Unmanaged<CFString>?
        return MIDIObjectGetStringProperty(o, key, &v) == noErr ? (v?.takeRetainedValue() as String? ?? "") : ""
    }

    private func refresh() {
        let sources = (0..<MIDIGetNumberOfSources()).map(MIDIGetSource)
        for s in connected where !sources.contains(s) { MIDIPortDisconnectSource(input, s); connected.remove(s) }
        var found: [Device] = []
        targets = []
        // 系统自带的“网络会话”不是琴；IAC 是程序之间转发用的，照常接收但不当作一台琴显示
        func owner(_ e: MIDIEndpointRef) -> String { text(e, kMIDIPropertyDriverOwner) }
        let players = (0..<MIDIGetNumberOfDestinations()).map(MIDIGetDestination).filter { !owner($0).contains("RTP") && !owner($0).contains("IAC") }
        for s in sources where !owner(s).contains("RTP") {
            if !connected.contains(s), MIDIPortConnectSource(input, s, nil) == noErr { connected.insert(s) }
            if owner(s).contains("IAC") { continue }
            var id = MIDIUniqueID(), device = MIDIDeviceRef()
            MIDIObjectGetIntegerProperty(s, kMIDIPropertyUniqueID, &id)
            var entity = MIDIEntityRef(); MIDIEndpointGetEntity(s, &entity); MIDIEntityGetDevice(entity, &device)
            let mine = players.filter { p in var e = MIDIEntityRef(), d = MIDIDeviceRef(); MIDIEndpointGetEntity(p, &e); MIDIEntityGetDevice(e, &d); return device != 0 && d == device }
            targets += mine
            let name = text(s, kMIDIPropertyDisplayName)
            found.append(Device(id: id, name: name.isEmpty ? loc("MIDI 键盘") : name, canPlay: !mine.isEmpty))
        }
        guard found != devices else { return }
        devices = found
        onChange.forEach { $0() }
    }

    private func receive(_ list: UnsafePointer<MIDIEventList>) {
        let ls = all
        guard !ls.isEmpty else { return }
        for packet in list.unsafeSequence() {
            for word in packet.sequence() where word >> 28 == 0x2 { // 类型 2：MIDI 1.0 通道消息，一个字一条
                let status = Int(word >> 20) & 0xF, a = Int(word >> 8) & 0x7F, b = Int(word) & 0x7F
                switch status {
                case 0x9 where b > 0: ls.forEach { $0.keyDown(a, velocity: b) }
                case 0x8, 0x9: ls.forEach { $0.keyUp(a) }
                case 0xB where a == 64: ls.forEach { $0.pedal(b >= 64) }
                case 0xB where a == 123 || a == 120: (0..<128).forEach { k in ls.forEach { $0.keyUp(k) } }
                default: break
                }
            }
        }
    }

    // MARK: 让电钢琴发声

    func playNote(_ midi: Int, _ velocity: Int) { send(0x90, midi, velocity) }
    func stopNote(_ midi: Int) { send(0x80, midi, 0) }
    func playPedal(_ down: Bool) { send(0xB0, 64, down ? 127 : 0) }
    func allOff() { send(0xB0, 64, 0); send(0xB0, 123, 0) }

    private func send(_ status: Int, _ a: Int, _ b: Int) {
        guard !targets.isEmpty else { return }
        var list = MIDIEventList()
        let p = MIDIEventListInit(&list, ._1_0)
        var word = UInt32(0x2) << 28 | UInt32(status) << 16 | UInt32(a) << 8 | UInt32(b)
        _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, p, 0, 1, &word)
        for t in targets { MIDISendEventList(output, t, &list) }
    }

    #if DEBUG || SELFTEST
    /// 自检用：建一台虚拟琴，从系统的 MIDI 通道走一圈回来。
    private var virtual = MIDIEndpointRef()
    func makeVirtualPiano() { MIDISourceCreateWithProtocol(client, loc("虚拟琴") as CFString, ._1_0, &virtual); refresh() }
    func pressVirtual(_ midi: Int, _ velocity: Int) {
        var list = MIDIEventList(), word = UInt32(0x2) << 28 | UInt32(velocity > 0 ? 0x90 : 0x80) << 16 | UInt32(midi) << 8 | UInt32(velocity)
        _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, MIDIEventListInit(&list, ._1_0), 0, 1, &word)
        MIDIReceivedEventList(virtual, &list)
    }
    #endif
}
