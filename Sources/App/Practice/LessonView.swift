import AppKit
import PracticeKit

/// 上一课：讲解、找键、识谱、弹一段，一步一步走完。
@MainActor
final class LessonView: NSView, PlayerPage {
    private let lesson: Lesson, review: Bool, steps: [LessonStep], sheet: (String) throws -> SheetMusic
    private var index: Int
    private let bar = BarView(0), counter = label("", .callout, .secondaryLabelColor), back: ActionButton, content = NSView()
    private let clock = PracticeClock()
    private(set) var step: LessonStepView?, guided: GuidedPlayView?
    var pageTitle: String { review ? loc("复习：\(tr(lesson.title))") : tr(lesson.title) }

    init?(_ id: String, review: Bool) {
        guard let l = Library.lesson(id) else { return nil }
        lesson = l; self.review = review
        // 学到一半时课包被平板更新，也继续用打开时的内容
        let sheet = Library.sheets(for: id); self.sheet = sheet
        steps = review ? l.reviewSteps : l.steps
        // 曲谱用到时才解析，先在后台准备好
        let keys = steps.compactMap { switch $0 { case .play(let p): p.score; case .info(let i): i.score; default: nil } }
        Task.detached(priority: .userInitiated) { for k in Set(keys) { _ = try? sheet(k) } }
        index = review ? 0 : min(Store.shared.progress.lessons[id]?.currentStep ?? 0, steps.count - 1)
        weak var me: LessonView?
        back = ActionButton(loc("上一步"), symbol: "chevron.left") { me?.go(-1) }
        super.init(frame: .zero)
        me = self
        let head = NSView(); head.fill(row([back, bar, counter], spacing: 12), NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 16))
        fill(stack([head, content]))
        content.setContentHuggingPriority(.init(1), for: .vertical)
        clock.start()
        show()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func go(_ by: Int) { index += by; show() }

    private func show() {
        step?.close(); step = nil; guided?.close(); guided = nil
        content.subviews.forEach { $0.removeFromSuperview() }
        back.isHidden = index == 0 || index >= steps.count
        bar.value = Double(index) / Double(steps.count); counter.stringValue = "\(min(index + 1, steps.count)) / \(steps.count)"
        clock.touch()
        guard index < steps.count else { Store.shared.finishLesson(lesson.id, review: review); content.fill(ending()); return }
        if !review { Store.shared.saveStep(lesson.id, index) }
        let next: () -> Void = { [weak self] in self?.go(1) }, touch: () -> Void = { [weak self] in self?.clock.touch() }
        switch steps[index] {
        case .play(let s):
            guard let sheet = try? sheet(s.score) else { content.fill(OverlayView([wrapped(loc("这一步的曲谱读不了")), primary(loc("跳过"), next)])); return }
            // 学识谱的阶段不一直亮键，否则会只看键盘不看谱
            let g = GuidedPlayView(sheet, Timeline.of(sheet), pieceID: nil, title: tr(s.title), text: tr(s.text), mode: s.mode, hands: s.hands, speed: s.speed, anyPitch: s.anyPitch, view: s.view,
                                   hints: s.view == .staff ? .stuck : .always, passPercent: s.passPercent, range: sheet.range(of: s.measures), onRun: { _ in touch() }, onDone: next)
            guided = g; content.fill(g)
        case .info(let s): if let k = s.score, let m = try? sheet(k) { step = ScoreInfoView(s, m, next) } else { step = InfoView(s, next) }
        case .tryKeys(let s): step = TryKeysView(s, next)
        case .findKeys(let s): step = FindKeysView(s, next)
        case .readNotes(let s): step = ReadNotesView(title: tr(s.title), pool: s.pool, count: s.count, hints: s.hints, done: next)
        }
        if let step { step.onTouch = touch; content.fill(step) }
    }

