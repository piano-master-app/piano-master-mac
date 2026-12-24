import AppKit
import PracticeKit

/// 练习窗口里的一页。
@MainActor
protocol PlayerPage: NSView {
    var pageTitle: String { get }
    /// 电脑键盘弹下、松开。
    func touchDown(_ midi: Int)
    func touchUp(_ midi: Int)
    /// 空格：播放或暂停。
    func space()
    func teardown()
}
extension PlayerPage { func space() {} }

/// 弹奏用的窗口，全程序只有一个：同一时间只练一样东西。可以全屏。
@MainActor
final class PlayerWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    static let shared = PlayerWindowController()
    /// 曲谱页面载入较慢，换内容时重复使用。
    let scoreView = PracticeScoreView()
    private(set) var page: (any PlayerPage)?
    private let computer = ComputerKeys()
    private var status: NSToolbarItem?

    private final class PlayerWindow: NSWindow {
        var onKey: ((NSEvent) -> Bool)?
        override func sendEvent(_ e: NSEvent) {
            if e.type == .keyDown || e.type == .keyUp, !(firstResponder is NSText), onKey?(e) == true { return }
            super.sendEvent(e)
        }
    }

    private init() {
        let w = PlayerWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: w)
        w.minSize = NSSize(width: 860, height: 560); w.isReleasedWhenClosed = false; w.delegate = self; w.collectionBehavior = [.fullScreenPrimary]; w.tabbingMode = .disallowed
        w.center(); windowFrameAutosaveName = "Player"
        let bar = NSToolbar(identifier: "player"); bar.delegate = self; bar.displayMode = .iconOnly; w.toolbar = bar; w.toolbarStyle = .unifiedCompact
        w.onKey = { [weak self] e in self?.key(e) ?? false }
        computer.onDown = { [weak self] in self?.page?.touchDown($0) }
        computer.onUp = { [weak self] in self?.page?.touchUp($0) }
        MidiHub.shared.onChange.append { [weak self] in self?.refreshStatus() }
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ p: any PlayerPage) {
        computer.releaseAll()
        page?.teardown()
        page = p
        let c = NSView()
        window!.contentView = c
        c.fill(p)
        window!.title = p.pageTitle
        PianoSynth.shared.start(); MidiHub.shared.start()
        if !window!.isVisible { SelfTestHook.present(window!) }
    }

    /// 关掉窗口就停止练习并存下时间。
    func windowWillClose(_ n: Notification) { computer.releaseAll(); page?.teardown(); page = nil; window?.contentView = NSView() }
    func windowDidResignKey(_ n: Notification) { computer.releaseAll() }

    private func key(_ e: NSEvent) -> Bool {
        guard page != nil else { return false }
        if e.keyCode == 49, e.modifierFlags.intersection([.command, .control, .option]).isEmpty { if e.type == .keyDown, !e.isARepeat { page?.space() }; return true }
        return computer.handle(e)
    }

    private func refreshStatus() {
        let d = MidiHub.shared.devices
        status?.image = NSImage(systemSymbolName: d.isEmpty ? "pianokeys" : "pianokeys.inverse", accessibilityDescription: loc("琴的连接"))
        status?.title = d.isEmpty ? loc("连接钢琴") : d.map(\.name).joined(separator: loc("、"))
        status?.toolTip = d.isEmpty ? loc("还没有连接琴。\(ComputerKeys.help)") : loc("已连接：\(status!.title)")
    }
    @objc private func connect(_ s: Any?) { ConnectWindowController.shared.showWindow(s) }
    func toolbarDefaultItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, .init("piano")] }
    func toolbarAllowedItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(t) }
    func toolbar(_ t: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar f: Bool) -> NSToolbarItem? {
        let i = NSToolbarItem(itemIdentifier: id); i.label = loc("琴"); i.isBordered = true; i.target = self; i.action = #selector(connect)
        status = i; refreshStatus()
        return i
    }
}

/// 统计练习时长：程序在前台、或最近半分钟按过键就算；放着不动最多算二十分钟。
@MainActor
final class PracticeClock {
    private var timer: Timer?, last = Date(), touched = Date(), idle = 0.0, total = 0.0
    func start() {
        last = Date(); touched = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
    }
    func touch() { touched = Date(); idle = 0 }
    private func tick() {
        let now = Date(), dt = min(now.timeIntervalSince(last), 10); last = now
        guard NSApp.isActive || now.timeIntervalSince(touched) < 30 else { return }
        idle += dt
        if idle < 20 * 60 { total += dt }
        if total >= 60 { save() }
    }
    private func save() { Store.shared.addPractice(nil, Int64(total * 1000)); total = 0 }
    func stop() { if timer != nil { tick() }; timer?.invalidate(); timer = nil; save() }
}

/// 讲解、答题类页面的按键处理：发声、显示按下状态，并把按键交给 onKey 判断对错。
final class KeyInput: KeyListener {
    let keys = KeyboardState()
    /// 在主线程调用；返回对错，nil 表示不判断。
    var onKey: (Int) -> Bool? = { _ in nil }
    private var monitor = false
    @MainActor init() { monitor = Store.shared.prefs.monitorMidi; MidiHub.shared.add(self); PianoSynth.shared.start() }
    func close() { MidiHub.shared.remove(self); PianoSynth.shared.allOff(); keys.onChange = {}; onKey = { _ in nil } }

    private func press(_ m: Int) {
        keys.set(m, .user)
        DispatchQueue.main.async { if let ok = self.onKey(m), self.keys[m] != .none { self.keys.set(m, ok ? .ok : .bad) } }
    }
    func keyDown(_ m: Int, velocity: Int) { if monitor { PianoSynth.shared.noteOn(m, velocity) }; press(m) }
    func keyUp(_ m: Int) { if monitor { PianoSynth.shared.noteOff(m) }; keys.set(m, .none) }
    func pedal(_ down: Bool) { if monitor { PianoSynth.shared.pedal(down) } }
    func touchDown(_ m: Int) { PianoSynth.shared.noteOn(m, 88); press(m) }
    func touchUp(_ m: Int) { PianoSynth.shared.noteOff(m); keys.set(m, .none) }
}

/// 屏幕键盘，按当前设置显示音名。
@MainActor
func keyboard(_ layout: KeyLayout, _ state: KeyboardState, height: CGFloat = 150, names: Bool? = nil, down: @escaping (Int) -> Void, up: @escaping (Int) -> Void) -> KeyboardView {
    let k = KeyboardView(layout, state), s = Store.shared
    k.naming = s.naming; k.showsNames = names ?? s.showNoteNames; k.showsFingers = s.fingerMode != .off
    k.onDown = down; k.onUp = up
    k.heightAnchor.constraint(equalToConstant: height).isActive = true
    return k
}

/// 占满宽度的竖排。
func stack(_ views: [NSView], spacing: CGFloat = 0) -> NSStackView {
    let s = column(views, spacing: spacing)
    for v in views { v.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true; v.setContentHuggingPriority(.init(1), for: .horizontal) }
    return s
}
