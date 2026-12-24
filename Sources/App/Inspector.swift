import AppKit
import ScoreKit
import PracticeKit

/// 右边一栏：整首的信息、选中的音、小节、核对清单。
final class Inspector: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private unowned let doc: ScoreDocument
    private let titleField: ActionField, composerField: ActionField, tempoField: ActionField, bpmField: ActionField
    private let keyPopup: ActionPopup, timePopup: ActionPopup
    private let noteTitle = label("", .title3, bold: true), noteHint = label("", .callout, .secondaryLabelColor)
    private let noteBox = NSStackView(), restBox = NSStackView()
    private var fingers: [ActionButton] = [], lengths: [ActionButton] = [], alters: [ActionButton] = []
    private let dot: ActionButton, tie: ActionButton
    private let barRule = NSBox()
    private let barTitle = label("", .headline), repeatStart: ActionButton, repeatEnd: ActionButton, barBox = NSStackView()
    private let table = NSTableView(), issueTitle = label(loc("核对清单"), .headline), reviewed: ActionButton
    static let keys = Array(-7...7)
    static let times = [(4, 4), (3, 4), (2, 4), (6, 8), (3, 8), (2, 2), (9, 8), (12, 8)]

    init(_ doc: ScoreDocument) {
        self.doc = doc
        titleField = ActionField(placeholder: loc("曲名")) { [weak doc] s in doc?.edit(loc("修改曲名")) { $0.title = s; return nil } }
        composerField = ActionField(placeholder: loc("作者")) { [weak doc] s in doc?.edit(loc("修改作者")) { $0.composer = s; return nil } }
        tempoField = ActionField(placeholder: loc("如 Allegretto")) { [weak doc] s in doc?.edit(loc("修改速度")) { $0.tempo = (s, $0.tempo.bpm); return nil } }
        bpmField = ActionField(placeholder: "90") { [weak doc] s in doc?.edit(loc("修改速度")) { $0.tempo = ($0.tempo.words, Int(s).map { min(max($0, 20), 300) }); return nil } }
        let names = ["C♭", "G♭", "D♭", "A♭", "E♭", "B♭", "F", "C", "G", "D", "A", "E", "B", "F♯", "C♯"]
        keyPopup = ActionPopup(zip(names, Self.keys).map { loc("\($0) 大调") + ($1 == 0 ? "" : loc("（\(abs($1))\($1 > 0 ? "♯" : "♭")）")) }) { [weak doc] i in doc?.edit(loc("修改调号")) { $0.setKey(Self.keys[i]); return nil } }
        timePopup = ActionPopup(Self.times.map { "\($0.0)/\($0.1)" }) { [weak doc] i in doc?.edit(loc("修改拍号")) { $0.setTime(Self.times[i].0, Self.times[i].1); return nil } }
        dot = ActionButton(loc("附点"), tip: loc("附点（.）")) { [weak doc] in doc?.toggleDot() }
        tie = ActionButton(loc("延音线"), tip: loc("和后面同一个音连起来（T）")) { [weak doc] in doc?.change(loc("延音线")) { s, id in s.toggleTie(id); return nil } }
        repeatStart = ActionButton(loc("反复开始")) { [weak doc] in doc?.toggleRepeat(start: true) }
        repeatEnd = ActionButton(loc("反复结束")) { [weak doc] in doc?.toggleRepeat(start: false) }
        reviewed = ActionButton(loc("全部核对完")) { [weak doc] in guard let doc else { return }; doc.setReviewed(!doc.package.pages.allSatisfy(\.reviewed)) }
        super.init(frame: .zero)
        for b in [dot, tie, repeatStart, repeatEnd] { b.setButtonType(.pushOnPushOff) }
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        func line(_ name: String, _ views: NSView...) -> NSStackView {
            let l = label(name, .callout, .secondaryLabelColor)
            l.widthAnchor.constraint(equalToConstant: 36).isActive = true
            return row([l] + views)
        }
        bpmField.widthAnchor.constraint(equalToConstant: 52).isActive = true
        bpmField.toolTip = loc("每分钟多少个四分音符")
        let info = column([line(loc("曲名"), titleField), line(loc("作者"), composerField), line(loc("速度"), tempoField, bpmField), line(loc("调号"), keyPopup), line(loc("拍号"), timePopup)], spacing: 6)
        for v in info.arrangedSubviews { v.widthAnchor.constraint(equalTo: info.widthAnchor).isActive = true }

        for i in 1...5 { fingers.append(ActionButton("\(i)", tip: loc("\(i) 指（按数字键 \(i)）")) { [weak doc] in doc?.toggleFinger(i) }) }
        for (i, l) in Score.lengths.enumerated() { lengths.append(ActionButton(tr(l.name)) { [weak doc] in doc?.change(loc("修改时值")) { s, id in s.setLength(id, type: Score.lengths[i].type, dots: s.note(id)?.dots ?? 0); return nil } }) }
        for (a, name) in [(-1, "♭"), (0, "♮"), (1, "♯")] { alters.append(ActionButton(name, tip: loc("⌥↑ 升半音，⌥↓ 降半音")) { [weak doc] in doc?.setAlter(a) }) }
        for b in fingers + lengths + alters { b.setButtonType(.pushOnPushOff) }
        let up = ActionButton("", symbol: "arrow.up", tip: loc("高一级（↑）")) { [weak doc] in doc?.move(1) }, down = ActionButton("", symbol: "arrow.down", tip: loc("低一级（↓）")) { [weak doc] in doc?.move(-1) }
        noteBox.orientation = .vertical; noteBox.alignment = .leading; noteBox.spacing = 8
        for v in [line(loc("指法"), row(fingers, spacing: 4)), line(loc("音高"), row([down, up] + alters, spacing: 4)), line(loc("时值"), column([row(Array(lengths[0..<3]), spacing: 4), row(Array(lengths[3...]), spacing: 4), row([dot, tie], spacing: 4)], spacing: 4)),
                  line(loc("增删"), column([
                      row([ActionButton(loc("加和弦音"), tip: loc("在同一时刻加一个高三度的音")) { [weak doc] in doc?.change(loc("加和弦音")) { s, id in s.addToChord(id) } },
                           ActionButton(loc("后面插入"), tip: loc("在后面补一个同样长的音（回车）")) { [weak doc] in doc?.change(loc("插入音符")) { s, id in s.insertAfter(id) } }], spacing: 4),
                      ActionButton(loc("删除"), symbol: "trash", tip: loc("删除（⌫）；单独的音会变成休止符")) { [weak doc] in doc?.deleteNote() }], spacing: 4))] { noteBox.addArrangedSubview(v) }
        restBox.orientation = .horizontal; restBox.spacing = 6
        restBox.addArrangedSubview(ActionButton(loc("改成音符"), tip: loc("回车")) { [weak doc] in doc?.change(loc("改成音符")) { s, id in s.fill(id); return id } })
        restBox.addArrangedSubview(ActionButton(loc("删除休止符"), symbol: "trash") { [weak doc] in doc?.deleteNote() })

        barBox.orientation = .vertical; barBox.alignment = .leading; barBox.spacing = 6
        for v in [barTitle, row([repeatStart, repeatEnd], spacing: 4),
                  row([ActionButton(loc("后面加小节")) { [weak doc] in doc?.insertMeasure() }, ActionButton(loc("删除小节")) { [weak doc] in doc?.deleteMeasure() }], spacing: 4)] as [NSView] { barBox.addArrangedSubview(v) }

        let c = NSTableColumn(identifier: .init("text")); c.resizingMask = .autoresizingMask
        table.addTableColumn(c); table.headerView = nil; table.dataSource = self; table.delegate = self; table.usesAutomaticRowHeights = true
        table.backgroundColor = .clear; table.style = .inset; table.target = self; table.action = #selector(clicked)
        let menu = NSMenu(); menu.addItem(withTitle: loc("没问题，从清单去掉"), action: #selector(dismissIssue), keyEquivalent: "").target = self
        table.menu = menu
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true

        func rule() -> NSBox { let b = NSBox(); b.boxType = .separator; return b }
        barRule.boxType = .separator
        let head = row([issueTitle, NSView(), reviewed])
        let all = column([info, rule(), noteTitle, noteHint, noteBox, restBox, barRule, barBox, rule(), head, scroll], spacing: 10)
        fill(all, NSEdgeInsets(top: 12, left: 14, bottom: 10, right: 14))
        for v in all.arrangedSubviews where v is NSBox || v === info || v === scroll || v === head || v === noteHint { v.widthAnchor.constraint(equalTo: all.widthAnchor).isActive = true }
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        refresh()
    }

    func refresh() {
        let score = doc.score
        titleField.show(score?.title ?? ""); composerField.show(score?.composer ?? "")
        let t = score?.tempo; tempoField.show(t?.words ?? ""); bpmField.show(t?.bpm.map(String.init) ?? "")
        for f in [titleField, composerField, tempoField, bpmField] { f.isEnabled = score != nil }
        keyPopup.isEnabled = score != nil; timePopup.isEnabled = score != nil
        if let m = score?.measures.first {
            keyPopup.selectItem(at: m.fifths + 7)
            if let i = Self.times.firstIndex(where: { $0 == (m.beats, m.beatType) }) { timePopup.selectItem(at: i) } else { timePopup.select(nil) }
        }
        let n = doc.selection.flatMap { score?.note($0) }
        noteTitle.stringValue = n.map { "\($0.staff == 1 ? loc("右手") : loc("左手")) \($0.pitch?.name ?? loc("休止符"))" } ?? loc("没有选中音符")
        noteHint.stringValue = n == nil ? (score == nil ? loc("识别完成后，在这里修改") : loc("点曲谱或照片上的音符。←→ 换音，↑↓ 改音高，1–5 标指法，空格试听")) : ""
        noteHint.isHidden = n != nil
        noteBox.isHidden = n?.pitch == nil; restBox.isHidden = n == nil || n?.pitch != nil
        for (i, b) in fingers.enumerated() { b.state = n?.finger == i + 1 ? .on : .off }
        for (i, b) in lengths.enumerated() { b.state = n?.type == Score.lengths[i].type ? .on : .off }
        for (i, b) in alters.enumerated() { b.state = n?.pitch?.alter == i - 1 ? .on : .off }
        dot.state = (n?.dots ?? 0) > 0 ? .on : .off; tie.state = n?.tiedToNext == true ? .on : .off
        let i = doc.measure.flatMap { score?.measures.indices.contains($0) == true ? $0 : nil }
        barBox.isHidden = i == nil; barRule.isHidden = i == nil
        if let i, let m = score?.measures[i] { barTitle.stringValue = loc("第 \(m.number) 小节"); repeatStart.state = m.repeatStart ? .on : .off; repeatEnd.state = m.repeatEnd ? .on : .off }
        refreshIssues()
    }

    func refreshIssues() {
        issueTitle.stringValue = doc.score == nil ? loc("核对清单") : doc.issues.isEmpty ? loc("没有可疑的地方") : loc("核对清单（\(doc.issues.count)）")
        let done = !doc.package.pages.isEmpty && doc.package.pages.allSatisfy(\.reviewed)
        reviewed.isHidden = doc.package.pages.isEmpty || doc.score == nil
        reviewed.title = done ? loc("已核对 ✓") : loc("全部核对完")
        table.reloadData()
        if let i = doc.issues.firstIndex(where: { $0.note != nil ? $0.note == doc.selection : $0.spot != nil && $0.spot == doc.focused }) { table.selectRowIndexes([i], byExtendingSelection: false); table.scrollRowToVisible(i) }
    }

    func numberOfRows(in t: NSTableView) -> Int { doc.issues.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row r: Int) -> NSView? {
        let issue = doc.issues[r], cell = NSTableCellView(), l = label(tr(issue.text), .callout)
        let i = NSImageView(image: NSImage(systemSymbolName: issue.kind == .length ? "exclamationmark.triangle.fill" : "questionmark.circle", accessibilityDescription: nil)!)
        i.contentTintColor = issue.kind == .length ? .systemRed : .systemOrange
        i.setContentHuggingPriority(.required, for: .horizontal)
        cell.fill(row([i, l], spacing: 6), NSEdgeInsets(top: 4, left: 2, bottom: 4, right: 2))
        return cell
    }
    @objc private func clicked() { if doc.issues.indices.contains(table.clickedRow) { doc.show(doc.issues[table.clickedRow]) } }
    @objc private func dismissIssue() { if doc.issues.indices.contains(table.clickedRow) { doc.dismiss(doc.issues[table.clickedRow]) } }
}