    private func ending() -> NSView {
        let next = Library.next(after: lesson.id)
        var views: [NSView] = [symbol("checkmark.circle.fill", 64, Palette.ok), big(review ? loc("复习完成") : loc("学会了：\(tr(lesson.title))")),
                               wrapped(review ? loc("隔几天会再提醒你复习一次。") : loc("明天会安排一次简短的复习，帮你记牢。"))]
        var buttons: [NSView] = [primary(loc("完成")) { PlayerWindowController.shared.close() }]
        if let next, !review { buttons.insert(ActionButton(loc("接着学：\(tr(next.title))")) { if let v = LessonView(next.id, review: false) { PlayerWindowController.shared.show(v) } }, at: 0) }
        if let p = lesson.piece { buttons.insert(ActionButton(loc("分段细练")) { PlayerWindowController.shared.close(); MainWindowController.shared.open(piece: p) }, at: 0) }
        views.append(row(buttons))
        return OverlayView(views)
    }

    func touchDown(_ m: Int) { clock.touch(); guided?.controller.touchDown(m); step?.input.touchDown(m) }
    func touchUp(_ m: Int) { guided?.controller.touchUp(m); step?.input.touchUp(m) }
    func space() { if let guided { guided.space() } else if index >= steps.count { PlayerWindowController.shared.close() } else { step?.space() } }
    func teardown() { step?.close(); guided?.close(); clock.stop() }
}

/// 不弹曲谱的步骤：上面内容，下面键盘。
@MainActor
class LessonStepView: NSView {
    let input = KeyInput()
    var onTouch: () -> Void = {}
    func space() {}
    func close() { input.close() }
    fileprivate func build(_ top: NSView, _ layout: KeyLayout?, names: Bool = true, labels: [Int: String] = [:]) {
        var views = [top]
        if let layout {
            let k = keyboard(layout, input.keys, names: names && Store.shared.showNoteNames, down: { [input] in input.touchDown($0) }, up: { [input] in input.touchUp($0) })
            k.labels = labels; k.showsFingers = true; views.append(k)
        }
        fill(stack(views))
        top.setContentHuggingPriority(.init(1), for: .vertical)
    }
    fileprivate func centered(_ views: [NSView], spacing: CGFloat = 12) -> NSView {
        let s = NSStackView(views: views), v = NSView(); s.orientation = .vertical; s.alignment = .centerX; s.spacing = spacing; s.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(s)
        NSLayoutConstraint.activate([s.centerXAnchor.constraint(equalTo: v.centerXAnchor), s.centerYAnchor.constraint(equalTo: v.centerYAnchor), s.widthAnchor.constraint(lessThanOrEqualTo: v.widthAnchor, constant: -60), s.topAnchor.constraint(greaterThanOrEqualTo: v.topAnchor, constant: 10)])
        return v
    }
}

private final class TryKeysView: LessonStepView {
    private var pressed: [Int] = []
    private let done: () -> Void, count: Int
    private let dots = NSStackView(), sound = label(" ", .title3, .secondaryLabelColor)
    private var next: ActionButton!
    init(_ s: TryKeysStep, _ done: @escaping () -> Void) {
        self.done = done; count = s.count
        super.init(frame: .zero)
        next = primary(loc("继续"), done); next.isEnabled = false
        for _ in 0..<s.count { dots.addArrangedSubview(symbol("circle.fill", 15, .tertiaryLabelColor)) }
        build(centered([big(tr(s.title)), wrapped(tr(s.text), .labelColor), dots, sound, next, wrapped(ComputerKeys.help, .tertiaryLabelColor, width: 760)], spacing: 16), KeyLayout(36...95), names: false)
        input.onKey = { [weak self] k in self?.press(k); return nil }
    }
    required init?(coder: NSCoder) { fatalError() }
    private func press(_ k: Int) {
        pressed.append(k); onTouch()
        for (i, v) in dots.arrangedSubviews.enumerated() where i < pressed.count { (v as? NSImageView)?.contentTintColor = Palette.ok }
        sound.stringValue = k < 55 ? loc("低沉的声音") : k > 72 ? loc("明亮的声音") : loc("中间的声音")
        next.isEnabled = pressed.count >= count
    }
    override func space() { if pressed.count >= count { done() } }
}

