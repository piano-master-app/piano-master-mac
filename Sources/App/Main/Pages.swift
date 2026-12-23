import AppKit
import PracticeKit
import SyncKit

/// 一行曲目卡片：标题和说明。
@MainActor
private func pieceCard(_ id: String, _ title: String, _ note: String) -> NSView {
    let text = column([oneLine(label(title, .body, bold: true)), oneLine(label(note, .callout, .secondaryLabelColor))], spacing: 2)
    return CardView(row([symbol("music.note", 18, Palette.right), text], spacing: 10), name: title) { MainWindowController.shared.open(piece: id) }
}

// MARK: 今天

@MainActor
final class TodayPage: ScrollPage, MainPage {
    init() { super.init() }
    required init?(coder: NSCoder) { fatalError() }

    func reload() {
        let s = Store.shared, content = Library.content
        s.ensurePlan()
        let plan = s.plan, todo = plan?.items.first { !plan!.done.contains($0.key) }, minutes = s.minutes(on: Date()), goal = s.dailyGoal, done = s.doneLessons
        // 计划做完但还没到目标时间，接着给下一课；到了再推荐去曲库随意弹
        let more = plan != nil && todo == nil && minutes < goal ? DailyPlan.nextLessons(level: s.level, done: done, lessons: content.units).first : nil
        clear()
        let hour = Calendar.current.component(.hour, from: Date())
        add(label((5...10).contains(hour) ? "早上好" : (11...12).contains(hour) ? "中午好" : (13...17).contains(hour) ? "下午好" : "晚上好", .largeTitle, bold: true))

        // 今天的计划
        let left = plan?.items.filter { !plan!.done.contains($0.key) }.reduce(0) { $0 + $1.minutes } ?? 0
        let note = more.map { "还有时间的话，接着学：\($0.title)" } ?? (todo == nil ? "想多弹一会儿，可以挑首喜欢的曲子" : "大约 \(left) 分钟")
        let go = primary(more != nil ? "接着学" : todo == nil ? "去曲库" : plan!.done.isEmpty ? "开始" : "继续", symbol: "play.fill") {
            if let todo { Practice.start(todo) } else if let more { Practice.lesson(more.id) } else { MainWindowController.shared.show(.library) }
        }
        let head = row([column([label(plan != nil && todo == nil ? "今天练完了" : "今天练这些", .title1, bold: true), label(note, .body, .secondaryLabelColor)], spacing: 3), spacer(), go])
        let icons: [PlanItem.Kind: String] = [.warmup: "figure.cooldown", .review: "arrow.counterclockwise", .lesson: "graduationcap", .piece: "music.note", .reading: "eye"]
        let items = (plan?.items ?? []).map { i -> NSView in
            let ok = plan!.done.contains(i.key)
            let line = row([symbol(ok ? "checkmark.circle.fill" : icons[i.kind] ?? "music.note", 17, ok ? Palette.ok : Palette.amber, ok ? "已完成" : nil),
                            column([oneLine(label(i.title, .body, ok ? .secondaryLabelColor : .labelColor, bold: true)), oneLine(label(i.reason, .callout, .secondaryLabelColor))], spacing: 1), spacer(), label("\(i.minutes) 分钟", .callout, .secondaryLabelColor)], spacing: 12)
            return CardView(line, inset: 10, color: .windowBackgroundColor, border: i.key == todo?.key ? .controlAccentColor : nil, name: i.title) { Practice.start(i) }
        }
        let planCard = wide(CardView(wide(stack([head] + items, spacing: 8)), inset: 18))

        // 今天练了多久
        let ring = RingView(Double(minutes) / Double(goal), "\(minutes)", "目标 \(goal) 分钟"), streak = s.streak
        ring.widthAnchor.constraint(equalToConstant: 136).isActive = true; ring.heightAnchor.constraint(equalToConstant: 136).isActive = true
        let time = NSStackView(views: [ring, row([symbol("flame.fill", 16, streak > 0 ? Palette.left : .tertiaryLabelColor), label(streak > 0 ? "连续 \(streak) 天" : "今天是第一天", .body, bold: true), symbol("chevron.right", 11, .secondaryLabelColor)], spacing: 6)])
        time.orientation = .vertical; time.spacing = 14
        let timeCard = CardView(time, inset: 20, name: "练习记录，今天 \(minutes) 分钟") { MainWindowController.shared.show(.records) }
        timeCard.widthAnchor.constraint(equalToConstant: 220).isActive = true
        let top = row([planCard, timeCard], spacing: 16); top.alignment = .top
        add(top)

        // 曲子
        let recent = s.progress.pieces.filter { $0.value.lastPlayedAt > 0 }.sorted { $0.value.lastPlayedAt > $1.value.lastPlayedAt }.compactMap { id, p in Library.title(id).map { (id, $0, p) } }.prefix(4)
        if !recent.isEmpty {
            add(label("最近在弹", .title2, bold: true))
            add(FlowView(recent.map { id, t, p in pieceCard(id, t, !p.nextStage.isEmpty ? "下一步：\(p.nextStage)" : p.learnedAll ? "已学会" : p.bestPercent > 0 ? "最好 \(p.bestPercent)%" : "接着弹") }, gap: 12, minItemWidth: 230))
        }
        let finished = Set(s.progress.pieces.filter { $0.value.learnedAll || $0.value.bestPercent >= 90 }.keys).union(recent.map(\.0))
        let suggested = content.recommended(lessons: done, finished: finished, level: s.level).suffix(4).reversed()
        if !suggested.isEmpty {
            add(label("适合你现在弹的", .title2, bold: true))
            add(FlowView(suggested.map { pieceCard($0.id, $0.title, "\($0.composer) · \(difficultyWord(Library.difficulty($0)))") }, gap: 12, minItemWidth: 230))
        }

        // 学习路线
        add(label("学习路线", .title2, bold: true))
        let current = content.units.firstIndex { u in u.lessons.contains { !done.contains($0.id) } }
        add(FlowView(content.units.enumerated().map { i, u in
            let n = u.lessons.filter { done.contains($0.id) }.count, all = n == u.lessons.count
            let mark = all ? symbol("checkmark.circle.fill", 22, Palette.ok, "已学完") : symbol("\(i + 1).circle.fill", 22, i == current ? Palette.amber : .tertiaryLabelColor)
            return CardView(row([mark, column([oneLine(label(u.title, .body, bold: true)), label("\(n) / \(u.lessons.count) 课", .callout, .secondaryLabelColor)], spacing: 1)], spacing: 10), border: i == current ? Palette.amber : nil, name: u.title) { MainWindowController.shared.show(.lessons) }
        }, gap: 10, minItemWidth: 190))
    }
}

