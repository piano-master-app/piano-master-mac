import AppKit
import PracticeKit
import ScoreKit
import UniformTypeIdentifiers

extension UTType { static let course = UTType(exportedAs: "tech.xvanturing.pianomaster.course") }

/// 课包：存在曲库里，扩展名 pmcourse。这里把它们和内置课程合在一起查。
@MainActor
extension Library {
    private static var cache: [String: CoursePack] = [:]
    /// 课程页正在看哪个课包。
    static var selectedCourse = Content.builtinCourse

    /// 按加入的先后。内容留在内存里，曲谱用到时才解析。
    static var packs: [CoursePack] {
        let list = Store.shared.courses
        let fresh = list.compactMap { e -> (String, CoursePack)? in
            if let p = cache[e.record.sha] { return (e.record.sha, p) }
            guard let url = Store.shared.url(e.id), let d = try? Data(contentsOf: url), let p = try? CoursePack.read(d) else { return nil }
            return (e.record.sha, p)
        }
        let now = Dictionary(fresh, uniquingKeysWith: { a, _ in a })
        if Set(now.keys) != Set(cache.keys) {
            for p in cache.values { Lang.learn(pack: p.id, [:]) }
            for p in now.values { Lang.learn(pack: p.id, p.info.translations) }
        }
        cache = now
        return fresh.map(\.1)
    }
    static func pack(_ id: String) -> CoursePack? { packs.first { $0.id == id } }
    /// 课包里的课和曲子，编号都是“课包:……”。
    private static func split(_ id: String) -> (CoursePack, String)? {
        guard let i = id.firstIndex(of: ":"), let p = pack(String(id[..<i])) else { return nil }
        return (p, String(id[id.index(after: i)...]))
    }

    static func lesson(_ id: String) -> Lesson? { content.lesson(id) ?? split(id)?.0.find(id) }
    static func next(after id: String) -> Lesson? { content.lesson(id) != nil ? content.next(after: id) : split(id)?.0.next(after: id) }
    /// 取这一课里要弹的曲谱。
    static func sheets(for lesson: String) -> (String) throws -> SheetMusic { if let p = split(lesson)?.0 { return p.sheet } else { return content.sheet } }
    static func coursePiece(_ id: String) -> (pack: CoursePack, key: String)? { split(id).flatMap { p, k in p.info.scores[k] == nil ? nil : (p, k) } }

    private static func touched(_ p: CoursePack) -> [String: Int64] {
        let all = Store.shared.progress.lessons
        return Dictionary(uniqueKeysWithValues: p.lessons.compactMap { l in all[l.id].map { (l.id, max($0.markedAt, $0.stepAt)) } }.filter { $0.1 > 0 })
    }
    static func upNext(_ p: CoursePack) -> Lesson? { p.upNext(done: Store.shared.doneLessons, touched: touched(p)) }
    /// 正在学的课包各自的下一课，最近学的在前。
    static var studying: [CourseNext] {
        packs.compactMap { p -> (Int64, CourseNext)? in
            guard let last = touched(p).values.max(), let l = upNext(p) else { return nil }
            return (last, CourseNext(lesson: l.id, title: l.title, course: p.title))
        }.sorted { $0.0 > $1.0 }.map(\.1)
    }

    static func write(_ p: CoursePack) throws -> Data { Zip.write(try p.contents().map { Zip.Entry(name: $0.name, data: $0.data) }) }

    /// 导出课包，内置的入门课程也可以。
    static func export(_ id: String, from window: NSWindow) {
        let title = tr(pack(id)?.title ?? Content.builtinTitle), p = NSSavePanel()
        p.allowedContentTypes = [.course]; p.nameFieldStringValue = title.replacingOccurrences(of: "/", with: "-") + "." + CoursePack.fileExtension
        p.beginSheetModal(for: window) { b in
            guard b == .OK, let to = p.url else { return }
            do { try courseData(id).write(to: to, options: .atomic) } catch { NSApp.presentError(error) }
        }
    }
    static func courseData(_ id: String) throws -> Data {
        if id == Content.builtinCourse { return try write(content.pack(generator: ScorePackage.generator)) }
        guard let url = Store.shared.url(id) else { throw ScoreFormatError(loc("找不到这个课包")) }
        return try Data(contentsOf: url)
    }

