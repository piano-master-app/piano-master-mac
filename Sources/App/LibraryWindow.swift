import AppKit
import ScoreKit
import SyncKit
import UniformTypeIdentifiers

/// 曲库窗口：和平板共用的曲谱。
@MainActor
final class LibraryWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSToolbarDelegate, NSSearchFieldDelegate, NSMenuItemValidation {
    static let shared = LibraryWindowController()
    private let table = NSTableView(), empty = NSStackView(), status = label("", .callout, .secondaryLabelColor)
    private var rows: [Store.Entry] = []
    private var query = ""
    private let store = Store.shared
    static let playable: Set<String> = ["mxl", "musicxml", "xml"]

    private init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 560), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: w)
        w.title = "曲库"; w.minSize = NSSize(width: 560, height: 360); w.center(); windowFrameAutosaveName = "Library"; w.isReleasedWhenClosed = false
        for (id, name, width) in [("title", "曲名", 300.0), ("composer", "作者", 150), ("measures", "小节", 60), ("ext", "格式", 80), ("updated", "修改时间", 150)] {
            let c = NSTableColumn(identifier: .init(id)); c.title = name; c.width = width
            table.addTableColumn(c)
        }
        table.dataSource = self; table.delegate = self; table.style = .inset; table.rowHeight = 28; table.usesAlternatingRowBackgroundColors = true; table.allowsMultipleSelection = true
        table.target = self; table.doubleAction = #selector(openSelected)
        table.registerForDraggedTypes([.fileURL])
        let menu = NSMenu()
        for (t, a) in [("打开", #selector(openSelected)), ("重新命名…", #selector(renameSelected)), ("导出…", #selector(exportSelected)), ("删除", #selector(delete(_:)))] { menu.addItem(withTitle: t, action: a, keyEquivalent: "").target = self }
        table.menu = menu
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true
        let foot = NSView(); foot.fill(status, NSEdgeInsets(top: 6, left: 14, bottom: 8, right: 14))
        let all = column([scroll, foot], spacing: 0)
        w.contentView!.fill(all)
        for v in all.arrangedSubviews { v.widthAnchor.constraint(equalTo: all.widthAnchor).isActive = true }
        empty.orientation = .vertical; empty.spacing = 12
        for v in [label("曲库还是空的", .title2, bold: true), label("用照片识谱，或把平板连上来，曲谱会自动同步到这里", .callout, .secondaryLabelColor),
                  row([ActionButton("照片识谱") { NSDocumentController.shared.newDocument(nil) }, ActionButton("连接平板") { PadWindowController.shared.showWindow(nil) }])] as [NSView] { empty.addArrangedSubview(v) }
        empty.translatesAutoresizingMaskIntoConstraints = false
        w.contentView!.addSubview(empty)
        NSLayoutConstraint.activate([empty.centerXAnchor.constraint(equalTo: w.contentView!.centerXAnchor), empty.centerYAnchor.constraint(equalTo: w.contentView!.centerYAnchor)])
        let bar = NSToolbar(identifier: "library"); bar.delegate = self; bar.displayMode = .iconAndLabel; w.toolbar = bar
        store.observe { [weak self] in self?.reload() }
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func reload() {
        let keep = Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil })
        let q = query.trimmingCharacters(in: .whitespaces)
        rows = store.entries.filter { q.isEmpty || ($0.record.title + " " + $0.record.composer).localizedStandardContains(q) }
        table.reloadData()
        table.selectRowIndexes(IndexSet(rows.enumerated().filter { keep.contains($0.element.id) }.map(\.offset)), byExtendingSelection: false)
        empty.isHidden = !store.entries.isEmpty
        let busy = store.jobs.values.first { $0.state == "working" }
        let pads = store.pads.filter { store.server.online.contains($0.id) }.map(\.name)
        status.stringValue = [
            "\(store.entries.count) 份曲谱",
            busy.map { "正在替平板识别“\($0.name)”" + ($0.pages > 1 ? "（第 \($0.page + 1) / \($0.pages) 页）" : "") } ?? "",
            pads.isEmpty ? (store.pads.isEmpty ? "" : "平板不在线") : "已连接：\(pads.joined(separator: "、"))",
        ].filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }

    func numberOfRows(in t: NSTableView) -> Int { rows.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row r: Int) -> NSView? {
        guard let c else { return nil }
        let e = rows[r].record, dim = !rows[r].ready || !Self.playable.contains(e.ext)
        let text: String
        switch c.identifier.rawValue {
        case "title": text = e.title
        case "composer": text = e.composer
        case "measures": text = e.measures > 0 ? "\(e.measures)" : ""
        case "ext": text = !rows[r].ready ? "等待传来" : e.ext == "mscz" || e.ext == "mscx" ? "MuseScore" : e.ext.uppercased()
        default: text = e.updatedAt > 0 ? Date(timeIntervalSince1970: Double(e.updatedAt) / 1000).formatted(date: .abbreviated, time: .shortened) : ""
        }
        let cell = NSTableCellView(), l = NSTextField(labelWithString: text)
        l.lineBreakMode = .byTruncatingTail; l.textColor = dim ? .secondaryLabelColor : .labelColor
        l.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(l); cell.textField = l
        NSLayoutConstraint.activate([l.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), l.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2), l.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        cell.toolTip = dim && rows[r].ready ? "这种格式目前在平板上打开练习" : nil
        return cell
    }

    private var chosen: [Store.Entry] {
        let i = table.clickedRow
        let set = i >= 0 && !table.selectedRowIndexes.contains(i) ? IndexSet(integer: i) : table.selectedRowIndexes
        return set.compactMap { rows.indices.contains($0) ? rows[$0] : nil }
    }

    static func open(_ id: String) {
        guard let url = Store.shared.url(id), FileManager.default.fileExists(atPath: url.path) else { NSSound.beep(); return }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, e in if let e { NSApp.presentError(e) } }
    }
    @objc private func openSelected() {
        for e in chosen {
            if Self.playable.contains(e.record.ext) { Self.open(e.id) } else {
                let a = NSAlert(); a.messageText = "“\(e.record.title)”目前只能在平板上打开"
                a.informativeText = "Mac 端还不能直接读 MuseScore 和 MIDI 文件。可以在平板上导出成 mxl，或等后续版本。"
                a.beginSheetModal(for: window!)
            }
        }
    }
    @objc private func renameSelected() {
        guard let e = chosen.first, let window else { return }
        let a = NSAlert(), f = NSTextField(string: e.record.title); f.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        a.messageText = "重新命名"; a.accessoryView = f; a.addButton(withTitle: "保存"); a.addButton(withTitle: "取消"); a.window.initialFirstResponder = f
        a.beginSheetModal(for: window) { [store] r in if r == .alertFirstButtonReturn { store.rename(e.id, f.stringValue.trimmingCharacters(in: .whitespaces)) } }
    }
    @objc private func exportSelected() {
        guard let e = chosen.first, let from = store.url(e.id), let window else { return }
        let p = NSSavePanel(); p.nameFieldStringValue = e.record.title.replacingOccurrences(of: "/", with: "-") + "." + e.record.ext
        p.beginSheetModal(for: window) { r in
            guard r == .OK, let to = p.url else { return }
            do { try Data(contentsOf: from).write(to: to, options: .atomic) } catch { NSApp.presentError(error) }
        }
    }
    @objc func delete(_ s: Any?) {
        let list = chosen
        guard !list.isEmpty, let window else { return }
        let a = NSAlert(); a.messageText = list.count == 1 ? "删除“\(list[0].record.title)”？" : "删除选中的 \(list.count) 份曲谱？"
        a.informativeText = store.pads.isEmpty ? "文件会移到废纸篓。" : "平板上的也会一起删除；这台 Mac 上的文件会移到废纸篓。练习记录保留。"
        a.addButton(withTitle: "删除").hasDestructiveAction = true; a.addButton(withTitle: "取消")
        a.beginSheetModal(for: window) { [store] r in if r == .alertFirstButtonReturn { list.forEach { store.remove($0.id) } } }
    }
    @objc func importFiles(_ s: Any?) {
        let p = NSOpenPanel(); p.allowsMultipleSelection = true; p.prompt = "导入"
        p.allowedContentTypes = ["mxl", "musicxml", "xml", "mscz", "mscx", "mid", "midi"].compactMap { UTType(filenameExtension: $0) }
        p.beginSheetModal(for: window!) { [weak self] r in if r == .OK { self?.add(p.urls) } }
    }
    private func add(_ urls: [URL]) { for u in urls { do { try store.importFile(u) } catch { NSApp.presentError(error) } } }
    @objc private func newScore(_ s: Any?) { NSDocumentController.shared.newDocument(s) }
    @objc private func pads(_ s: Any?) { PadWindowController.shared.showWindow(s) }
    func validateMenuItem(_ m: NSMenuItem) -> Bool { m.action == #selector(importFiles) || !chosen.isEmpty }

    func tableView(_ t: NSTableView, validateDrop i: NSDraggingInfo, proposedRow: Int, proposedDropOperation: NSTableView.DropOperation) -> NSDragOperation { t.setDropRow(-1, dropOperation: .on); return .copy }
    func tableView(_ t: NSTableView, acceptDrop i: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        let urls = i.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let ok = urls.filter { ["mxl", "musicxml", "xml", "mscz", "mscx", "mid", "midi"].contains($0.pathExtension.lowercased()) }
        add(ok); return !ok.isEmpty
    }

    func toolbarDefaultItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { [.init("new"), .init("import"), .flexibleSpace, .init("pad"), .init("search")] }
    func toolbarAllowedItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(t) }
    func toolbar(_ t: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar f: Bool) -> NSToolbarItem? {
        if id.rawValue == "search" { let s = NSSearchToolbarItem(itemIdentifier: id); s.searchField.delegate = self; s.searchField.placeholderString = "曲名或作者"; return s }
        guard let d = [("new", "照片识谱", "camera.viewfinder", #selector(newScore)), ("import", "导入", "square.and.arrow.down", #selector(importFiles)), ("pad", "平板", "ipad.landscape", #selector(pads))].first(where: { $0.0 == id.rawValue }) else { return nil }
        let i = NSToolbarItem(itemIdentifier: id); i.label = d.1; i.toolTip = d.1; i.image = NSImage(systemSymbolName: d.2, accessibilityDescription: d.1); i.target = self; i.action = d.3; i.isBordered = true
        return i
    }
    func controlTextDidChange(_ n: Notification) { query = (n.object as? NSSearchField)?.stringValue ?? ""; reload() }
}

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
        w.title = "平板"; w.center(); w.isReleasedWhenClosed = false; w.delegate = self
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
            add(label("“\(r.name)”想和这台 Mac 配对", .title3, bold: true))
            let code = NSTextField(labelWithString: String(r.code.prefix(3)) + " " + String(r.code.suffix(3)))
            code.font = .monospacedDigitSystemFont(ofSize: 46, weight: .semibold); add(code)
            code.setAccessibilityLabel("核对码 " + r.code.map(String.init).joined(separator: " "))
            add(label("平板上显示的数字和这里一样吗？两边都确认后才会配对。", .body, .secondaryLabelColor))
            let yes = ActionButton("一致，配对") { r.answer(true) }; yes.keyEquivalent = "\r"
            add(row([yes, ActionButton("不一致") { r.answer(false) }]))
            return
        }
        if store.server.acceptsPairing {
            add(label("等待平板连接…", .title3, bold: true))
            add(label("1. 平板和这台 Mac 连同一个无线网\n2. 在平板的 Piano Master 里打开 设置 › 连接 Mac\n3. 选择“\(store.macName)”", .body, .secondaryLabelColor))
            let p = NSProgressIndicator(); p.style = .spinning; p.controlSize = .small; p.startAnimation(nil)
            add(row([p, ActionButton("取消") { [store] in store.setPairing(false) }]))
        } else {
            add(label("和平板互通", .title3, bold: true))
            add(label("配对后，曲谱、练习记录和课程进度自动同步，平板拍的谱子由这台 Mac 识别。只在同一个无线网内直接传输，全程加密，不经过服务器。", .body, .secondaryLabelColor))
            add(ActionButton("配对新平板") { [store] in store.setPairing(true) })
        }
        if let e = store.server.problem { let l = label(e, .callout, .systemRed); add(l) }
        rule()
        if store.pads.isEmpty { add(label("还没有配对的平板", .body, .secondaryLabelColor)) }
        for d in store.pads {
            let on = store.server.online.contains(d.id), dot = NSImageView(image: NSImage(systemSymbolName: "circle.fill", accessibilityDescription: on ? "在线" : "不在线")!)
            dot.contentTintColor = on ? .systemGreen : .tertiaryLabelColor; dot.symbolConfiguration = .init(pointSize: 8, weight: .regular)
            let seen = on ? "在线" : d.lastSeen.map { "上次连接 " + $0.formatted(.relative(presentation: .named)) } ?? "还没有连接过"
            let gap = NSView(); gap.setContentHuggingPriority(.init(1), for: .horizontal)
            let line = row([dot, label(d.name), label(seen, .callout, .secondaryLabelColor), gap, ActionButton("取消配对") { [weak self] in self?.forget(d) }])
            add(line); line.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
        }
        rule()
        let on = NSButton(checkboxWithTitle: "允许平板连接", target: self, action: #selector(toggle)); on.state = store.isEnabled ? .on : .off; add(on)
        let name = ActionField(placeholder: "名称") { [store] in store.setMacName($0) }; name.show(store.macName); name.widthAnchor.constraint(equalToConstant: 220).isActive = true
        add(row([label("在平板上显示为", .body, .secondaryLabelColor), name]))
    }

    @objc private func toggle(_ b: NSButton) { store.setEnabled(b.state == .on) }
    private func forget(_ d: PairedDevice) {
        let a = NSAlert(); a.messageText = "取消和“\(d.name)”的配对？"; a.informativeText = "两边已有的曲谱和记录都会保留，只是不再同步。"
        a.addButton(withTitle: "取消配对"); a.addButton(withTitle: "保留")
        a.beginSheetModal(for: window!) { [store] r in if r == .alertFirstButtonReturn { store.server.forget(d.id) } }
    }
}