private final class InfoView: LessonStepView {
    private let done: () -> Void
    private var next: ActionButton!, boxes: [NSButton] = []
    init(_ s: InfoStep, _ done: @escaping () -> Void) {
        self.done = done
        super.init(frame: .zero)
        next = primary(s.checks.isEmpty ? loc("继续") : loc("知道了"), done)
        var words: [NSView] = [big(tr(s.title))]
        for t in tr(s.text).components(separatedBy: "\n\n") { let l = label(t, .title2); l.preferredMaxLayoutWidth = 480; words.append(l) }
        for c in s.checks { let b = NSButton(checkboxWithTitle: tr(c), target: self, action: #selector(check)); b.font = .preferredFont(forTextStyle: .title3); boxes.append(b); words.append(b) }
        words.append(next)
        let text = column(words, spacing: 14); text.widthAnchor.constraint(lessThanOrEqualToConstant: 520).isActive = true
        let top = NSView()
        let picture: NSView? = s.picture.map { LessonPictureView($0) } ?? (s.staff.isEmpty ? nil : StaffView(s.staff, names: true))
        text.translatesAutoresizingMaskIntoConstraints = false; top.addSubview(text)
        text.centerYAnchor.constraint(equalTo: top.centerYAnchor).isActive = true
        if let picture {
            picture.translatesAutoresizingMaskIntoConstraints = false; top.addSubview(picture)
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: top.leadingAnchor, constant: 48), text.trailingAnchor.constraint(equalTo: picture.leadingAnchor, constant: -36), picture.trailingAnchor.constraint(equalTo: top.trailingAnchor, constant: -48),
                picture.widthAnchor.constraint(equalTo: top.widthAnchor, multiplier: 0.48), picture.centerYAnchor.constraint(equalTo: top.centerYAnchor), picture.heightAnchor.constraint(lessThanOrEqualTo: top.heightAnchor, multiplier: 0.94),
            ])
            // 接近方形，窗口矮时再压低
            let h = picture.heightAnchor.constraint(equalTo: picture.widthAnchor, multiplier: s.picture != nil ? 0.92 : 0.5); h.priority = .defaultHigh; h.isActive = true
        } else { text.centerXAnchor.constraint(equalTo: top.centerXAnchor).isActive = true }
        // 讲坐姿手型时不需要键盘，把地方留给图
        let layout = !s.keys.isEmpty || s.picture == nil ? KeyLayout.fitting(s.keys.map(\.midi).min() ?? 60, s.keys.map(\.midi).max() ?? 72, 24) : nil
        build(top, layout, labels: Dictionary(s.keys.map { ($0.midi, tr($0.label)) }, uniquingKeysWith: { a, _ in a }))
        input.keys.setHints(s.keys.map { ($0.midi, nil, $0.hand) })
        input.onKey = { [weak self] _ in self?.onTouch(); return nil }
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func check(_ b: NSButton) { next.title = boxes.allSatisfy { $0.state == .on } ? loc("继续") : loc("知道了") }
    override func space() { done() }
}

