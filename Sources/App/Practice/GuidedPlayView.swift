import AppKit
import PracticeKit

/// 拍点：亮起的是现在这一拍，第一拍颜色不同。
final class BeatDots: NSView {
    private unowned let c: PracticeController
    init(_ c: PracticeController) { self.c = c; super.init(frame: .zero); setContentHuggingPriority(.required, for: .horizontal) }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: CGFloat(min(max(c.beatsPerMeasure, 1), 12)) * 22, height: 20) }
    func refresh() { invalidateIntrinsicContentSize(); needsDisplay = true }
    override func draw(_ d: NSRect) {
        for i in 0..<min(max(c.beatsPerMeasure, 1), 12) {
            let on = c.playing && c.beat == i + 1, r: CGFloat = on ? 9 : 6
            (on ? (i == 0 ? Palette.left : Palette.right) : NSColor.tertiaryLabelColor).setFill()
            NSBezierPath(ovalIn: NSRect(x: CGFloat(i) * 22 + 11 - r, y: bounds.midY - r, width: r * 2, height: r * 2)).fill()
        }
    }
}

/// 预备拍倒数。
final class CountInView: NSView {
    private let number = NSTextField(labelWithString: "")
    init() {
        super.init(frame: .zero)
        wantsLayer = true; layer?.cornerRadius = 60; layer?.backgroundColor = Palette.ink.withAlphaComponent(0.9).cgColor
        number.font = .systemFont(ofSize: 60, weight: .bold); number.textColor = .white; number.translatesAutoresizingMaskIntoConstraints = false
        addSubview(number); translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: 120), heightAnchor.constraint(equalToConstant: 120), number.centerXAnchor.constraint(equalTo: centerXAnchor), number.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    func show(_ c: PracticeController) { isHidden = !(c.countdown > 0 && c.playing); number.stringValue = "\(c.countdown)" }
}

/// 盖在曲谱上的提示卡片。
final class OverlayView: NSView {
    init(_ views: [NSView]) {
        super.init(frame: .zero)
        wantsLayer = true; layer?.backgroundColor = NSColor.black.withAlphaComponent(0.18).cgColor
        let s = NSStackView(views: views); s.orientation = .vertical; s.spacing = 14; s.alignment = .centerX
        let card = NSView(); card.wantsLayer = true; card.layer?.cornerRadius = 16; card.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        card.shadow = { let h = NSShadow(); h.shadowBlurRadius = 18; h.shadowColor = .black.withAlphaComponent(0.3); return h }()
        card.fill(s, NSEdgeInsets(top: 26, left: 40, bottom: 26, right: 40)); card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        NSLayoutConstraint.activate([card.centerXAnchor.constraint(equalTo: centerXAnchor), card.centerYAnchor.constraint(equalTo: centerYAnchor), card.widthAnchor.constraint(lessThanOrEqualToConstant: 640)])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseDown(with e: NSEvent) {} // 不让点击穿到曲谱上
}

func big(_ s: String) -> NSTextField { let l = label(s, .largeTitle, bold: true); l.alignment = .center; return l }
func wrapped(_ s: String, _ color: NSColor = .secondaryLabelColor, width: CGFloat = 460) -> NSTextField { let l = label(s, .title3, color); l.alignment = .center; l.preferredMaxLayoutWidth = width; return l }

/// 一步一步带着弹：课程和分步学习共用。界面上只有这一步要做的事，没有其他开关。
@MainActor
final class GuidedPlayView: NSView {
    let controller: PracticeController
    private let view: PlayView, passPercent: Int, doneLabel: String, onDone: () -> Void
    private let dots: BeatDots, play: ActionButton, count = CountInView(), hint = NSView(), middle = NSView()
    private var overlay: OverlayView?, shownOverlay = ""
    private var touched = false, heard = false
    private var score: PracticeScoreView?, fall: NoteFallView?, hand: HandView?, area = NSView()
    private var handButton: ActionButton!

