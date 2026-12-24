import AppKit
import ScoreKit
import PracticeKit

/// 单个字母、方向键这类快捷键只在没有输入框时生效；网页视图会吃掉按键，所以在窗口这一层截下来。
final class ScoreWindow: NSWindow {
    var onKey: ((NSEvent) -> Bool)?
    /// 输入框打字不进入曲谱的撤销记录，提交后整体算一步（见 ScoreDocument.register）。
    override func fieldEditor(_ create: Bool, for object: Any?) -> NSText? {
        let e = super.fieldEditor(create, for: object)
        (e as? NSTextView)?.allowsUndo = false
        return e
    }
    override func sendEvent(_ e: NSEvent) {
        if e.type == .keyDown, !(firstResponder is NSText), onKey?(e) == true { return }
        super.sendEvent(e)
    }
}

final class ScoreWindowController: NSWindowController, NSToolbarDelegate, NSMenuItemValidation {
    private let doc: ScoreDocument
    private let photo: PhotoPane, pane = ScorePane(frame: .zero), inspector: Inspector
    private let hint = NSStackView()
    private var playItem: NSToolbarItem?

    init(document d: ScoreDocument) {
        doc = d
        photo = PhotoPane(d); inspector = Inspector(d)
        let w = ScoreWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 860), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init(window: w)
        w.minSize = NSSize(width: 960, height: 600)
        w.tabbingMode = .preferred
        w.onKey = { [weak self] in self?.key($0) ?? false }

        let split = NSSplitViewController()
        func item(_ v: NSView, min: CGFloat, max: CGFloat? = nil, hold: Float) -> NSSplitViewItem {
            let c = NSViewController(); c.view = v
            let i = NSSplitViewItem(viewController: c)
            i.minimumThickness = min; if let max { i.maximumThickness = max }
            i.holdingPriority = .init(hold)
            return i
        }
        let middle = NSView()
        middle.fill(pane)
        hint.orientation = .vertical; hint.spacing = 10; hint.alignment = .leading
        for t in [loc("1. 左边放入曲谱照片，框住要识别的这一首"), loc("2. 点“识别这一页”，几秒后这里出现曲谱"), loc("3. 对照着照片核对，按右边的清单修改"), loc("4. 保存的文件可以直接在平板上打开练习")] { hint.addArrangedSubview(label(t, .title3, .secondaryLabelColor)) }
        hint.translatesAutoresizingMaskIntoConstraints = false
        middle.addSubview(hint)
        NSLayoutConstraint.activate([hint.centerXAnchor.constraint(equalTo: middle.centerXAnchor), hint.centerYAnchor.constraint(equalTo: middle.centerYAnchor)])
        let side = NSSplitViewItem(inspectorWithViewController: { let c = NSViewController(); let v = NSView(); v.addSubview(inspector); inspector.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([inspector.leadingAnchor.constraint(equalTo: v.leadingAnchor), inspector.trailingAnchor.constraint(equalTo: v.trailingAnchor), inspector.topAnchor.constraint(equalTo: v.safeAreaLayoutGuide.topAnchor), inspector.bottomAnchor.constraint(equalTo: v.bottomAnchor)])
            c.view = v; return c }())
        side.minimumThickness = 290; side.maximumThickness = 340
        split.splitViewItems = [item(photo, min: 320, hold: 250), item(middle, min: 320, hold: 251), side]
        w.contentViewController = split
        w.setContentSize(NSSize(width: 1400, height: 860))
        split.splitView.setPosition(540, ofDividerAt: 0)
        split.splitView.autosaveName = "ScoreWindowSplit"

        let bar = NSToolbar(identifier: "score"); bar.delegate = self; bar.displayMode = .iconAndLabel
        w.toolbar = bar; w.toolbarStyle = .unified
        w.center(); windowFrameAutosaveName = "ScoreWindow"

        pane.onNote = { [weak d] id in d?.select(id) }
        pane.onMeasure = { [weak d] i in d?.select(measure: i) }
        d.player.onChange = { [weak self] ids in self?.pane.play(ids); self?.photo.refreshSelection(playing: ids) }
        d.player.onStop = { [weak self] in self?.refreshPlay() }
        d.observe { [weak self] c in self?.changed(c) }
        changed(.score); changed(.pages)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func changed(_ c: ScoreDocument.Change) {
        switch c {
        case .pages: photo.refresh(); inspector.refresh()
        case .score:
            hint.isHidden = doc.score != nil; pane.isHidden = doc.score == nil
            if let s = doc.score { pane.load(String(decoding: s.data(), as: UTF8.self)) }
            photo.refresh(); inspector.refresh(); push(reveal: false)
        case .selection: photo.refreshSelection(); inspector.refresh(); push(reveal: true)
        case .issues: inspector.refreshIssues(); photo.refreshSelection()
        case .progress: photo.refreshProgress(); refreshPlay()
        }
    }

    private func push(reveal: Bool) {
        let doubts = doc.issues.filter { $0.kind != .length }.compactMap(\.note)
        pane.state(selected: doc.selection, doubts: doubts, wrong: doc.issues.filter { $0.kind == .length }.compactMap(\.measure), measure: doc.selection == nil ? doc.measure : nil, reveal: reveal)
    }