/// 对着曲谱讲：左边讲解，右边曲谱，可以先听一听。
private final class ScoreInfoView: LessonStepView {
    private let c: PracticeController, score = PlayerWindowController.shared.scoreView, done: () -> Void
    private var listen: ActionButton!
    init(_ s: InfoStep, _ sheet: SheetMusic, _ done: @escaping () -> Void) {
        let t = Timeline.of(sheet), c = PracticeController(sheet, t, pieceID: nil, mode: .listen, hands: Set(Hand.allCases), speed: 1, range: sheet.range(of: s.measures), hints: .off), store = Store.shared
        self.c = c; self.done = done
        super.init(frame: .zero)
        listen = ActionButton(loc("听一听"), symbol: "play.fill") { c.toggle() }; listen.controlSize = .large
        var words: [NSView] = [label(tr(s.title), .largeTitle, bold: true)]
        for t in tr(s.text).components(separatedBy: "\n\n") { words.append(label(t, .title3)) }
        for c in s.checks { let b = NSButton(checkboxWithTitle: tr(c), target: nil, action: nil); b.font = .preferredFont(forTextStyle: .title3); words.append(b) }
        words.append(row([listen, primary(loc("继续"), done)], spacing: 12))
        // 讲解太长时可以滚动
        let page = ScrollPage(maxWidth: 520); page.body.spacing = 14; for w in words { page.add(w) }
        page.widthAnchor.constraint(equalToConstant: 380).isActive = true
        let all = NSStackView(views: [page, score]); all.orientation = .horizontal; all.spacing = 0; all.distribution = .fill; score.setContentHuggingPriority(.init(1), for: .horizontal)
        fill(all)
        for v in [page, score] { v.heightAnchor.constraint(equalTo: all.heightAnchor).isActive = true }
        c.draw = { [weak score] in score?.run($0) }
        score.onReady = { [weak c] in c?.scoreReady() }; score.onMeasure = { _ in }
        c.onChange = { [weak self] in guard let self else { return }; self.listen.title = self.c.playing ? loc("停下") : loc("听一听"); self.listen.image = NSImage(systemSymbolName: self.c.playing ? "pause.fill" : "play.fill", accessibilityDescription: nil) }
        score.show(sheet, t, fingers: c.fingers(store.fingerMode), names: store.namesOnScore ? c.names(store.naming) : [:], scale: store.prefs.scoreScale)
        input.onKey = { [weak self] _ in self?.onTouch(); return nil }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func space() { c.toggle() }
    override func close() { super.close(); c.close(); score.onReady = {}; score.onMeasure = { _ in } }
}

private final class FindKeysView: LessonStepView {
    private let s: FindKeysStep, done: () -> Void
    private var i = 0, miss = 0, solved = false
    private let head = label("", .title3, .secondaryLabelColor), prompt = NSTextField(labelWithString: ""), note = label(" ", .title3)
    init(_ s: FindKeysStep, _ done: @escaping () -> Void) {
        self.s = s; self.done = done
        super.init(frame: .zero)
        prompt.font = .systemFont(ofSize: 44, weight: .bold)
        build(centered([head, prompt, note]), KeyLayout(48...83), names: false)
        input.onKey = { [weak self] k in self?.answer(k) }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func refresh() {
        head.stringValue = "\(tr(s.title))　\(i + 1) / \(s.prompts.count)"; prompt.stringValue = tr(s.prompts[i].text); prompt.textColor = solved ? Palette.ok : .labelColor
        note.stringValue = solved ? loc("对了") : miss >= 2 ? loc("看键盘上的提示") : miss == 1 ? loc("不对，再找找") : " "; note.textColor = solved ? Palette.ok : Palette.bad
    }
    private func answer(_ k: Int) -> Bool? {
        onTouch()
        guard !solved else { return nil }
        let p = s.prompts[i], ok = p.anyOctave ? k % 12 == p.midi % 12 : k == p.midi
        if ok { solved = true; DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in self?.advance() } } else { miss += 1; if miss >= 2 { input.keys.setHints([(p.midi, nil, .right)]) } } // 连错两次后亮出答案
        refresh()
        return ok
    }
    private func advance() {
        guard window != nil else { return }
        input.keys.setHints([])
        if i + 1 >= s.prompts.count { done() } else { i += 1; miss = 0; solved = false; refresh() }
    }
}

/// 看谱找键，课程和独立的识谱练习共用。
final class ReadNotesView: LessonStepView {
    private let title: String, quiz: [Int], hints: Bool, done: () -> Void, onScore: ((Int, Double) -> Void)?
    private var i = 0, first = 0, miss = 0, solved = false
    private let start = Date()
    private let head = label("", .title3, .secondaryLabelColor), staff = StaffView([]), note = label(" ", .title1, bold: true)
    init(title: String, pool: [Int], count: Int, hints: Bool, treble: Bool? = nil, done: @escaping () -> Void, onScore: ((Int, Double) -> Void)? = nil) {
        self.title = title; self.hints = hints; self.done = done; self.onScore = onScore
        var q: [Int] = []
        for _ in 0..<count { q.append(pool.filter { $0 != q.last }.randomElement() ?? pool[0]) }
        quiz = q
        super.init(frame: .zero)
        staff.treble = treble ?? (Double(pool.reduce(0, +)) / Double(pool.count) > 56)
        staff.widthAnchor.constraint(equalToConstant: 320).isActive = true
        let h = staff.heightAnchor.constraint(equalToConstant: 260); h.priority = .defaultHigh; h.isActive = true
        build(centered([head, staff, note]), KeyLayout.fitting(pool.min()!, pool.max()!, 36), names: hints)
        input.onKey = { [weak self] k in self?.answer(k) }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func refresh() {
        let t = quiz[i]
        head.stringValue = "\(title)　\(i + 1) / \(quiz.count)"; staff.midis = [t]; staff.colors = solved ? [t: Palette.ok] : [:]
        note.stringValue = hints || solved || miss >= 2 ? Store.shared.naming.of(t) : miss == 1 ? loc("不对，再看看") : " "
        note.textColor = solved ? Palette.ok : miss == 1 && !hints ? Palette.bad : .labelColor
    }
    private func answer(_ k: Int) -> Bool? {
        onTouch()
        guard !solved else { return nil }
        let ok = k == quiz[i]
        if ok { solved = true; if miss == 0 { first += 1 }; DispatchQueue.main.asyncAfter(deadline: .now() + 0.38) { [weak self] in self?.advance() } } else { miss += 1; if miss >= 2 { input.keys.setHints([(quiz[i], nil, .right)]) } }
        refresh()
        return ok
    }
    private func advance() {
        guard window != nil else { return }
        input.keys.setHints([])
        if i + 1 >= quiz.count { onScore?(first, Date().timeIntervalSince(start)); done() } else { i += 1; miss = 0; solved = false; refresh() }
    }
}

/// 独立的识谱练习：选一组，做二十题。
@MainActor
final class ReadingView: NSView, PlayerPage {
    struct Group { let name: String, note: String, pool: [Int], treble: Bool }
    static let groups: [Group] = {
        func naturals(_ r: ClosedRange<Int>) -> [Int] { r.filter { !isBlack($0) } }
        return [Group(name: loc("高音谱号 · 初级"), note: loc("中央 C 到高音 C"), pool: naturals(60...72), treble: true), Group(name: loc("低音谱号 · 初级"), note: loc("低音 C 到中央 C"), pool: naturals(48...60), treble: false),
                Group(name: loc("高音谱号 · 全部"), note: loc("包含上加线和下加线"), pool: naturals(57...84), treble: true), Group(name: loc("低音谱号 · 全部"), note: loc("包含上加线和下加线"), pool: naturals(36...64), treble: false),
                Group(name: loc("高音谱号 · 升降号"), note: loc("加入黑键"), pool: Array(57...84), treble: true), Group(name: loc("低音谱号 · 升降号"), note: loc("加入黑键"), pool: Array(36...64), treble: false)]
    }()
    /// 每日计划里的识谱：难度跟着课程走。
    static var daily: Group { groups[Store.shared.doneLessons.contains("staff-3") && Store.epochDay() % 2 == 0 ? 1 : 0] }