/// 圆环：今天练了几分钟。
final class RingView: NSView {
    private let value: Double, text: String, note: String
    init(_ v: Double, _ t: String, _ n: String) { value = v; text = t; note = n; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ d: NSRect) {
        let c = CGPoint(x: bounds.midX, y: bounds.midY), r = min(bounds.width, bounds.height) / 2 - 7
        func arc(_ to: Double, _ color: NSColor) { let p = NSBezierPath(); p.appendArc(withCenter: c, radius: r, startAngle: 90, endAngle: 90 - 360 * to, clockwise: true); p.lineWidth = 11; p.lineCapStyle = .round; color.setStroke(); p.stroke() }
        arc(0.9999, .quaternaryLabelColor)
        if value > 0 { arc(min(value, 0.9999), value >= 1 ? Palette.ok : Palette.amber) }
        write(text, at: CGPoint(x: c.x, y: c.y + 8), 34, .labelColor, weight: .bold); write(note, at: CGPoint(x: c.x, y: c.y - 20), 11, .secondaryLabelColor)
    }
}

// MARK: 课程

@MainActor
final class LessonsPage: ScrollPage, MainPage {
    init() { super.init() }
    required init?(coder: NSCoder) { fatalError() }
    func reload() {
        let s = Store.shared, content = Library.content, done = s.doneLessons, all = content.allLessons
        clear()
        // 有基础的人从自己的起点往后学，前面的课随时可以回来看
        let from = all.firstIndex { $0.id == s.level.firstLesson } ?? 0
        let next = (all[from...].first { !done.contains($0.id) } ?? all.first { !done.contains($0.id) })?.id
        add(column([label("入门课程", .largeTitle, bold: true), label("学会 \(s.learnedLessons.count) / \(all.count) 课。已经会的可以点右边的圆圈跳过。", .body, .secondaryLabelColor)], spacing: 4))
        for (i, u) in content.units.enumerated() {
            add(label("\(i + 1). \(u.title)", .title2, bold: true))
            add(FlowView(u.lessons.map { l in
                let ok = done.contains(l.id), now = l.id == next
                let mark = ActionButton("", symbol: ok ? "checkmark.circle.fill" : "circle", tip: ok ? "取消已会" : "标为已会") { s.skipLesson(l.id, !ok) }
                mark.isBordered = false; mark.contentTintColor = ok ? Palette.ok : .tertiaryLabelColor
                let text = column([oneLine(label(l.title, .body, bold: true)), oneLine(label(l.goal, .callout, .secondaryLabelColor))], spacing: 2)
                return CardView(row([symbol(now ? "play.circle.fill" : "graduationcap", 20, now ? Palette.amber : ok ? Palette.ok : .tertiaryLabelColor), text, spacer(), mark], spacing: 12), border: now ? Palette.amber : nil, name: l.title) { Practice.lesson(l.id) }
            }, gap: 12, minItemWidth: 290))
        }
    }
}