    init(_ sheet: SheetMusic, _ timeline: Timeline, pieceID: String?, title: String, text: String, mode: PracticeMode, hands: Set<Hand>, speed: Double, anyPitch: Bool = false, view: PlayView, hints: HintMode,
         passPercent: Int, range: ClosedRange<Int>? = nil, doneLabel: String = loc("继续"), onRun: @escaping (RunResult?) -> Void = { _ in }, onDone: @escaping () -> Void) {
        let c = PracticeController(sheet, timeline, pieceID: pieceID, mode: mode, hands: hands, speed: speed, anyPitch: anyPitch, range: range, hints: hints)
        controller = c; self.view = view; self.passPercent = passPercent; self.doneLabel = doneLabel; self.onDone = onDone
        dots = BeatDots(c); play = ActionButton("", symbol: "play.fill", tip: loc("播放或暂停（空格）")) { c.toggle() }
        super.init(frame: .zero)
        let shown = timeline.notes.filter { n in range.map { $0.contains(timeline.measures[n.measure].written.index) } ?? true }, notes = shown.isEmpty ? timeline.notes : shown
        let layout = KeyLayout.fitting(notes.map(\.midi).min() ?? 60, notes.map(\.midi).max() ?? 72, 24)
        let head = NSView()
        play.controlSize = .large
        handButton = ActionButton(loc("手势"), symbol: "hand.raised", tip: loc("用 3D 双手示范怎么弹")) { [weak self] in self?.toggleHands() }
        handButton.setButtonType(.pushOnPushOff)
        head.fill(row([column([label(title, .title2, bold: true), label(text, .body, .secondaryLabelColor)], spacing: 3), spacer(), dots, play, handButton, ActionButton(loc("跳过"), onDone)], spacing: 12), NSEdgeInsets(top: 10, left: 20, bottom: 10, right: 16))

        if view != .fall {
            let s = PlayerWindowController.shared.scoreView, store = Store.shared
            score = s
            c.draw = { [weak s] in s?.run($0) }
            s.onReady = { [weak c] in c?.scoreReady() }; s.onMeasure = { _ in }
            s.show(sheet, timeline, fingers: c.fingers(store.fingerMode), names: store.namesOnScore ? c.names(store.naming) : [:], scale: store.prefs.scoreScale)
        }
        if view != .staff { let f = NoteFallView(c, layout); f.showsFingers = Store.shared.fingerMode != .off; fall = f }
        arrange()
        middle.fill(area)
        middle.addSubview(count)
        NSLayoutConstraint.activate([count.centerXAnchor.constraint(equalTo: middle.centerXAnchor), count.centerYAnchor.constraint(equalTo: middle.centerYAnchor)])
        // 开始前的提示，不挡曲谱
        hint.wantsLayer = true; hint.layer?.cornerRadius = 16; hint.layer?.backgroundColor = Palette.ink.cgColor
        let words = label(loc("按下键盘上亮起的琴键，就开始了"), .title3, .white); hint.fill(words, NSEdgeInsets(top: 7, left: 18, bottom: 7, right: 18)); hint.translatesAutoresizingMaskIntoConstraints = false
        middle.addSubview(hint)
        NSLayoutConstraint.activate([hint.centerXAnchor.constraint(equalTo: middle.centerXAnchor), view == .staff ? hint.bottomAnchor.constraint(equalTo: middle.bottomAnchor, constant: -12) : hint.topAnchor.constraint(equalTo: middle.topAnchor, constant: 12)])

        let all = stack([head, middle, keyboard(layout, c.keys, down: { c.touchDown($0) }, up: { c.touchUp($0) })])
        fill(all)
        middle.setContentHuggingPriority(.init(1), for: .vertical)
        c.onChange = { [weak self] in self?.refresh() }
        c.onRun = { [weak self] r in if r == nil { self?.heard = true }; onRun(r); self?.refresh() }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: 手势

    #if DEBUG || SELFTEST
    var handForTest: HandView? { hand }
    #endif

    private var handsOn: Bool {
        get { let p = Store.shared.prefs; return controller.mode == .tempo ? p.handsInTempo ?? false : p.hands ?? true }
        set { if controller.mode == .tempo { Store.shared.prefs.handsInTempo = newValue } else { Store.shared.prefs.hands = newValue } }
    }
    private func toggleHands() { handsOn.toggle(); arrange() }

    /// 上面曲谱（或下落音符），下面手势；开着手势时，“两者”里的下落音符让位给手。
    private func arrange() {
        if handsOn, hand == nil { hand = HandView(controller) }
        let shown = handsOn && hand != nil
        handButton.state = shown ? .on : .off
        area.subviews.forEach { $0.removeFromSuperview() }
        var layers: [NSView] = [score, shown && score != nil ? nil : fall].compactMap { $0 }
        // 下落音符要紧贴键盘才对得上键，所以手势放在它上面、曲谱下面
        if shown, let hand { layers.insert(hand, at: score == nil ? 0 : 1) } else { hand = nil }
        area.fill(stack(layers))
        if layers.count == 2 { layers[1].heightAnchor.constraint(equalTo: layers[0].heightAnchor, multiplier: shown ? (score == nil ? 0.87 : 1.15) : 0.8).isActive = true }
    }

    func close() { controller.close(); score?.onReady = {}; score?.onMeasure = { _ in } }

    /// 空格：过关后进入下一步，否则播放或暂停。
    func space() {
        if let r = controller.result { if r.percent >= passPercent { onDone() } else { again() } } else if heard, !controller.playing { onDone() } else { controller.toggle() }
    }
    private func again() { controller.restart(); if controller.mode == .tempo { controller.play() } }

    private func refresh() {
        let c = controller
        if c.playing { touched = true }
        dots.isHidden = c.mode == .wait; dots.refresh()
        play.isHidden = !(touched && c.mode != .wait)
        play.image = NSImage(systemSymbolName: c.playing ? "pause.fill" : "play.fill", accessibilityDescription: c.playing ? loc("暂停") : loc("播放"))
        count.show(c)
        hint.isHidden = touched || c.mode != .wait || c.result != nil
        // 状态没变就不重建卡片，免得正要点的按钮被换掉
        let key = c.result.map { _ in "结果\(c.runs)" } ?? (heard && !c.playing ? "听完" : !touched && c.mode != .wait ? "开始" : "")
        guard key != shownOverlay else { return }
        shownOverlay = key
        overlay?.removeFromSuperview(); overlay = nil
        let views: [NSView]
        if let r = c.result { views = resultCard(r) } else if key == "听完" {
            views = [big(loc("听完了")), wrapped(loc("心里能跟着哼出来，弹起来会容易很多。")), row([ActionButton(loc("再听一遍")) { c.play() }, primary(doneLabel, onDone)])]
        } else if key == "开始" {
            let b = ActionButton("", symbol: "play.circle.fill", tip: loc("开始（空格）")) { c.play() }
            b.isBordered = false; b.symbolConfiguration = .init(pointSize: 68, weight: .regular); b.contentTintColor = .controlAccentColor
            views = [b, wrapped(c.mode == .listen ? loc("点一下开始听") : loc("手放好再点开始，会先数一小节预备拍"), .labelColor)]
        } else { return }
        let o = OverlayView(views); overlay = o
        middle.fill(o)
    }

    private func resultCard(_ r: RunResult) -> [NSView] {
        let c = controller, ok = r.percent >= passPercent, next = NextStep.after(r, c.mode) { c.sheet.measures[$0].number }
        var silent = false
        if case .nothingHeard = next { silent = true }
        var views: [NSView] = silent ? [big(loc("没听到你弹琴"))] : [stars(r.stars, 34), big(loc("准确率 \(r.percent)%"))]
        views.append(wrapped(ok ? loc("过关了") : tr(next.advice), ok ? Palette.ok : .labelColor))
        if ok { views.append(row([ActionButton(loc("再来一遍")) { [weak self] in self?.again() }, primary(doneLabel, onDone)])); return views }
        let left = silent ? ActionButton(loc("检查连接")) { ConnectWindowController.shared.showWindow(nil) } : ActionButton(loc("先往下学"), onDone)
        let right: ActionButton
        switch next {
        case .backToWait: right = primary(loc("先不计时间弹")) { c.setMode(.wait) }
        case .slowDown(let v, _) where v < r.speed: right = primary(loc("放慢到 \(Int((v * 100).rounded()))% 再来")) { [weak self] in c.setSpeed(v); self?.again() }
        default: right = primary(loc("再来一遍")) { [weak self] in self?.again() }
        }
        views.append(row([left, right]))
        return views
    }
}