    private let group: Group, clock = PracticeClock()
    private var quiz: ReadNotesView?
    var pageTitle: String { loc("识谱练习 · \(group.name)") }
    init(_ g: Group) { group = g; super.init(frame: .zero); clock.start(); run() }
    required init?(coder: NSCoder) { fatalError() }

    private func run() {
        subviews.forEach { $0.removeFromSuperview() }
        quiz?.close()
        let q = ReadNotesView(title: loc("按下对应的琴键"), pool: group.pool, count: 20, hints: false, treble: group.treble, done: {}, onScore: { [weak self] ok, seconds in self?.finish(ok, seconds) })
        q.onTouch = { [weak self] in self?.clock.touch() }
        quiz = q; fill(q)
    }
    private func finish(_ ok: Int, _ seconds: Double) {
        Store.shared.markPlan(.reading, "quick")
        let o = OverlayView([stars(ok >= 19 ? 3 : ok >= 16 ? 2 : ok >= 12 ? 1 : 0, 40), big(loc("一次答对 \(ok) / 20")), wrapped(String(format: loc("平均每个音 %.1f 秒"), seconds / 20)),
                             row([ActionButton(loc("再来一组")) { [weak self] in self?.run() }, primary(loc("完成")) { PlayerWindowController.shared.close() }])])
        fill(o)
    }
    func touchDown(_ m: Int) { quiz?.input.touchDown(m) }
    func touchUp(_ m: Int) { quiz?.input.touchUp(m) }
    func teardown() { quiz?.close(); clock.stop() }
}

/// 分步学习里的一个台阶，过关后直接接到下一个。
@MainActor
final class StageView: NSView, PlayerPage {
    private let piece: Piece
    let guided: GuidedPlayView
    var pageTitle: String { piece.title }