    /// 做课包时从曲库或内置曲目取一份曲谱；照片不带进去。
    static func source(_ id: String) throws -> (title: String, composer: String, ext: String, part: Int, data: Data, sheet: SheetMusic) {
        if let r = Store.shared.state.items[id], !r.deleted, let url = Store.shared.url(id) {
            var data = try Data(contentsOf: url)
            let sheet = try ScoreImporter.load(data, fileName: url.lastPathComponent, partIndex: r.partIndex)
            if r.ext == "mxl", var p = try? ScorePackage(data), !p.pages.isEmpty || !p.positions.isEmpty { p.pages = []; p.positions = [:]; p.doubts = []; p.files = [:]; p.sourceName = ""; data = try p.data() }
            return (r.title, r.composer, r.ext, r.partIndex, data, sheet)
        }
        guard let s = content.song(id) else { throw ScoreFormatError(loc("找不到这首曲子")) }
        return (tr(s.title), tr(s.composer), "musicxml", 0, try content.data(s.score), try content.sheet(s.score))
    }
}

// MARK: 课程页

/// 课程：上面选课包，下面是这个课包的课。
@MainActor
final class LessonsPage: ScrollPage, MainPage {
    init() { super.init() }
    required init?(coder: NSCoder) { fatalError() }

    func reload() {
        let s = Store.shared, content = Library.content, done = s.doneLessons, all = content.allLessons, packs = Library.packs
        clear()
        let pack = packs.first { $0.id == Library.selectedCourse }, id = pack?.id ?? Content.builtinCourse
        func open(_ id: String?) { CourseEditor.open(id) }
        add(row([label(loc("课程"), .largeTitle, bold: true), spacer(), ActionButton(loc("导入课包…"), symbol: "square.and.arrow.down") { [weak self] in self?.importPack() }, ActionButton(loc("做课包…"), symbol: "plus") { open(nil) }]))

        if !packs.isEmpty {
            func card(_ cid: String, _ title: String, _ ids: [String]) -> NSView {
                let n = ids.filter(done.contains).count, on = cid == id
                let bar = BarView(Double(n) / Double(max(ids.count, 1)))
                let v = CardView(wide(stack([oneLine(label(title, .body, bold: true)), label(loc("\(n) / \(ids.count) 课"), .callout, .secondaryLabelColor), bar], spacing: 6)), inset: 12, border: on ? .controlAccentColor : nil, name: title) { [weak self] in Library.selectedCourse = cid; self?.reload() }
                if on { v.setAccessibilityValue(loc("已选中")) }
                return v
            }
            add(FlowView([card(Content.builtinCourse, tr(Content.builtinTitle), all.map(\.id))] + packs.map { card($0.id, tr($0.title), $0.lessons.map(\.id)) }, gap: 12, minItemWidth: 200))
        }

        // 有基础的人从自己的起点往后学，前面的课随时可以回来看
        let from = all.firstIndex { $0.id == s.level.firstLesson } ?? 0
        let next = pack.map { Library.upNext($0)?.id } ?? (all[from...].first { !done.contains($0.id) } ?? all.first { !done.contains($0.id) })?.id
        let lessons = pack?.lessons ?? all, units = pack?.units ?? content.units, n = lessons.filter { done.contains($0.id) }.count
        var words: [NSView] = [label(tr(pack?.title ?? Content.builtinTitle), .title1, bold: true), label(loc("学会 \(n) / \(lessons.count) 课。已经会的可以点右边的圆圈跳过。"), .body, .secondaryLabelColor)]
        if let i = pack?.info { for t in [tr(i.about), i.author.isEmpty ? "" : loc("作者：\(tr(i.author))"), tr(i.credits)] where !t.isEmpty { words.append(label(t, .body, .secondaryLabelColor)) } }
        else if packs.isEmpty { words.append(label(loc("还可以导入别人做好的课包，或者从曲库挑几首曲子、写上讲解，自己做一个。"), .body, .secondaryLabelColor)) }
        var tools: [NSView] = [ActionButton(loc("导出…"), symbol: "square.and.arrow.up") { [weak self] in if let w = self?.window { Library.export(id, from: w) } }]
        if let pack { tools += [ActionButton(loc("编辑…"), symbol: "pencil") { open(pack.id) }, ActionButton(loc("删除"), symbol: "trash") { [weak self] in self?.remove(pack) }] }
        let head = row([wide(stack(words, spacing: 4))] + tools); head.alignment = .top
        add(head)

        for (i, u) in units.enumerated() {
            if !u.title.trimmingCharacters(in: .whitespaces).isEmpty { add(label("\(i + 1). \(tr(u.title))", .title2, bold: true)) }
            add(FlowView(u.lessons.map { l in
                let ok = done.contains(l.id), now = l.id == next
                let mark = ActionButton("", symbol: ok ? "checkmark.circle.fill" : "circle", tip: ok ? loc("取消已会") : loc("标为已会")) { s.skipLesson(l.id, !ok) }
                mark.isBordered = false; mark.contentTintColor = ok ? Palette.ok : .tertiaryLabelColor
                let text = column([oneLine(label(tr(l.title), .body, bold: true))] + (l.goal.isEmpty ? [] : [oneLine(label(tr(l.goal), .callout, .secondaryLabelColor))]), spacing: 2)
                return CardView(row([symbol(now ? "play.circle.fill" : "graduationcap", 20, now ? Palette.amber : ok ? Palette.ok : .tertiaryLabelColor), text, spacer(), mark], spacing: 12), border: now ? Palette.amber : nil, name: tr(l.title)) { Practice.lesson(l.id) }
            }, gap: 12, minItemWidth: 290))
        }
    }

