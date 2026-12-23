import AppKit
import PracticeKit
import SyncKit
import UniformTypeIdentifiers

/// 曲库：自己的曲谱（和平板共用）加上内置曲目。
@MainActor
final class LibraryPage: NSView, MainPage, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    private enum Filter: String, CaseIterable { case all = "全部", mine = "我的曲谱", song = "内置曲目", technique = "基本功" }
    private struct Row { var id: String, title: String, composer: String, difficulty: Int, measures: Int, best: Int, kind: String, updated: Int64, record: ItemRecord?, ready: Bool }
    static let types = ["mxl", "musicxml", "xml", "mscz", "mscx", "mid", "midi"]

    private let table = NSTableView(), status = label("", .callout, .secondaryLabelColor), search = NSSearchField()
    private var rows: [Row] = [], filter = Filter.all, query = ""
    private let store = Store.shared

    init() {
        super.init(frame: .zero)
        for (id, name, width) in [("title", "曲名", 280.0), ("composer", "作者", 130), ("difficulty", "难度", 60), ("measures", "小节", 50), ("best", "成绩", 90), ("kind", "来源", 90), ("updated", "修改时间", 140)] {
            let c = NSTableColumn(identifier: .init(id)); c.title = name; c.width = width
            c.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: id == "title" || id == "composer" || id == "difficulty")
            table.addTableColumn(c)
        }
        table.dataSource = self; table.delegate = self; table.style = .inset; table.rowHeight = 28; table.usesAlternatingRowBackgroundColors = true; table.allowsMultipleSelection = true
        table.target = self; table.doubleAction = #selector(openSelected); table.registerForDraggedTypes([.fileURL])
        let menu = NSMenu(); menu.delegate = self; table.menu = menu
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.borderType = .noBorder
        search.placeholderString = "曲名或作者"; search.delegate = self; search.widthAnchor.constraint(equalToConstant: 200).isActive = true
        let head = NSView(), foot = NSView()
        head.fill(row([SegmentsView(Filter.allCases, .all, \.rawValue) { [weak self] in self?.filter = $0; self?.reload() }, spacer(), search, ActionButton("导入…", symbol: "square.and.arrow.down", tip: "支持 MuseScore、MusicXML 和 MIDI") { [weak self] in self?.importFiles(nil) }]), NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16))
        foot.fill(status, NSEdgeInsets(top: 6, left: 18, bottom: 8, right: 18))
        fill(stack([head, scroll, foot])); scroll.setContentHuggingPriority(.init(1), for: .vertical)
    }
    required init?(coder: NSCoder) { fatalError() }

    func reload() {
        let keep = Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil }), progress = store.progress.pieces
        let mine = filter == .all || filter == .mine ? store.entries.map { e in
            Row(id: e.id, title: e.record.title, composer: e.record.composer, difficulty: e.record.difficulty, measures: e.record.measures, best: progress[e.id]?.bestPercent ?? 0,
                kind: !e.ready ? "等待传来" : ["mscz", "mscx"].contains(e.record.ext) ? "MuseScore" : ["mid", "midi"].contains(e.record.ext) ? "MIDI" : "MusicXML", updated: e.record.updatedAt, record: e.record, ready: e.ready)
        } : []
        let songs = Library.content.songs.filter { filter == .all || (filter == .song && $0.shelf == .song) || (filter == .technique && $0.shelf == .technique) }.map { s in
            Row(id: s.id, title: s.title, composer: s.composer, difficulty: Library.difficulty(s), measures: 0, best: progress[s.id]?.bestPercent ?? 0, kind: s.shelf == .song ? "内置" : "基本功", updated: 0, record: nil, ready: true)
        }
        let q = query.trimmingCharacters(in: .whitespaces)
        rows = (mine + songs).filter { q.isEmpty || ($0.title + " " + $0.composer).localizedStandardContains(q) }
        if let d = table.sortDescriptors.first, let key = d.key {
            func order(_ a: Row, _ b: Row) -> ComparisonResult {
                switch key {
                case "title": a.title.localizedStandardCompare(b.title)
                case "composer": a.composer.localizedStandardCompare(b.composer)
                case "kind": a.kind.localizedStandardCompare(b.kind)
                default: { x, y in x < y ? .orderedAscending : x > y ? .orderedDescending : .orderedSame }(key == "difficulty" ? Int64(a.difficulty) : key == "measures" ? Int64(a.measures) : key == "best" ? Int64(a.best) : a.updated, key == "difficulty" ? Int64(b.difficulty) : key == "measures" ? Int64(b.measures) : key == "best" ? Int64(b.best) : b.updated)
                }
            }
            rows = rows.enumerated().sorted { a, b in let r = order(a.element, b.element); return r == .orderedSame ? a.offset < b.offset : (r == .orderedAscending) == d.ascending }.map(\.element)
        }
        table.reloadData()
        table.selectRowIndexes(IndexSet(rows.enumerated().filter { keep.contains($0.element.id) }.map(\.offset)), byExtendingSelection: false)
        let busy = store.jobs.values.first { $0.state == "working" }, pads = store.pads.filter { store.server.online.contains($0.id) }.map(\.name)
        status.stringValue = ["我的曲谱 \(store.entries.count) 份", busy.map { "正在替平板识别“\($0.name)”" + ($0.pages > 1 ? "（第 \($0.page + 1) / \($0.pages) 页）" : "") } ?? "",
                              pads.isEmpty ? (store.pads.isEmpty ? "" : "平板不在线") : "已连接：\(pads.joined(separator: "、"))"].filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }

    func numberOfRows(in t: NSTableView) -> Int { rows.count }
    func tableView(_ t: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) { reload() }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row i: Int) -> NSView? {
        guard let c else { return nil }
        let r = rows[i]
        let text = switch c.identifier.rawValue {
        case "title": r.title
        case "composer": r.composer.components(separatedBy: "\n")[0]
        case "difficulty": r.difficulty > 0 ? difficultyWord(r.difficulty) : ""
        case "measures": r.measures > 0 ? "\(r.measures)" : ""
        case "best": store.progress.pieces[r.id]?.learnedAll == true ? "已学会" : r.best > 0 ? "最好 \(r.best)%" : ""
        case "kind": r.kind
        default: r.updated > 0 ? Date(timeIntervalSince1970: Double(r.updated) / 1000).formatted(date: .numeric, time: .shortened) : ""
        }
        let cell = NSTableCellView(), l = NSTextField(labelWithString: text)
        l.lineBreakMode = .byTruncatingTail; l.textColor = !r.ready || c.identifier.rawValue != "title" ? .secondaryLabelColor : .labelColor
        l.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(l); cell.textField = l
        NSLayoutConstraint.activate([l.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), l.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2), l.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        return cell
    }

    private var chosen: [Row] {
        let i = table.clickedRow, set = i >= 0 && !table.selectedRowIndexes.contains(i) ? IndexSet(integer: i) : table.selectedRowIndexes
        return set.compactMap { rows.indices.contains($0) ? rows[$0] : nil }
    }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        let list = chosen
        guard let r = list.first else { return }
        func item(_ t: String, _ a: Selector) { m.addItem(withTitle: t, action: a, keyEquivalent: "").target = self }
        if list.count == 1 {
            item("打开", #selector(openSelected)); item("自由练习", #selector(practiceSelected))
            if let rec = r.record {
                if rec.partNames.count > 1 {
                    let parts = NSMenuItem(title: "练习声部", action: nil, keyEquivalent: ""), sub = NSMenu()
                    for (i, n) in rec.partNames.enumerated() { let p = NSMenuItem(title: n, action: #selector(pickPart), keyEquivalent: ""); p.target = self; p.tag = i; p.state = i == rec.partIndex ? .on : .off; sub.addItem(p) }
                    parts.submenu = sub; m.addItem(parts)
                }
                m.addItem(.separator())
                if ["mxl", "musicxml", "xml"].contains(rec.ext) { item("修改曲谱、对照照片…", #selector(editSelected)) }
                item("重新命名…", #selector(renameSelected)); item("导出…", #selector(exportSelected))
            }
        }
        if list.contains(where: { $0.record != nil }) { m.addItem(.separator()); item("删除", #selector(delete(_:))) }
    }

    /// 打开曲谱的修改窗口（对照照片）。
    static func edit(_ id: String) {
        guard let url = Store.shared.url(id), FileManager.default.fileExists(atPath: url.path) else { NSSound.beep(); return }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, e in if let e { NSApp.presentError(e) } }
    }
    @objc private func openSelected() { if let r = chosen.first { MainWindowController.shared.open(piece: r.id) } }
    @objc private func practiceSelected() { if let r = chosen.first { Practice.free(r.id) } }
    @objc private func editSelected() { if let r = chosen.first { Self.edit(r.id) } }
    @objc private func pickPart(_ i: NSMenuItem) { if let r = chosen.first { store.setPart(r.id, i.tag) } }
    @objc private func renameSelected() {
        guard let r = chosen.first, let window else { return }
        let a = NSAlert(), f = NSTextField(string: r.title); f.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        a.messageText = "重新命名"; a.accessoryView = f; a.addButton(withTitle: "保存"); a.addButton(withTitle: "取消"); a.window.initialFirstResponder = f
        a.beginSheetModal(for: window) { [store] b in if b == .alertFirstButtonReturn { store.rename(r.id, f.stringValue.trimmingCharacters(in: .whitespaces)) } }
    }
    @objc private func exportSelected() {
        guard let r = chosen.first, let rec = r.record, let from = store.url(r.id), let window else { return }
        let p = NSSavePanel(); p.nameFieldStringValue = r.title.replacingOccurrences(of: "/", with: "-") + "." + rec.ext
        p.beginSheetModal(for: window) { b in
            guard b == .OK, let to = p.url else { return }
            do { try Data(contentsOf: from).write(to: to, options: .atomic) } catch { NSApp.presentError(error) }
        }
    }
    @objc func delete(_ s: Any?) {
        let list = chosen.filter { $0.record != nil }
        guard !list.isEmpty, let window else { NSSound.beep(); return }
        let a = NSAlert(); a.messageText = list.count == 1 ? "删除“\(list[0].title)”？" : "删除选中的 \(list.count) 份曲谱？"
        a.informativeText = store.pads.isEmpty ? "文件会移到废纸篓，练习记录保留。" : "平板上的也会一起删除；这台 Mac 上的文件会移到废纸篓。练习记录保留。"
        a.addButton(withTitle: "删除").hasDestructiveAction = true; a.addButton(withTitle: "取消")
        a.beginSheetModal(for: window) { [store] b in if b == .alertFirstButtonReturn { list.forEach { store.remove($0.id) } } }
    }
    @objc func importFiles(_ s: Any?) {
        let p = NSOpenPanel(); p.allowsMultipleSelection = true; p.prompt = "导入"; p.allowedContentTypes = Self.types.compactMap { UTType(filenameExtension: $0) }
        guard let window else { return }
        p.beginSheetModal(for: window) { [weak self] r in if r == .OK { self?.add(p.urls) } }
    }

    private func add(_ urls: [URL]) {
        var failed: [String] = [], last: String?
        for u in urls { do { last = try store.importFile(u) } catch { failed.append("\(u.lastPathComponent)：\(error.localizedDescription)") } }
        if !failed.isEmpty, let window { let a = NSAlert(); a.messageText = "有 \(failed.count) 个文件没能导入"; a.informativeText = failed.prefix(12).joined(separator: "\n"); a.beginSheetModal(for: window) }
        else if urls.count == 1, let last { MainWindowController.shared.open(piece: last) }
    }

    func tableView(_ t: NSTableView, validateDrop i: NSDraggingInfo, proposedRow: Int, proposedDropOperation: NSTableView.DropOperation) -> NSDragOperation { t.setDropRow(-1, dropOperation: .on); return .copy }
    func tableView(_ t: NSTableView, acceptDrop i: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        let urls = (i.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).filter { Self.types.contains($0.pathExtension.lowercased()) }
        add(urls); return !urls.isEmpty
    }
    func controlTextDidChange(_ n: Notification) { query = search.stringValue; reload() }
}
