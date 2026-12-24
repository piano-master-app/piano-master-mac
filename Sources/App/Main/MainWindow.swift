import AppKit
import MetalKit
import PracticeKit
import SyncKit

/// 主窗口里的一页。数据变化时调用 reload。
@MainActor
protocol MainPage: NSView { func reload() }

/// 主窗口：左边栏选页面，右边内容。弹奏在单独的练习窗口里。
@MainActor
final class MainWindowController: NSWindowController, NSToolbarDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = MainWindowController()
    enum Section: String, CaseIterable {
        case today = "今天", lessons = "课程", library = "曲库", reading = "识谱练习", free = "自由弹奏", records = "练习记录"
        var symbol: String { switch self { case .today: "sun.max"; case .lessons: "graduationcap"; case .library: "music.note.list"; case .reading: "eye"; case .free: "pianokeys"; case .records: "chart.bar" } }
    }

    private let list = NSTableView(), content = NSView()
    private var pages: [Section: any MainPage] = [:]
    private(set) var section = Section.today
    private var piece: PiecePage?
    private var pianoItem: NSToolbarItem?, day = ""

    private init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 740), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init(window: w)
        w.minSize = NSSize(width: 820, height: 520); w.isReleasedWhenClosed = false; w.collectionBehavior = [.fullScreenPrimary]; w.tabbingMode = .disallowed
        list.addTableColumn(NSTableColumn(identifier: .init("name"))); list.headerView = nil; list.style = .sourceList; list.rowHeight = 30; list.dataSource = self; list.delegate = self; list.backgroundColor = .clear
        let scroll = NSScrollView(); scroll.documentView = list; scroll.drawsBackground = false
        func controller(_ v: NSView) -> NSViewController { let c = NSViewController(); c.view = v; return c }
        let split = NSSplitViewController(), side = NSSplitViewItem(sidebarWithViewController: controller(scroll))
        side.minimumThickness = 160; side.maximumThickness = 240
        let main = NSSplitViewItem(viewController: controller(content)); main.minimumThickness = 600
        split.splitViewItems = [side, main]
        w.contentViewController = split
        w.setContentSize(NSSize(width: 1120, height: 740)); w.center(); windowFrameAutosaveName = "Main"
        let bar = NSToolbar(identifier: "main"); bar.delegate = self; bar.displayMode = .iconOnly; w.toolbar = bar; w.toolbarStyle = .unified
        Store.shared.observe { [weak self] in self?.reload() }
        MidiHub.shared.onChange.append { [weak self] in self?.refreshPiano() }
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.reload() } }
        list.reloadData()
        show(.today)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ s: Section) {
        section = s; piece = nil
        if list.selectedRow != Section.allCases.firstIndex(of: s) { list.selectRowIndexes([Section.allCases.firstIndex(of: s)!], byExtendingSelection: false) }
        if pages[s] == nil {
            pages[s] = switch s { case .today: TodayPage(); case .lessons: LessonsPage(); case .library: LibraryPage(); case .reading: ReadingPage(); case .free: FreePlayPage(); case .records: RecordsPage() }
        }
        put(pages[s]!); window?.title = tr(s.rawValue); window?.subtitle = ""
        pages[s]!.reload()
        window?.toolbar?.validateVisibleItems()
    }

    func page(_ s: Section) -> NSView? { pages[s] }

    /// 打开一首曲子的主页。
    func open(piece id: String) {
        showWindow(nil)
        if section == .free { show(.library) }
        let p = PiecePage(id); piece = p
        put(p); window?.title = Library.shown(id) ?? loc("曲目")
        window?.toolbar?.validateVisibleItems()
    }

    /// 导入曲谱或课包，导入后打开它。照片和 PDF 交给识谱窗口。
    func importFiles(_ files: [URL]) {
        let photos = files.filter(PhotoTools.accepts), urls = files.filter { !photos.contains($0) }
        if !photos.isEmpty { ScoreWindowController.scan(photos) }
        guard !urls.isEmpty else { return }
        var failed: [String] = [], last: String?, course: String?
        for u in urls {
            do { let id = try Store.shared.importFile(u); if Store.shared.state.items[id]?.ext == CoursePack.fileExtension { course = id } else { last = id } } catch { failed.append(loc("\(u.lastPathComponent)：\(tr(error.localizedDescription))")) }
        }
        if let course { Library.selectedCourse = course; showWindow(nil); show(.lessons) } else if urls.count == 1, let last { open(piece: last) }
        if !failed.isEmpty, let window { showWindow(nil); let a = NSAlert(); a.messageText = loc("有 \(failed.count) 个文件没能导入"); a.informativeText = failed.prefix(12).joined(separator: "\n"); a.beginSheetModal(for: window) }
    }

    private func put(_ v: NSView) {
        guard v.superview !== content else { return }
        content.subviews.forEach { $0.removeFromSuperview() }
        v.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(v)
        NSLayoutConstraint.activate([v.leadingAnchor.constraint(equalTo: content.leadingAnchor), v.trailingAnchor.constraint(equalTo: content.trailingAnchor), v.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor), v.bottomAnchor.constraint(equalTo: content.bottomAnchor)])
    }

    private var pending = false
    /// 数据变化很频繁（边练边记时间），合并到下一轮再刷新看得见的那一页。
    private func reload() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [self] in pending = false; guard window?.isVisible == true else { return }; if let piece { piece.reload() } else { pages[section]?.reload() } }
    }
    override func showWindow(_ s: Any?) { SelfTestHook.present(window!); reload() }

    @objc private func back(_ s: Any?) { show(section) }
    @objc private func connect(_ s: Any?) { ConnectWindowController.shared.showWindow(s) }
    @objc private func scan(_ s: Any?) { NSDocumentController.shared.newDocument(s) }
    @objc private func pads(_ s: Any?) { PadWindowController.shared.showWindow(s) }

    private func refreshPiano() {
        let d = MidiHub.shared.devices
        pianoItem?.image = NSImage(systemSymbolName: d.isEmpty ? "pianokeys" : "pianokeys.inverse", accessibilityDescription: loc("琴的连接"))
        pianoItem?.title = d.isEmpty ? loc("连接钢琴") : d.map(\.name).joined(separator: loc("、")); pianoItem?.toolTip = d.isEmpty ? loc("还没有连接琴") : loc("已连接：\(pianoItem!.title)")
    }

    func numberOfRows(in t: NSTableView) -> Int { Section.allCases.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row r: Int) -> NSView? {
        let s = Section.allCases[r], cell = NSTableCellView(), i = NSImageView(image: NSImage(systemSymbolName: s.symbol, accessibilityDescription: nil)!), l = NSTextField(labelWithString: tr(s.rawValue))
        cell.imageView = i; cell.textField = l
        let line = row([i, l], spacing: 8); i.widthAnchor.constraint(equalToConstant: 20).isActive = true
        cell.fill(line, NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 4))
        return cell
    }
    func tableViewSelectionDidChange(_ n: Notification) { if Section.allCases.indices.contains(list.selectedRow) { let s = Section.allCases[list.selectedRow]; if s != section || piece != nil { show(s) } } }

    func toolbarDefaultItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { [.toggleSidebar, .sidebarTrackingSeparator, .init("back"), .flexibleSpace, .init("scan"), .init("pad"), .init("piano")] }
    func toolbarAllowedItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(t) }
    func toolbar(_ t: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar f: Bool) -> NSToolbarItem? {
        guard let d: (String, String, Selector) = ["back": (loc("返回"), "chevron.left", #selector(back)), "scan": (loc("照片识谱"), "camera.viewfinder", #selector(scan)), "pad": (loc("平板"), "ipad.landscape", #selector(pads)), "piano": (loc("琴"), "pianokeys", #selector(connect))][id.rawValue] else { return nil }
        let i = BackItem(itemIdentifier: id); i.label = d.0; i.toolTip = d.0; i.image = NSImage(systemSymbolName: d.1, accessibilityDescription: d.0); i.target = self; i.action = d.2; i.isBordered = true
        if id.rawValue == "back" { i.isNavigational = true; i.shown = { [weak self] in self?.piece != nil } }
        if id.rawValue == "piano" { pianoItem = i; refreshPiano() }
        return i
    }
    private final class BackItem: NSToolbarItem {
        var shown: (() -> Bool)?
        override func validate() { if let shown { isEnabled = shown() } else { isEnabled = true } }
    }
}

/// 自检时窗口放在最底层，不抢焦点；平时正常显示。
@MainActor
enum SelfTestHook {
    /// 自检的窗口在最底层，常被完全挡住，系统会暂停其中的网页；自检时关掉这种检测，截图才有内容。
    static func keepRendering(_ web: NSView) {
        #if DEBUG || SELFTEST
        if SelfTest.isOn, web.responds(to: Selector(("_setWindowOcclusionDetectionEnabled:"))) { web.setValue(false, forKey: "windowOcclusionDetectionEnabled") }
        #endif
    }

    /// 同样的原因，3D 画面也会停；自检时改由定时器来画。
    static func keepDrawing(_ v: MTKView) {
        #if DEBUG || SELFTEST
        guard SelfTest.isOn else { return }
        v.isPaused = true; v.enableSetNeedsDisplay = false
        Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak v] t in MainActor.assumeIsolated { if let v { if v.window != nil { v.draw() } } else { t.invalidate() } } }
        #endif
    }

    static func present(_ w: NSWindow) {
        #if DEBUG || SELFTEST
        if SelfTest.isOn { w.orderBack(nil); return }
        #endif
        w.makeKeyAndOrderFront(nil)
    }
}