// MARK: 识谱练习

@MainActor
final class ReadingPage: ScrollPage, MainPage {
    init() {
        super.init()
        add(column([label("识谱练习", .largeTitle, bold: true), label("看五线谱上的音，按下对应的琴键。每组 20 个。", .body, .secondaryLabelColor)], spacing: 4))
        add(FlowView(ReadingView.groups.map { g in
            CardView(column([label(g.name, .title3, bold: true), label(g.note, .body, .secondaryLabelColor)], spacing: 4), inset: 18, name: g.name) { PlayerWindowController.shared.show(ReadingView(g)) }
        }, gap: 12, minItemWidth: 270))
    }
    required init?(coder: NSCoder) { fatalError() }
    func reload() {}
}

// MARK: 自由弹奏

/// 随便弹：显示按下的音和和弦名。
@MainActor
final class FreePlayPage: NSView, MainPage {
    private var input: KeyInput?
    private let name = NSTextField(labelWithString: ""), notes = label(" ", .title2, .secondaryLabelColor), high = StaffView([], treble: true, chord: true), low = StaffView([], treble: false, chord: true)
    private var board: KeyboardView?, monitor: Any?
    private let computer = ComputerKeys(), bottom = NSView()

    init() {
        super.init(frame: .zero)
        name.font = .systemFont(ofSize: 48, weight: .bold); name.alignment = .center
        let left = NSStackView(views: [name, notes]); left.orientation = .vertical; left.spacing = 8
        left.widthAnchor.constraint(equalToConstant: 340).isActive = true
        let staves = column([high, low], spacing: 0)
        for v in [high, low] { v.widthAnchor.constraint(equalToConstant: 320).isActive = true; v.heightAnchor.constraint(equalToConstant: 150).isActive = true }
        let line = row([left, staves], spacing: 40), top = NSView(); line.translatesAutoresizingMaskIntoConstraints = false; top.addSubview(line)
        let help = label(ComputerKeys.help, .callout, .tertiaryLabelColor); help.translatesAutoresizingMaskIntoConstraints = false; top.addSubview(help)
        NSLayoutConstraint.activate([line.centerXAnchor.constraint(equalTo: top.centerXAnchor), line.centerYAnchor.constraint(equalTo: top.centerYAnchor), help.centerXAnchor.constraint(equalTo: top.centerXAnchor), help.bottomAnchor.constraint(equalTo: top.bottomAnchor, constant: -10)])
        fill(stack([top, bottom])); top.setContentHuggingPriority(.init(1), for: .vertical)
        bottom.heightAnchor.constraint(equalToConstant: 180).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    /// 离开这一页就不再接收按键。
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { input?.close(); input = nil; monitor.map(NSEvent.removeMonitor); monitor = nil; computer.releaseAll(); return }
        guard input == nil else { return }
        let i = KeyInput(); input = i
        bottom.subviews.forEach { $0.removeFromSuperview() }
        let k = keyboard(KeyLayout(36...96), i.keys, height: 180, down: { i.touchDown($0) }, up: { i.touchUp($0) }); board = k
        bottom.fill(k)
        i.keys.onChange = { [weak self] in self?.changed() }
        computer.onDown = { i.touchDown($0) }; computer.onUp = { i.touchUp($0) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] e in
            guard let self, e.window === self.window, !(self.window?.firstResponder is NSText), self.computer.handle(e) else { return e }
            return nil
        }
        changed()
    }
    func reload() {}

    private func changed() {
        board?.needsDisplay = true
        guard let input else { return }
        let down = (21...108).filter { input.keys[$0] != .none }, chord = ChordNames.of(down), names = down.map(ChordNames.pitchName).joined(separator: " ")
        name.stringValue = chord ?? (down.isEmpty ? "弹几个音试试" : names)
        name.font = .systemFont(ofSize: down.isEmpty ? 26 : 48, weight: .bold); name.textColor = down.isEmpty ? .secondaryLabelColor : .labelColor
        notes.stringValue = chord == nil ? " " : names
        high.midis = down.filter { $0 >= 60 }; low.midis = down.filter { $0 < 60 }
    }
}