    init?(_ piece: Piece, _ id: String) {
        let path = piece.path
        guard let at = path.stages.firstIndex(where: { $0.id == id }) else { return nil }
        let stage = path.stages[at], following = path.stages.indices.contains(at + 1) ? path.stages[at + 1] : nil, s = Store.shared
        self.piece = piece
        // 还没学过五线谱的人，同时给出下落音符
        let reads = s.level != .zero || s.doneLessons.contains("staff-1")
        let inSection = path.sections.contains { $0.stages.contains { $0.id == stage.id } }
        guided = GuidedPlayView(piece.sheet, piece.timeline, pieceID: piece.id, title: tr(path.name(of: stage)), text: tr(stage.kind.tip), mode: stage.mode, hands: stage.hands, speed: stage.speed,
                                view: reads ? .staff : .both, hints: reads ? s.hintMode : .always, passPercent: stage.passPercent, range: inSection ? stage.measures : nil,
                                doneLabel: following.map { loc("下一步：\(tr($0.title))") } ?? loc("完成"),
                                onRun: { r in
                                    if r == nil || r!.percent >= stage.passPercent { s.finishStage(piece.id, stage.id, r?.percent ?? 100, path); s.markPlan(.piece, piece.id) }
                                },
                                onDone: { if let f = following, let v = StageView(piece, f.id) { PlayerWindowController.shared.show(v) } else { PlayerWindowController.shared.close() } })
        super.init(frame: .zero)
        let bar = BarView(Double(at) / Double(path.stages.count)), head = NSView()
        head.fill(row([bar, label("\(at + 1) / \(path.stages.count)", .callout, .secondaryLabelColor)], spacing: 12), NSEdgeInsets(top: 8, left: 20, bottom: 2, right: 20))
        fill(stack([head, guided]))
        guided.setContentHuggingPriority(.init(1), for: .vertical)
    }
    required init?(coder: NSCoder) { fatalError() }
    func touchDown(_ m: Int) { guided.controller.touchDown(m) }
    func touchUp(_ m: Int) { guided.controller.touchUp(m) }
    func space() { guided.space() }
    func teardown() { guided.close() }
}