/// 界面和快捷键共用的修改动作。
extension ScoreDocument {
    func change(_ name: String, _ f: (Score, String) -> String?) {
        guard let id = selection else { NSSound.beep(); return }
        edit(name) { f($0, id) }
    }
    func hear() { if let p = selection.flatMap({ score?.note($0)?.pitch }) { player.tap(p.midi) } }
    func move(_ steps: Int) { change(loc("移动音符")) { s, id in s.move(id, by: steps); return nil }; hear() }
    func setAlter(_ a: Int) { change(loc("升降号")) { s, id in s.setAlter(id, a); return nil }; hear() }
    func toggleFinger(_ f: Int?) { change(loc("修改指法")) { s, id in s.setFinger(id, s.note(id)?.finger == f ? nil : f); return nil } }
    func toggleDot() { change(loc("附点")) { s, id in if let n = s.note(id) { s.setLength(id, type: n.type.isEmpty ? "quarter" : n.type, dots: n.dots > 0 ? 0 : 1) }; return nil } }
    func shiftLength(_ by: Int) {
        change(loc("修改时值")) { s, id in
            guard let n = s.note(id), let i = Score.lengths.firstIndex(where: { $0.type == n.type }), Score.lengths.indices.contains(i + by) else { return nil }
            s.setLength(id, type: Score.lengths[i + by].type, dots: n.dots); return nil
        }
    }
    func deleteNote() {
        guard let id = selection, let score, let i = score.index(of: id) else { NSSound.beep(); return }
        // 删掉后选中前一个，方便接着改
        let before = i > 0 ? score.notes[i - 1].id : nil
        change(loc("删除")) { s, id in s.delete(id); return s.note(id) == nil ? before : id }
    }
    func toggleRepeat(start: Bool) {
        guard let i = measure else { return }
        edit(loc("反复记号")) { s in s.setRepeat(i, start: start, on: start ? !s.measures[i].repeatStart : !s.measures[i].repeatEnd); return nil }
    }
    func insertMeasure() { guard let i = measure else { return }; edit(loc("添加小节")) { $0.insertMeasure(after: i); return nil } }
    func deleteMeasure() { guard let i = measure else { return }; edit(loc("删除小节")) { $0.deleteMeasure(i); return nil } }
}