// MARK: 曲目主页

/// 一首曲子的主页：分几段、学到哪了、下一步是什么。
@MainActor
final class PiecePage: ScrollPage, MainPage {
    private let id: String
    private var piece: Piece?
    init(_ id: String) {
        self.id = id
        super.init()
        let p = NSProgressIndicator(); p.style = .spinning; p.controlSize = .small; p.startAnimation(nil); add(p, wide: false)
        Task { do { piece = try await Library.load(id); reload() } catch { clear(); add(label(error.localizedDescription, .title3, .systemRed)) } }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// 按学过的课，估计现在弹到几级难度不吃力。
    private var comfortable: Int {
        let s = Store.shared, n = s.doneLessons.count + (s.level == .zero ? 0 : s.level == .some ? 7 : 16)
        return n < 8 ? 2 : n < 16 ? 3 : n < 23 ? 4 : 6
    }

    func reload() {
        guard let p = piece else { return }
        let mine = Store.shared.progress.pieces[id], best = mine?.stages ?? [:], done = Set(best.keys), next = p.path.next(done)
        clear()
        let facts = [p.composer.components(separatedBy: "\n")[0], difficultyWord(p.difficulty), "\(p.sheet.measures.count) 小节", clockText(p.timeline.durationMs)].filter { !$0.isEmpty }.joined(separator: " · ")
        add(row([column([label(p.title, .largeTitle, bold: true), label(facts, .body, .secondaryLabelColor)], spacing: 4), spacer(), ActionButton("自由练习", symbol: "slider.horizontal.3") { PlayerWindowController.shared.show(FreePracticeView(p)) }]))

        var words: [NSView] = [label(done.isEmpty ? "一段一段学会它" : next == nil ? "已经学会了" : "接着学", .callout, .secondaryLabelColor), label(next.map(p.path.name) ?? "可以换原速以上，或者换一首", .title1, bold: true)]
        if done.isEmpty, p.difficulty > comfortable { words.append(label("对现在的你偏难。先学推荐的曲子会更轻松；想挑战它，就一段一段、单手慢慢来。", .callout, Palette.left)) }
        let bar = BarView(p.path.progress(done), Palette.amber); words.append(bar)
        let text = wide(stack(words, spacing: 6))
        add(CardView(row([text, primary(done.isEmpty ? "开始学" : next == nil ? "再弹一遍" : "继续", symbol: "play.fill") {
            if let next, let v = StageView(p, next.id) { PlayerWindowController.shared.show(v) } else { PlayerWindowController.shared.show(FreePracticeView(p)) }
        }], spacing: 24), inset: 20))

        func buttons(_ stages: [Stage]) -> NSView {
            FlowView(stages.map { s in
                let ok = done.contains(s.id), now = s.id == next?.id
                let b = ActionButton(s.title + (ok && s.passPercent > 0 ? "  \(best[s.id] ?? 0)%" : ""), symbol: ok ? "checkmark" : nil, tip: s.kind.tip) { if let v = StageView(p, s.id) { PlayerWindowController.shared.show(v) } }
                b.controlSize = .large; if ok { b.contentTintColor = Palette.ok }; if now { b.bezelColor = .controlAccentColor }
                return b
            }, gap: 8)
        }
        for s in p.path.sections {
            let a = p.sheet.measures[s.measures.lowerBound].number, b = p.sheet.measures[s.measures.upperBound].number
            let title = row([label("第 \(s.index + 1) 段", .title3, bold: true), label(a == b ? "第 \(a) 小节" : "第 \(a)–\(b) 小节", .body, .secondaryLabelColor)])
            add(CardView(stack([title, s.sameAs.map { label("和第 \($0 + 1) 段一模一样，不用再学", .body, .secondaryLabelColor) } ?? buttons(s.stages)], spacing: 10), inset: 16))
        }
        add(CardView(stack([label("连起来弹整首", .title3, bold: true), buttons(p.path.whole)], spacing: 10), inset: 16))
    }
}

// MARK: 练习记录

@MainActor
final class RecordsPage: ScrollPage, MainPage {
    init() { super.init() }
    required init?(coder: NSCoder) { fatalError() }

