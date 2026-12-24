import AppKit
import PracticeKit

/// 自由练习：全部开关都在手边。
@MainActor
final class FreePracticeView: NSView, PlayerPage {
    enum Display: String, CaseIterable { case staff = "五线谱", fall = "下落", both = "两者" }
    private let piece: Piece; let c: PracticeController
    private let score: PracticeScoreView, fall: NoteFallView, middle = NSView(), count = CountInView()
    private let modes: SegmentsView<PracticeMode>, displays: SegmentsView<Display>, play: ActionButton, speed: NSPopUpButton
    private let hands: SegmentsView<Set<Hand>>?, loop: ActionButton, faster: ActionButton, metronome: ActionButton, dots: BeatDots
    private let banner = label("", .body, .white), bannerBox = NSView(), feedback = label("", .title3, .white, bold: true), feedbackBox = NSView()
    private var display = Display.staff, picking = false, pickStart: Int?, card: OverlayView?, shown = 0
    private var equal: NSLayoutConstraint!, tip: String?, tipTimer: Timer?
    var pageTitle: String { piece.title }
    static let speeds = Array(stride(from: 30, through: 150, by: 5))

    init(_ p: Piece) {
        piece = p
        let s = Store.shared, keys = p.timeline.notes.map(\.midi), layout = KeyLayout.fitting(keys.min() ?? 60, keys.max() ?? 72)
        c = PracticeController(p.sheet, p.timeline, pieceID: p.id, mode: .wait, speed: s.progress.pieces[p.id]?.speed ?? 1, hints: s.hintMode)
        score = PlayerWindowController.shared.scoreView; fall = NoteFallView(c, layout); fall.showsFingers = s.fingerMode != .off
        let c = c
        weak var me: FreePracticeView?
        modes = SegmentsView([.listen, .wait, .tempo], .wait, modeName) { c.setMode($0); me?.arrange(); me?.showTip() }
        displays = SegmentsView(Display.allCases, .staff, { tr($0.rawValue) }) { me?.display = $0; me?.arrange() }
        play = ActionButton("", symbol: "play.fill", tip: loc("播放或暂停（空格）")) { c.toggle() }
        speed = NSPopUpButton(frame: .zero, pullsDown: false); speed.addItems(withTitles: Self.speeds.map { "\($0)%" }); speed.toolTip = loc("速度"); speed.refusesFirstResponder = true
        hands = c.usedHands.count == 2 ? SegmentsView([[.left], [.left, .right], [.right]], [.left, .right], { $0.count == 2 ? loc("双手") : $0.contains(.left) ? loc("左手") : loc("右手") }) { c.setHands($0) } : nil
        loop = ActionButton(loc("循环"), symbol: "repeat", tip: loc("选几个小节反复练")) { me?.toggleLoop() }
        faster = ActionButton(loc("达标提速"), tip: loc("一遍达到要求就自动加快")) { c.toggleAutoSpeedUp() }
        metronome = ActionButton(loc("节拍器"), symbol: "metronome") { c.toggleMetronome() }
        dots = BeatDots(c)
        super.init(frame: .zero)
        me = self
        for b in [loop, faster, metronome] { b.setButtonType(.pushOnPushOff) }
        play.controlSize = .large
        speed.target = self; speed.action = #selector(pickSpeed)
        let restart = ActionButton("", symbol: "backward.end.fill", tip: loc("从头开始")) { c.restart() }
        let options = ActionButton(loc("显示"), symbol: "slider.horizontal.3") { me?.showOptions() }
        optionsButton = options
        handButton = ActionButton(loc("手势"), symbol: "hand.raised", tip: loc("用 3D 双手示范怎么弹")) { me?.handsOn.toggle(); me?.arrange() }; handButton.setButtonType(.pushOnPushOff)
        let bar = NSView()
        bar.fill(row(([modes, restart, play, speed] as [NSView]) + (hands.map { [$0] } ?? []) + [loop, faster, metronome, dots, spacer(), displays, handButton, options], spacing: 10), NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14))