    private func importPack() {
        guard let window else { return }
        let p = NSOpenPanel(); p.prompt = loc("导入"); p.allowedContentTypes = [.course]; p.allowsMultipleSelection = true
        p.beginSheetModal(for: window) { if $0 == .OK { MainWindowController.shared.importFiles(p.urls) } }
    }

    private func remove(_ p: CoursePack) {
        guard let window else { return }
        let a = NSAlert(); a.messageText = loc("删除课包“\(tr(p.title))”？")
        a.informativeText = (Store.shared.pads.isEmpty ? "" : loc("平板上的也会一起删除。")) + loc("课包文件会移到废纸篓。学习进度保留，以后重新导入同一个课包，可以接着学。")
        a.addButton(withTitle: loc("删除")).hasDestructiveAction = true; a.addButton(withTitle: loc("取消"))
        a.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { Library.selectedCourse = Content.builtinCourse; Store.shared.remove(p.id) } }
    }
}

// MARK: 编辑

/// 做课包或改课包：左边是章节和课，可以拖动排序；右边写讲解。
@MainActor
final class CourseEditor: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSTextViewDelegate {
    private enum Line: Equatable { case unit(Int), lesson(Int, Int) }
    private static var opened: [CourseEditor] = []
    private static let drag = NSPasteboard.PasteboardType("tech.xvanturing.pianomaster.course-line")

    private(set) var info: CourseInfo
    private let base: CoursePack?
    private var added: [String: Data] = [:]
    private var dirty = false { didSet { window?.isDocumentEdited = dirty; refresh() } }
    private let table = NSTableView(), detail = NSView(), text = NSTextView()
    private let name = NSTextField(), author = NSTextField(), about = NSTextField(), title = NSTextField(), goal = NSTextField()
    private var saveButton: ActionButton!, removeButton: ActionButton!