    func reload() {
        let s = Store.shared, p = s.progress, total = s.totalMinutes, learnedPieces = p.pieces.filter { $0.value.learnedAll }.count, learned = s.learnedLessons, all = Library.content.allLessons
        clear()
        add(label("练习记录", .largeTitle, bold: true))
        func tile(_ v: String, _ n: String) -> NSView { CardView(column([label(v, .title1, bold: true), label(n, .body, .secondaryLabelColor)], spacing: 4), inset: 16) }
        add(FlowView([tile("\(s.streak) 天", "连续练习"), tile(total >= 60 ? "\(total / 60) 小时 \(total % 60) 分" : "\(total) 分钟", "累计练习"), tile("\(learned.count) / \(all.count)", "学会的课"), tile("\(learnedPieces) 首", "完整学会的曲子")], gap: 12, minItemWidth: 190))
        let bars = DailyBars(), weeks = WeeksView()
        bars.heightAnchor.constraint(equalToConstant: 210).isActive = true
        weeks.heightAnchor.constraint(equalToConstant: 210).isActive = true; weeks.widthAnchor.constraint(equalToConstant: 280).isActive = true
        let charts = row([wide(CardView(wide(stack([label("最近 14 天", .title3, bold: true), bars], spacing: 8)), inset: 16)), CardView(stack([label("最近 5 周", .title3, bold: true), weeks], spacing: 8), inset: 16)], spacing: 14)
        add(charts)

        // 最长连续天数
        var best = 0, run = 0, last: Date?
        for d in p.days.filter({ $0.value.values.reduce(0, +) > 0 }).keys.sorted().compactMap({ Store.dayFormat.date(from: $0) }) {
            run = last.map { Calendar.current.dateComponents([.day], from: $0, to: d).day == 1 } == true ? run + 1 : 1; best = max(best, run); last = d
        }
        let marks: [(String, Bool)] = [
            ("弹响第一段旋律", learned.contains("start-1")), ("学会看五线谱", learned.contains("staff-2")), ("第一次双手合奏", learned.contains("both-1")), ("完整学会一首曲子", learnedPieces >= 1), ("学会五首曲子", learnedPieces >= 5),
            ("连续练习 3 天", best >= 3), ("连续练习 7 天", best >= 7), ("连续练习 30 天", best >= 30), ("累计练习 1 小时", total >= 60), ("累计练习 10 小时", total >= 600),
            ("有一首弹到满分", p.pieces.contains { $0.value.bestPercent >= 100 && $0.value.bestSpeed >= 1 }), ("学完全部课程", all.allSatisfy { learned.contains($0.id) }),
        ]
        let chips = FlowView(marks.map { t, ok in CardView(row([symbol("trophy.fill", 14, ok ? Palette.amber : .tertiaryLabelColor, ok ? "已达成" : "未达成"), label(t, .body, ok ? .labelColor : .secondaryLabelColor, bold: ok)], spacing: 8), inset: 9, color: .windowBackgroundColor) }, gap: 10)
        add(CardView(stack([label("里程碑", .title3, bold: true), chips], spacing: 12), inset: 16))
    }
}

/// 每天练习分钟数；鼠标移到柱子上看具体数值，虚线是每日目标。
@MainActor
final class DailyBars: NSView {
    private let days = (0..<14).map { Calendar.current.date(byAdding: .day, value: $0 - 13, to: Date())! }
    private let minutes: [Int], goal = Store.shared.dailyGoal
    private var picked = 13 { didSet { needsDisplay = true } }
    init() {
        minutes = days.map { Store.shared.minutes(on: $0) }
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        setAccessibilityElement(true); setAccessibilityLabel("最近 14 天每天练习分钟数：" + zip(days, minutes).map { "\(Self.name($0))\($1)" }.joined(separator: "，"))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    static func name(_ d: Date) -> String { let c = Calendar.current.dateComponents([.month, .day], from: d); return "\(c.month!) 月 \(c.day!) 日" }
    override func mouseMoved(with e: NSEvent) { picked = min(max(Int(convert(e.locationInWindow, from: nil).x / bounds.width * 14), 0), 13) }
    override func mouseExited(with e: NSEvent) { picked = 13 }

    override func draw(_ d: NSRect) {
        write("\(Self.name(days[picked]))　\(minutes[picked]) 分钟", at: CGPoint(x: 0, y: 9), 13, .labelColor, centered: false)
        let area = NSRect(x: 0, y: 26, width: bounds.width, height: bounds.height - 48), top = max(Double(goal) * 1.25, Double(minutes.max()!) * 1.1, 10), slot = area.width / 14, w = min(slot * 0.55, 22)
        NSColor.separatorColor.setFill(); NSRect(x: 0, y: area.maxY, width: area.width, height: 1).fill()
        for (i, m) in minutes.enumerated() {
            if m > 0 {
                let h = Double(m) / top * area.height, r = min(4, h), b = NSRect(x: slot * CGFloat(i) + (slot - w) / 2, y: area.maxY - h, width: w, height: h)
                Palette.right.withAlphaComponent(i == picked ? 1 : 0.55).setFill()
                // 只有顶端是圆角，底端贴着基线
                let p = NSBezierPath(); p.move(to: CGPoint(x: b.minX, y: b.maxY)); p.line(to: CGPoint(x: b.minX, y: b.minY + r)); p.appendArc(withCenter: CGPoint(x: b.minX + r, y: b.minY + r), radius: r, startAngle: 180, endAngle: 270)
                p.appendArc(withCenter: CGPoint(x: b.maxX - r, y: b.minY + r), radius: r, startAngle: 270, endAngle: 360); p.line(to: CGPoint(x: b.maxX, y: b.maxY)); p.close(); p.fill()
            }
            if i % 3 == 1 { write("\(Calendar.current.component(.day, from: days[i]))日", at: CGPoint(x: slot * (CGFloat(i) + 0.5), y: area.maxY + 12), 11, .secondaryLabelColor) }
        }
        let y = area.maxY - Double(goal) / top * area.height, line = NSBezierPath(); line.move(to: CGPoint(x: 0, y: y)); line.line(to: CGPoint(x: area.width, y: y)); line.setLineDash([5, 5], count: 2, phase: 0)
        NSColor.secondaryLabelColor.setStroke(); line.stroke(); write("目标 \(goal) 分钟", at: CGPoint(x: 0, y: y - 9), 11, .secondaryLabelColor, centered: false)
    }
}

/// 日历：颜色越深练得越久，今天有字。
@MainActor
final class WeeksView: NSView {
    private let monday: Date, goal = Store.shared.dailyGoal
    private var picked: Int? { didSet { needsDisplay = true } }
    init() {
        let c = Calendar.current, weekday = (c.component(.weekday, from: Date()) + 5) % 7
        monday = c.date(byAdding: .day, value: -weekday - 28, to: c.startOfDay(for: Date()))!
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    private func cell(_ i: Int) -> NSRect { NSRect(x: CGFloat(i % 7) * 39, y: 46 + CGFloat(i / 7) * 32, width: 35, height: 28) }
    private func date(_ i: Int) -> Date { Calendar.current.date(byAdding: .day, value: i, to: monday)! }
    override func mouseMoved(with e: NSEvent) { let p = convert(e.locationInWindow, from: nil); picked = (0..<35).first { cell($0).contains(p) && date($0) <= Date() } }
    override func mouseExited(with e: NSEvent) { picked = nil }
    override func draw(_ d: NSRect) {
        write(picked.map { "\(DailyBars.name(date($0)))　\(Store.shared.minutes(on: date($0))) 分钟" } ?? "颜色越深，练得越久", at: CGPoint(x: 0, y: 9), 13, picked == nil ? .secondaryLabelColor : .labelColor, centered: false)
        for (i, t) in ["一", "二", "三", "四", "五", "六", "日"].enumerated() { write(t, at: CGPoint(x: cell(i).midX, y: 34), 11, .secondaryLabelColor) }
        for i in 0..<35 {
            let day = date(i)
            guard day <= Date() else { continue }
            let m = Store.shared.minutes(on: day), t = min(Double(m) / Double(goal), 1)
            (m == 0 ? NSColor.quaternaryLabelColor : Palette.right.withAlphaComponent(0.3 + 0.7 * t)).setFill()
            NSBezierPath(roundedRect: cell(i), xRadius: 5, yRadius: 5).fill()
            if Calendar.current.isDateInToday(day) { write("今", at: CGPoint(x: cell(i).midX, y: cell(i).midY), 11, t > 0.5 ? .white : .labelColor, weight: .bold) }
        }
    }
}
