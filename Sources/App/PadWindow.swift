import AppKit
import SyncKit
import PracticeKit

/// 平板窗口：配对、已配对的设备、开关。
@MainActor
final class PadWindowController: NSWindowController, NSWindowDelegate {
    static let shared = PadWindowController()
    private let store = Store.shared
    private let body = NSStackView()
    private var shown = ""

    private init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 420), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init(window: w)
        w.title = loc("平板"); w.center(); w.isReleasedWhenClosed = false; w.delegate = self
        body.orientation = .vertical; body.alignment = .leading; body.spacing = 14
        w.contentView!.fill(body, NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24))
        store.observe { [weak self] in self?.rebuild() }
        rebuild()
        // 打开窗口时不要自动选中名称输入框
        w.autorecalculatesKeyViewLoop = false
        w.initialFirstResponder = w.contentView
    }
    required init?(coder: NSCoder) { fatalError() }
    /// 有配对请求时把窗口带到前面。
    override func showWindow(_ s: Any?) { super.showWindow(s); window?.makeFirstResponder(nil) }
    /// 关掉窗口就不再接受新设备。
    func windowWillClose(_ n: Notification) { store.setPairing(false) }

    private func rebuild() {
        // 正在改名称时不重建，免得打断输入；但配对状态一变必须马上显示，尤其是核对码
        let mode = store.pairRequest?.code ?? (store.server.acceptsPairing ? "等待" : "平时")
        if mode == shown, window?.firstResponder is NSText { return }
        if mode != shown, mode != "平时" { window?.makeFirstResponder(nil) }
        shown = mode
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }
        func add(_ v: NSView) { body.addArrangedSubview(v) }
        func rule() { let b = NSBox(); b.boxType = .separator; add(b); b.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true }
        if let r = store.pairRequest {
            add(label(loc("“\(r.name)”想和这台 Mac 配对"), .title3, bold: true))
            let code = NSTextField(labelWithString: String(r.code.prefix(3)) + " " + String(r.code.suffix(3)))
            code.font = .monospacedDigitSystemFont(ofSize: 46, weight: .semibold); add(code)
            code.setAccessibilityLabel(loc("核对码 \(r.code.map(String.init).joined(separator: " "))"))
            add(label(loc("平板上显示的数字和这里一样吗？两边都确认后才会配对。"), .body, .secondaryLabelColor))
            let yes = ActionButton(loc("一致，配对")) { r.answer(true) }; yes.keyEquivalent = "\r"
            add(row([yes, ActionButton(loc("不一致")) { r.answer(false) }]))
            return
        }
        if store.server.acceptsPairing {
            add(label(loc("等待平板连接…"), .title3, bold: true))
            add(label(loc("1. 平板和这台 Mac 连同一个无线网\n2. 在平板的 Piano Master 里打开 设置 › 连接 Mac\n3. 选择“\(store.macName)”"), .body, .secondaryLabelColor))
            let p = NSProgressIndicator(); p.style = .spinning; p.controlSize = .small; p.startAnimation(nil)
            add(row([p, ActionButton(loc("取消")) { [store] in store.setPairing(false) }]))
        } else {
            add(label(loc("和平板互通"), .title3, bold: true))
            add(label(loc("配对后，曲谱、练习记录和课程进度自动同步，平板拍的谱子由这台 Mac 识别。可以配对多台平板，进度和曲谱会合在一起。只在同一个无线网内直接传输，全程加密，不经过服务器。"), .body, .secondaryLabelColor))
            add(ActionButton(loc("配对新平板")) { [store] in store.setPairing(true) })
        }
        if let e = store.server.problem { let l = label(e, .callout, .systemRed); add(l) }
        rule()
        if store.pads.isEmpty { add(label(loc("还没有配对的平板"), .body, .secondaryLabelColor)) }
        for d in store.pads {
            let on = store.server.online.contains(d.id), dot = NSImageView(image: NSImage(systemSymbolName: "circle.fill", accessibilityDescription: on ? loc("在线") : loc("不在线"))!)
            dot.contentTintColor = on ? .systemGreen : .tertiaryLabelColor; dot.symbolConfiguration = .init(pointSize: 8, weight: .regular)
            let seen = on ? loc("在线") : d.lastSeen.map { loc("上次连接 \($0.formatted(.relative(presentation: .named).locale(Locale(identifier: Lang.code))))") } ?? loc("还没有连接过")
            let gap = NSView(); gap.setContentHuggingPriority(.init(1), for: .horizontal)
            let line = row([dot, label(d.name), label(seen, .callout, .secondaryLabelColor), gap, ActionButton(loc("取消配对")) { [weak self] in self?.forget(d) }])
            add(line); line.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
        }
        rule()
        let on = NSButton(checkboxWithTitle: loc("允许平板连接"), target: self, action: #selector(toggle)); on.state = store.isEnabled ? .on : .off; add(on)
        let name = ActionField(placeholder: loc("名称")) { [store] in store.setMacName($0) }; name.show(store.macName); name.widthAnchor.constraint(equalToConstant: 220).isActive = true
        add(row([label(loc("在平板上显示为"), .body, .secondaryLabelColor), name]))
    }

    @objc private func toggle(_ b: NSButton) { store.setEnabled(b.state == .on) }
    private func forget(_ d: PairedDevice) {
        let a = NSAlert(); a.messageText = loc("取消和“\(d.name)”的配对？"); a.informativeText = loc("两边已有的曲谱和记录都会保留，只是不再同步。")
        a.addButton(withTitle: loc("取消配对")); a.addButton(withTitle: loc("保留"))
        a.beginSheetModal(for: window!) { [store] r in if r == .alertFirstButtonReturn { store.server.forget(d.id) } }
    }
}