    static func open(_ id: String?) {
        if let id, let e = opened.first(where: { $0.info.id == id }) { e.showWindow(nil); return }
        let e = CourseEditor(id.flatMap(Library.pack)); opened.append(e); SelfTestHook.present(e.window!)
    }
    static var current: CourseEditor? { opened.last }

    private init(_ p: CoursePack?) {
        base = p
        info = p?.info ?? CourseInfo(id: UUID().uuidString.lowercased(), title: "")
        if info.units.isEmpty { info.units = [CourseUnit()] }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: w)
        w.title = p == nil ? loc("做课包") : loc("编辑课包"); w.minSize = NSSize(width: 720, height: 460); w.isReleasedWhenClosed = false; w.delegate = self; w.tabbingMode = .disallowed; w.center()
        for (f, v, hint) in [(name, info.title, loc("课包名称")), (author, info.author, loc("作者")), (about, info.about, loc("简介：适合谁、学完能做到什么")), (title, "", loc("标题")), (goal, "", loc("一句话目标，显示在课程列表里"))] {
            f.stringValue = v; f.placeholderString = hint; f.delegate = self; f.setAccessibilityLabel(hint)
        }
        table.addTableColumn(NSTableColumn(identifier: .init("name"))); table.headerView = nil; table.rowHeight = 40; table.dataSource = self; table.delegate = self; table.style = .inset
        table.registerForDraggedTypes([Self.drag])
        let list = NSScrollView(); list.documentView = table; list.hasVerticalScroller = true; list.borderType = .bezelBorder
        text.isRichText = false; text.font = .systemFont(ofSize: 14); text.delegate = self; text.allowsUndo = true; text.isAutomaticQuoteSubstitutionEnabled = false; text.textContainerInset = NSSize(width: 6, height: 8)
        text.isVerticallyResizable = true; text.autoresizingMask = [.width]; text.setAccessibilityLabel(loc("讲解"))
        saveButton = primary(loc("保存")) { [weak self] in self?.save() }; saveButton.keyEquivalent = "s"; saveButton.keyEquivalentModifierMask = .command
        removeButton = ActionButton(loc("去掉"), symbol: "minus") { [weak self] in self?.removeSelected() }
        let tools = row([ActionButton(loc("从曲库添加…"), symbol: "plus") { [weak self] in self?.pick() }, ActionButton(loc("添加章节")) { [weak self] in self?.addUnit() }, removeButton])
        let left = stack([list, tools], spacing: 10); list.setContentHuggingPriority(.init(1), for: .vertical); left.widthAnchor.constraint(equalToConstant: 340).isActive = true
        _ = wide(detail)
        let middle = row([left, detail], spacing: 18); middle.alignment = .top; middle.distribution = .fill; middle.setContentHuggingPriority(.init(1), for: .vertical)
        for v in [left, detail] { v.heightAnchor.constraint(equalTo: middle.heightAnchor).isActive = true }
        author.widthAnchor.constraint(equalToConstant: 200).isActive = true
        let hint = label(info.translations.isEmpty ? loc("每首曲子是一课，自动安排好：先看讲解、听一遍，再分手弹、双手慢合、跟拍。拖动可以调整先后。") : loc("这个课包带有译文。这里改的是原文，改过的句子会去掉译文。"), .callout, .secondaryLabelColor)
        w.contentView!.fill(stack([row([wide(name), author]), about, middle, row([wide(hint), saveButton])], spacing: 12), NSEdgeInsets(top: 18, left: 20, bottom: 16, right: 20))
        rebuild(select: nil); refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: 列表

    private var lines: [Line] {
        info.units.enumerated().flatMap { u, unit in (info.units.count > 1 || !unit.title.isEmpty ? [Line.unit(u)] : []) + unit.lessons.indices.map { Line.lesson(u, $0) } }
    }
    private var selected: Line? { let l = lines; return l.indices.contains(table.selectedRow) ? l[table.selectedRow] : nil }
    private var filling = false