    private func key(_ e: NSEvent) -> Bool {
        let flags = e.modifierFlags.intersection([.command, .option, .shift, .control])
        guard doc.score != nil, !flags.contains(.command), !flags.contains(.control) else { return false }
        switch e.keyCode {
        case 123: doc.step(-1)
        case 124: doc.step(1)
        case 126, 125:
            let up = e.keyCode == 126
            if flags.contains(.option) { if let p = doc.selection.flatMap({ doc.score?.note($0)?.pitch }) { doc.setAlter(p.alter + (up ? 1 : -1)) } }
            else { doc.move((up ? 1 : -1) * (flags.contains(.shift) ? 7 : 1)) }
        case 51, 117: doc.deleteNote()
        case 49: doc.togglePlay()
        case 48: doc.nextIssue(flags.contains(.shift) ? -1 : 1)
        case 36, 76:
            guard let n = doc.selection.flatMap({ doc.score?.note($0) }) else { return false }
            if n.pitch == nil { doc.change(loc("改成音符")) { s, id in s.fill(id); return id } } else { doc.change(loc("插入音符")) { s, id in s.insertAfter(id) } }
        case 53: doc.select(nil)
        default:
            switch e.charactersIgnoringModifiers {
            case let c? where c.count == 1 && "12345".contains(c): doc.toggleFinger(Int(c)!)
            case "0": doc.toggleFinger(nil)
            case ".": doc.toggleDot()
            case "[": doc.shiftLength(1)
            case "]": doc.shiftLength(-1)
            case "t", "T": doc.change(loc("延音线")) { s, id in s.toggleTie(id); return nil }
            default: return false
            }
        }
        return true
    }

    // MARK: 菜单

    /// 识别这些照片和 PDF：每份 PDF 单独一份曲谱，照片合成一份。
    static func scan(_ urls: [URL]) {
        let books = urls.filter { $0.pathExtension.lowercased() == "pdf" }, photos = urls.filter { !books.contains($0) }
        for group in books.map({ [$0] }) + (photos.isEmpty ? [] : [photos]) {
            guard let doc = try? NSDocumentController.shared.openUntitledDocumentAndDisplay(true) as? ScoreDocument else { NSSound.beep(); return }
            (doc.windowControllers.first as? ScoreWindowController)?.photo.add(group)
        }
    }

    @objc func addPhotos(_ s: Any?) { photo.choose() }
    @objc func paste(_ s: Any?) { if !photo.paste() { NSSound.beep() } }
    @objc func recognizePage(_ s: Any?) { if doc.isFraming { doc.recognize() } else { doc.reframe() } }
    @objc func removePhoto(_ s: Any?) { doc.removePage() }
    @objc func playScore(_ s: Any?) { doc.togglePlay() }
    @objc func zoomScoreIn(_ s: Any?) { pane.setZoom(pane.zoom * 1.15) }
    @objc func zoomScoreOut(_ s: Any?) { pane.setZoom(pane.zoom / 1.15) }
    @objc func nextIssue(_ s: Any?) { doc.nextIssue(1) }
    /// 一页常有几首：用同一张照片另建一份。
    @objc func newFromSamePhoto(_ s: Any?) {
        guard doc.package.pages.indices.contains(doc.page) else { return }
        let p = doc.package.pages[doc.page]
        guard let data = doc.package.files[p.file], let image = doc.images[p.file], let new = try? NSDocumentController.shared.openUntitledDocumentAndDisplay(true) as? ScoreDocument else { return }
        new.add([.init(data: data, image: image, name: doc.package.sourceName)])
    }
    @objc func share(_ s: Any?) {
        guard let url = doc.fileURL else { NSSound.beep(); return }
        let view = (s as? NSToolbarItem)?.view ?? (s as? NSView) ?? window!.contentView!
        NSSharingServicePicker(items: [url]).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    func validateMenuItem(_ m: NSMenuItem) -> Bool {
        switch m.action {
        case #selector(recognizePage), #selector(newFromSamePhoto), #selector(removePhoto): return !doc.package.pages.isEmpty && doc.working == nil
        case #selector(playScore): m.title = doc.player.isPlaying ? loc("停止") : loc("试听"); return doc.score != nil
        case #selector(nextIssue): return !doc.issues.isEmpty
        case #selector(zoomScoreIn), #selector(zoomScoreOut): return doc.score != nil
        default: return true
        }
    }

    private func refreshPlay() {
        let on = doc.player.isPlaying
        playItem?.label = on ? loc("停止") : loc("试听")
        playItem?.image = NSImage(systemSymbolName: on ? "stop.fill" : "play.fill", accessibilityDescription: playItem?.label)
    }

    static let items: [(id: String, name: String, symbol: String, action: Selector)] = [
        ("add", loc("添加照片"), "photo.badge.plus", #selector(addPhotos)), ("play", loc("试听"), "play.fill", #selector(playScore)),
        ("out", loc("缩小"), "minus.magnifyingglass", #selector(zoomScoreOut)), ("in", loc("放大"), "plus.magnifyingglass", #selector(zoomScoreIn)),
    ]
    func toolbarDefaultItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { [.init("add"), .flexibleSpace, .init("play"), .init("out"), .init("in"), .inspectorTrackingSeparator, .flexibleSpace, .toggleInspector] }
    func toolbarAllowedItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(t) }
    func toolbar(_ t: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar f: Bool) -> NSToolbarItem? {
        guard let d = Self.items.first(where: { $0.id == id.rawValue }) else { return nil }
        let i = NSToolbarItem(itemIdentifier: id)
        i.label = d.name; i.toolTip = d.name; i.image = NSImage(systemSymbolName: d.symbol, accessibilityDescription: d.name); i.target = self; i.action = d.action; i.isBordered = true
        if d.id == "play" { playItem = i }
        return i
    }
}