        area = stack([score, fall]); middle.fill(area)
        equal = fall.heightAnchor.constraint(equalTo: score.heightAnchor, multiplier: 0.8)
        for (box, text) in [(bannerBox, banner), (feedbackBox, feedback)] {
            box.wantsLayer = true; box.layer?.cornerRadius = 15; box.fill(text, NSEdgeInsets(top: 6, left: 16, bottom: 6, right: 16)); box.translatesAutoresizingMaskIntoConstraints = false; middle.addSubview(box)
            box.centerXAnchor.constraint(equalTo: middle.centerXAnchor).isActive = true
        }
        middle.addSubview(count)
        NSLayoutConstraint.activate([bannerBox.topAnchor.constraint(equalTo: middle.topAnchor, constant: 10), feedbackBox.bottomAnchor.constraint(equalTo: middle.bottomAnchor, constant: -10),
                                     count.centerXAnchor.constraint(equalTo: middle.centerXAnchor), count.centerYAnchor.constraint(equalTo: middle.centerYAnchor)])
        fill(stack([bar, middle, keyboard(layout, c.keys, height: 140, down: { c.touchDown($0) }, up: { c.touchUp($0) })]))
        middle.setContentHuggingPriority(.init(1), for: .vertical)
        c.draw = { [weak score] in score?.run($0) }
        score.onReady = { [weak c] in c?.scoreReady() }
        score.onMeasure = { [weak self] in self?.tap($0) }
        c.onChange = { [weak self] in self?.refresh() }
        engrave(); arrange(); showTip(); refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    private var optionsButton: NSView!
    private var handButton: ActionButton!, hand: HandView?, area = NSStackView(), handHeight: NSLayoutConstraint?

    /// 手势演示和分步学习共用开关：跟拍时默认关，其余默认开。
    private var handsOn: Bool {
        get { let p = Store.shared.prefs; return c.mode == .tempo ? p.handsInTempo ?? false : p.hands ?? true }
        set { if c.mode == .tempo { Store.shared.prefs.handsInTempo = newValue } else { Store.shared.prefs.hands = newValue } }
    }

    private func engrave() { let s = Store.shared; score.show(piece.sheet, piece.timeline, fingers: c.fingers(s.fingerMode), names: s.namesOnScore ? c.names(s.naming) : [:], scale: s.prefs.scoreScale) }

    private func arrange() {
        if handsOn, hand == nil { hand = HandView(c) }
        let on = handsOn && hand != nil
        handButton.state = on ? .on : .off
        handHeight?.isActive = false; handHeight = nil
        // 手势开着时，“两者”里的下落音符让位给手
        equal.isActive = false
        score.isHidden = display == .fall; fall.isHidden = display == .staff || (on && display == .both)
        equal.isActive = display == .both && !on
        if on, let hand {
            if hand.superview == nil { area.insertArrangedSubview(hand, at: 1); hand.widthAnchor.constraint(equalTo: area.widthAnchor).isActive = true }
            handHeight = hand.heightAnchor.constraint(equalTo: (display == .fall ? fall : score).heightAnchor, multiplier: 1.1); handHeight?.isActive = true
        } else { hand?.removeFromSuperview(); hand = nil }
        displays.select(display)
    }