    private func rebuild(select: Line?) {
        filling = true; table.reloadData()
        if let select, let i = lines.firstIndex(of: select) { table.selectRowIndexes([i], byExtendingSelection: false); table.scrollRowToVisible(i) } else { table.deselectAll(nil) }
        filling = false; showDetail()
    }
    func numberOfRows(in t: NSTableView) -> Int { lines.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row r: Int) -> NSView? {
        let cell = NSTableCellView()
        switch lines[r] {
        case .unit(let u): cell.fill(oneLine(label("\(u + 1). \(info.units[u].title.isEmpty ? loc("未命名的章节") : info.units[u].title)", .body, bold: true)), NSEdgeInsets(top: 11, left: 2, bottom: 0, right: 4))
        case .lesson(let u, let i):
            let l = info.units[u].lessons[i], note = l.explanation.replacingOccurrences(of: "\n", with: " ")
            cell.fill(column([oneLine(label(l.title.isEmpty ? loc("未命名") : l.title)), oneLine(label(note.isEmpty ? loc("还没写讲解") : note, .callout, .secondaryLabelColor))], spacing: 1), NSEdgeInsets(top: 3, left: 14, bottom: 3, right: 4))
        }
        return cell
    }
    func tableViewSelectionDidChange(_ n: Notification) { if !filling { showDetail() } }

    func tableView(_ t: NSTableView, pasteboardWriterForRow r: Int) -> NSPasteboardWriting? {
        guard case .lesson = lines[r] else { return nil }
        let i = NSPasteboardItem(); i.setString("\(r)", forType: Self.drag); return i
    }
    func tableView(_ t: NSTableView, validateDrop i: NSDraggingInfo, proposedRow r: Int, proposedDropOperation o: NSTableView.DropOperation) -> NSDragOperation {
        guard i.draggingSource as? NSTableView === t else { return [] }
        let first = lines.first.map { if case .unit = $0 { 1 } else { 0 } } ?? 0
        t.setDropRow(max(r, first), dropOperation: .above); return .move
    }
    func tableView(_ t: NSTableView, acceptDrop i: NSDraggingInfo, row r: Int, dropOperation o: NSTableView.DropOperation) -> Bool {
        guard let from = i.draggingPasteboard.string(forType: Self.drag).flatMap(Int.init) else { return false }
        return move(from, to: r)
    }
    /// 把第 from 行的课放到第 to 行之前。
    @discardableResult func move(_ from: Int, to: Int) -> Bool {
        let all = lines
        guard all.indices.contains(from), case .lesson(let u, let i) = all[from], to > 0 || all[0] != .unit(0) else { return false }
        // 先算目标位置：前一行是章节就放到它最前面，是课就放在它后面
        var (v, j) = (0, 0)
        if to > 0 { switch all[to - 1] { case .unit(let a): (v, j) = (a, 0); case .lesson(let a, let b): (v, j) = (a, b + 1) } }
        let l = info.units[u].lessons.remove(at: i)
        if u == v, i < j { j -= 1 }
        info.units[v].lessons.insert(l, at: j); dirty = true; rebuild(select: .lesson(v, j))
        return true
    }

    // MARK: 右边

    private func showDetail() {
        detail.subviews.forEach { $0.removeFromSuperview() }
        removeButton.isEnabled = selected != nil
        switch selected {
        case .lesson(let u, let i):
            let l = info.units[u].lessons[i]
            title.placeholderString = loc("标题"); title.stringValue = l.title; goal.stringValue = l.goal; text.string = l.explanation; text.undoManager?.removeAllActions(withTarget: text)
            let s = NSScrollView(); s.documentView = text; s.hasVerticalScroller = true; s.borderType = .bezelBorder; s.setContentHuggingPriority(.init(1), for: .vertical)
            detail.fill(stack([title, goal, label(loc("讲解（空一行分段）"), .callout, .secondaryLabelColor), s], spacing: 8))
        case .unit(let u):
            title.placeholderString = loc("章节名称"); title.stringValue = info.units[u].title
            detail.fill(stack([title, spacer()], spacing: 8))
        case nil:
            let l = label(info.lessons.isEmpty ? loc("先从曲库添加几首曲子。") : loc("在左边选一课，写讲解。"), .title3, .secondaryLabelColor); l.alignment = .center
            l.translatesAutoresizingMaskIntoConstraints = false; detail.addSubview(l)
            NSLayoutConstraint.activate([l.centerXAnchor.constraint(equalTo: detail.centerXAnchor), l.centerYAnchor.constraint(equalTo: detail.centerYAnchor)])
        }
    }

