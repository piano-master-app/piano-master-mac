import AppKit
import PracticeKit

/// 开源许可：声明和各许可证全文，内容来自 Resources/licenses。
@MainActor
final class LicensesWindowController: NSWindowController {
    static let shared = LicensesWindowController()
    private let pick = NSPopUpButton(), text = NSTextView(), scroll = NSScrollView()
    private let files: [URL]

    private init() {
        let all = (Bundle.main.resourceURL?.appendingPathComponent("licenses")).flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
        let names = all.filter { $0.pathExtension == "txt" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        files = names.filter { $0.lastPathComponent == "NOTICE.txt" } + names.filter { !$0.lastPathComponent.hasPrefix("NOTICE") }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 620), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init(window: w)
        w.title = loc("开源许可"); w.isReleasedWhenClosed = false; w.minSize = NSSize(width: 480, height: 320)
        pick.addItems(withTitles: files.map { $0.lastPathComponent == "NOTICE.txt" ? loc("声明") : $0.deletingPathExtension().lastPathComponent })
        pick.target = self; pick.action = #selector(show)
        text.isEditable = false; text.textContainerInset = NSSize(width: 12, height: 12); text.autoresizingMask = .width; text.isVerticallyResizable = true
        text.font = .systemFont(ofSize: 12); text.textColor = .labelColor; text.isAutomaticLinkDetectionEnabled = true
        scroll.documentView = text; scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder
        let box = NSStackView(views: [pick, scroll]); box.orientation = .vertical; box.alignment = .leading; box.spacing = 10
        w.contentView!.fill(box, NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16))
        scroll.widthAnchor.constraint(equalTo: box.widthAnchor).isActive = true
        show()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func showWindow(_ s: Any?) { if window?.isVisible == false { window?.center() }; SelfTestHook.present(window!) }

    @objc private func show() {
        guard files.indices.contains(pick.indexOfSelectedItem) else { return }
        var f = files[pick.indexOfSelectedItem]
        if Lang.code != Lang.source, f.lastPathComponent == "NOTICE.txt" { f = f.deletingLastPathComponent().appendingPathComponent("NOTICE.en.txt") }
        text.string = (try? String(contentsOf: f, encoding: .utf8)) ?? loc("读不出来")
        text.scroll(.zero)
    }
}