    private func showTip() {
        tip = switch c.mode { case .listen: loc("试听：程序弹给你听"); case .wait: loc("等待：弹对了才往下走，不计时间"); case .tempo: loc("跟拍：节拍不停，按准确度和时机评分") }
        tipTimer?.invalidate()
        tipTimer = Timer.scheduledTimer(withTimeInterval: 3.5, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.tip = nil; self?.refresh() } }
        refresh()
    }

    // MARK: 选段

    private func toggleLoop() {
        if picking { endPick() } else if c.loop != nil { c.setLoop(nil) } else { c.pause(); if display == .fall { display = .staff; arrange() }; picking = true }
        refresh()
    }
    private func endPick() { picking = false; pickStart = nil; score.run("pm.setPick(null)") }
    private func tap(_ m: Int) {
        guard picking else { c.start(from: m); return }
        if let a = pickStart { endPick(); c.setLoop(min(a, m)...max(a, m)) } else { pickStart = m; score.run("pm.setPick(\(m))") }
        refresh()
    }

    @objc private func pickSpeed() { c.setSpeed(Double(Self.speeds[speed.indexOfSelectedItem]) / 100) }

    private func refresh() {
        modes.select(c.mode); hands?.select(c.hands.count == 2 ? [.left, .right] : c.hands)
        play.image = NSImage(systemSymbolName: c.playing ? "pause.fill" : "play.fill", accessibilityDescription: c.playing ? loc("暂停") : loc("播放"))
        let v = Int((c.speed * 100).rounded())
        if let i = Self.speeds.firstIndex(of: v) { speed.selectItem(at: i) } else { speed.select(nil); speed.title = "\(v)%" }
        loop.state = picking || c.loop != nil ? .on : .off; metronome.state = c.metronome ? .on : .off
        faster.isHidden = !(c.loop != nil && c.mode == .tempo); faster.state = c.autoSpeedUp ? .on : .off
        dots.isHidden = c.mode == .wait; dots.refresh(); count.show(c)

        var text: String?
        if picking { text = pickStart == nil ? loc("点选循环的第一个小节") : loc("再点选最后一个小节") }
        else if let l = c.loop {
            text = loc("循环第 \(piece.sheet.measures[l.lowerBound].number)–\(piece.sheet.measures[l.upperBound].number) 小节") + (c.loopCount > 0 ? loc(" · 已完成 \(c.loopCount) 遍") : "")
            if let r = c.lastLoop, r.expected > 0 { text! += loc(" · 上一遍 \(r.percent)%") }
        } else if c.result == nil { text = tip }
        bannerBox.isHidden = text == nil; banner.stringValue = text ?? ""; bannerBox.layer?.backgroundColor = Palette.ink.withAlphaComponent(0.92).cgColor

        let f: (String, NSColor)? = c.mode == .tempo && c.playing ? c.feedback.map { switch $0 { case .perfect: (loc("准时"), Palette.ok); case .good: (loc("良好"), Palette.ok); case .early: (loc("偏早"), Palette.amber); case .late: (loc("偏晚"), Palette.amber); case .missed: (loc("漏弹"), Palette.bad) } } : nil
        feedbackBox.isHidden = f == nil; feedback.stringValue = f?.0 ?? ""; feedbackBox.layer?.backgroundColor = f?.1.cgColor

        let run = c.result == nil ? 0 : c.runs
        if shown != run { shown = run; card?.removeFromSuperview(); card = nil; if let r = c.result { let o = OverlayView(resultViews(r)); card = o; middle.fill(o) } }
    }

    private func resultViews(_ r: RunResult) -> [NSView] {
        let c = c, dismiss = { c.result = nil }
        var facts = [loc("弹对 \(r.hit)/\(r.expected)")]
        if r.wrong > 0 { facts.append(loc("错音 \(r.wrong)")) }
        if c.mode == .tempo { facts += [loc("准时 \(r.perfect)"), loc("偏早 \(r.early)"), loc("偏晚 \(r.late)")] }
        facts.append(loc("速度 \(Int((r.speed * 100).rounded()))%"))
        let next = NextStep.after(r, c.mode) { c.sheet.measures[$0].number }
        var views: [NSView] = [row([big("\(r.percent)%"), stars(r.stars, 28)], spacing: 16), wrapped(facts.joined(separator: "　")), wrapped(tr(next.advice), .labelColor)]
        if r.measures.count > 1 {
            let cells = r.measures.prefix(120).map { m -> NSView in
                let color = m.expected == 0 ? NSColor.tertiaryLabelColor : m.accuracy >= 0.95 ? Palette.ok : m.accuracy >= 0.8 ? Palette.hex(0x9CCB6B) : m.accuracy >= 0.6 ? Palette.amber : Palette.bad
                let l = NSTextField(labelWithString: "\(m.number)"); l.font = .systemFont(ofSize: 11, weight: .medium); l.textColor = .white; l.alignment = .center
                let v = CardView(l, inset: 4, color: color, name: loc("第 \(m.number) 小节，准确率 \(Int(m.accuracy * 100))%")) { c.practiceWeakSpot(m.written...m.written) }
                v.widthAnchor.constraint(equalToConstant: 30).isActive = true
                return v
            }
            let grid = FlowView(Array(cells), gap: 3); grid.widthAnchor.constraint(equalToConstant: 500).isActive = true
            views += [label(loc("各小节准确率，点一下单独练那一小节"), .callout, .secondaryLabelColor), grid]
        }
        func go(_ title: String, _ f: @escaping () -> Void) -> ActionButton { primary(title) { dismiss(); f() } }
        func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
        let action: ActionButton? = switch next {
        case .fixMeasures(let m, _): go(loc("练这几小节")) { c.practiceWeakSpot(m) }
        case .slowDown(let v, _): go(v < r.speed ? loc("放慢到 \(percent(v))") : loc("再试一次")) { c.restart(); c.setSpeed(v); c.play() }
        case .speedUp(let v, _): go(loc("试试 \(percent(v))")) { c.restart(); c.setSpeed(v); c.play() }
        case .tryTempo(let v, _): go(loc("跟拍 \(percent(v))")) { c.setMode(.tempo); c.setSpeed(v); c.play() }
        case .backToWait: go(loc("回到等待方式")) { c.setMode(.wait) }
        case .nothingHeard: primary(loc("检查连接")) { ConnectWindowController.shared.showWindow(nil) }
        case .done: nil
        }
        views.append(row([ActionButton(loc("关闭"), dismiss), ActionButton(loc("再来一遍")) { dismiss(); c.restart(); c.play() }] + (action.map { [$0] } ?? [])))
        return views
    }

    /// 显示选项。
    private func showOptions() {
        let s = Store.shared, p = NSPopover(), c = c
        func line(_ name: String, _ v: NSView) -> NSView { let l = label(name); l.widthAnchor.constraint(equalToConstant: 96).isActive = true; return row([l, v]) }
        let names = NSButton(checkboxWithTitle: loc("在音符旁标音名"), target: self, action: #selector(toggleNames)); names.state = s.namesOnScore ? .on : .off
        let scale = row([ActionButton("", symbol: "minus.magnifyingglass", tip: loc("缩小曲谱")) { [score] in s.prefs.scoreScale = max(s.prefs.scoreScale - 6, 30); score.zoom(s.prefs.scoreScale) },
                         ActionButton("", symbol: "plus.magnifyingglass", tip: loc("放大曲谱")) { [score] in s.prefs.scoreScale = min(s.prefs.scoreScale + 6, 100); score.zoom(s.prefs.scoreScale) }])
        let v = NSViewController(); v.view = NSView()
        v.view.fill(column([line(loc("琴键提示"), SegmentsView(HintMode.allCases, s.hintMode, \.label) { s.hintMode = $0; c.setHints($0) }),
                            line(loc("推荐指法"), SegmentsView(FingerMode.allCases, s.fingerMode, \.label) { [weak self] in s.fingerMode = $0; self?.fall.showsFingers = $0 != .off; self?.engrave() }), line(loc("音名"), names), line(loc("曲谱大小"), scale)], spacing: 12),
                    NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18))
        p.contentViewController = v; p.behavior = .transient
        p.show(relativeTo: optionsButton.bounds, of: optionsButton, preferredEdge: .maxY)
    }
    @objc private func toggleNames(_ b: NSButton) { Store.shared.namesOnScore = b.state == .on; engrave() }

    func touchDown(_ m: Int) { c.touchDown(m) }
    func touchUp(_ m: Int) { c.touchUp(m) }
    func space() { if c.result != nil { c.result = nil; c.restart(); c.play() } else if !picking { c.toggle() } }
    func teardown() { tipTimer?.invalidate(); Store.shared.saveSpeed(piece.id, c.speed); c.close(); score.onReady = {}; score.onMeasure = { _ in } }
}