    func controlTextDidChange(_ n: Notification) {
        switch n.object as? NSTextField {
        case name: info.title = name.stringValue
        case author: info.author = author.stringValue
        case about: info.about = about.stringValue
        case title, goal:
            if case .lesson(let u, let i) = selected { info.units[u].lessons[i].title = title.stringValue; info.units[u].lessons[i].goal = goal.stringValue } else if case .unit(let u) = selected { info.units[u].title = title.stringValue }
            redrawRow()
        default: return
        }
        dirty = true
    }
    func textDidChange(_ n: Notification) {
        guard case .lesson(let u, let i) = selected else { return }
        info.units[u].lessons[i].explanation = text.string.trimmingCharacters(in: .whitespacesAndNewlines); redrawRow(); dirty = true
    }
    private func redrawRow() { table.reloadData(forRowIndexes: [table.selectedRow], columnIndexes: [0]) }
    private func refresh() { saveButton?.isEnabled = dirty && !info.lessons.isEmpty && !info.title.trimmingCharacters(in: .whitespaces).isEmpty }

    // MARK: 操作

    private func addUnit() { info.units.append(CourseUnit(title: loc("新的一章"))); dirty = true; rebuild(select: .unit(info.units.count - 1)); window?.makeFirstResponder(title) }

    private func removeSelected() {
        switch selected {
        case .lesson(let u, let i): info.units[u].lessons.remove(at: i)
        // 章节里的课并到前一章，不跟着删
        case .unit(let u):
            let rest = info.units.remove(at: u).lessons
            if info.units.isEmpty { info.units = [CourseUnit(lessons: rest)] } else if u > 0 { info.units[u - 1].lessons += rest } else { info.units[0].lessons = rest + info.units[0].lessons }
        case nil: return
        }
        dirty = true; rebuild(select: nil)
    }

    private func pick() { let p = ScorePicker { [weak self] in self?.add($0) }; window?.beginSheet(p.window) { _ in _ = p } }

    func add(_ ids: [String]) {
        let keys = CourseMaker.freeKeys(info)
        var failed: [String] = [], last: Line?
        for id in ids {
            do {
                let s = try Library.source(id), key = keys.next()!, file = "scores/\(key)-\(UUID().uuidString.prefix(8).lowercased()).\(s.ext)"
                added[file] = s.data; info.scores[key] = CourseScore(file: file, title: s.title, composer: s.composer, part: s.part)
                let u = info.units.count - 1
                info.units[u].lessons.append(CourseMaker.lesson(key, title: s.title, goal: "", text: "", sheet: s.sheet)); last = .lesson(u, info.units[u].lessons.count - 1)
            } catch { failed.append(tr(error.localizedDescription)) }
        }
        dirty = true; rebuild(select: last)
        if !failed.isEmpty { alert(loc("有 \(failed.count) 首没能加入"), failed.joined(separator: "\n")) }
    }

    @discardableResult func save() -> Bool {
        window?.makeFirstResponder(nil)
        var i = info
        i.title = i.title.trimmingCharacters(in: .whitespaces); i.generator = ScorePackage.generator; i.units.removeAll { $0.lessons.isEmpty }
        do {
            // 读回来检查一遍再存
            let data = try Library.write(base?.edited(i, added: added) ?? CoursePack(i, files: added))
            try Store.shared.putCourse(data)
        } catch { alert(loc("没有保存成功"), tr(error.localizedDescription)); return false }
        dirty = false; Library.selectedCourse = i.id
        close(); MainWindowController.shared.show(.lessons)
        return true
    }
    private func alert(_ t: String, _ m: String) { let a = NSAlert(); a.messageText = t; a.informativeText = m; if let window { a.beginSheetModal(for: window) } }