/// 从哪里点进来都走这里，打开对应的练习。
@MainActor
enum Practice {
    static func start(_ i: PlanItem) {
        switch i.kind {
        case .warmup: free(i.target)
        case .review: lesson(i.target, review: true)
        case .lesson: lesson(i.target)
        case .piece: next(i.target)
        case .reading: PlayerWindowController.shared.show(ReadingView(ReadingView.daily))
        }
    }
    static func lesson(_ id: String, review: Bool = false) { if let v = LessonView(id, review: review) { PlayerWindowController.shared.show(v) } }

    private static func load(_ id: String, _ then: @escaping (Piece) -> Void) {
        Task { do { then(try await Library.load(id)) } catch { NSApp.presentError(error) } }
    }
    static func free(_ id: String) { load(id) { PlayerWindowController.shared.show(FreePracticeView($0)) } }
    static func stage(_ id: String, _ stage: String) { load(id) { if let v = StageView($0, stage) { PlayerWindowController.shared.show(v) } } }
    /// 接着学下一步；全部学完就自由弹。
    static func next(_ id: String) {
        load(id) { p in
            let done = Set((Store.shared.progress.pieces[id]?.stages ?? [:]).keys)
            if let s = p.path.next(done), let v = StageView(p, s.id) { PlayerWindowController.shared.show(v) } else { PlayerWindowController.shared.show(FreePracticeView(p)) }
        }
    }
}