    #if DEBUG || SELFTEST
    func fillForTest(title t: String, explanation: String) {
        name.stringValue = t; info.title = t; author.stringValue = "自检"; info.author = "自检"
        text.string = explanation; textDidChange(Notification(name: NSText.didChangeNotification))
    }
    #endif

    func windowShouldClose(_ w: NSWindow) -> Bool {
        guard dirty else { return true }
        let a = NSAlert(); a.messageText = loc("要保存对课包的修改吗？"); a.informativeText = loc("不保存的话，刚才的修改会丢掉。")
        a.addButton(withTitle: loc("保存")); a.addButton(withTitle: loc("取消")); a.addButton(withTitle: loc("不保存"))
        a.buttons[0].isEnabled = saveButton.isEnabled
        a.beginSheetModal(for: w) { [weak self] r in
            if r == .alertFirstButtonReturn { DispatchQueue.main.async { self?.save() } } else if r == .alertThirdButtonReturn { self?.dirty = false; self?.close() }
        }
        return false
    }
    func windowWillClose(_ n: Notification) { Self.opened.removeAll { $0 === self } }
}

/// 从曲库和内置曲目里挑几首。
@MainActor
private final class ScorePicker: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 480), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    private let table = NSTableView(), search = NSSearchField(), all: [(id: String, title: String, composer: String)]
    private var shown: [(id: String, title: String, composer: String)] = []

    init(_ done: @escaping ([String]) -> Void) {
        all = Store.shared.entries.filter(\.ready).map { ($0.id, $0.record.title, $0.record.composer) } + Library.content.songs.map { ($0.id, tr($0.title), tr($0.composer)) }
        shown = all
        super.init()
        for (id, t, w) in [("title", loc("曲名"), 260.0), ("composer", loc("作者"), 140)] { let c = NSTableColumn(identifier: .init(id)); c.title = t; c.width = w; table.addTableColumn(c) }
        table.dataSource = self; table.delegate = self; table.allowsMultipleSelection = true; table.style = .inset; table.usesAlternatingRowBackgroundColors = true
        let s = NSScrollView(); s.documentView = table; s.hasVerticalScroller = true; s.borderType = .bezelBorder; s.setContentHuggingPriority(.init(1), for: .vertical)
        search.placeholderString = loc("曲名或作者"); search.delegate = self
        let ok = primary(loc("添加")) { [self] in let ids = table.selectedRowIndexes.map { shown[$0].id }; window.sheetParent?.endSheet(window); if !ids.isEmpty { done(ids) } }, cancel = ActionButton(loc("取消")) { [self] in window.sheetParent?.endSheet(window) }
        ok.keyEquivalent = "\r"; cancel.keyEquivalent = "\u{1b}"
        window.contentView!.fill(stack([search, s, row([wide(label(loc("按住 ⌘ 或 ⇧ 可以选多首。"), .callout, .secondaryLabelColor)), cancel, ok])], spacing: 12), NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16))
    }
    func numberOfRows(in t: NSTableView) -> Int { shown.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row r: Int) -> NSView? {
        let title = c?.identifier.rawValue == "title", cell = NSTableCellView(); cell.fill(oneLine(label(title ? shown[r].title : shown[r].composer, .body, title ? .labelColor : .secondaryLabelColor)), NSEdgeInsets(top: 3, left: 2, bottom: 0, right: 2)); return cell
    }
    func controlTextDidChange(_ n: Notification) { let q = search.stringValue; shown = all.filter { q.isEmpty || ($0.title + " " + $0.composer).localizedStandardContains(q) }; table.reloadData() }
}
