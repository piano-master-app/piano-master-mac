import AppKit
import MetalKit
import PracticeKit

/// 手势演示：跟着练习的进度，用 3D 双手示范。等待你弹的时候，手停在键上方，隔一会儿示范按一下。
@MainActor
final class HandView: NSView, MTKViewDelegate {
    private let c: PracticeController, renderer: HandRenderer, performer: HandPerformer, view: MTKView, marks = FingerMarks()
    /// 正在练的手；只练一只手时，另一只不画，免得挡住。
    private var practiced: Set<Hand> { let h = c.hands.intersection(c.usedHands); return h.isEmpty ? c.usedHands : h }
    private var angle: HandAngle, last = CACurrentMediaTime(), seen = -1.0, idle = 0.0, back = 0.0, center: Double?, span = 420.0

    /// 没有显卡支持、或曲谱里没有可示范的音时返回空，界面照常显示原来的内容。
    init?(_ c: PracticeController) {
        guard let r = HandRenderer.shared, let shape = HandRenderer.shape else { return nil }
        let notes = shape.notes(c.timeline)
        guard !notes.isEmpty else { return nil }
        self.c = c; renderer = r; performer = HandPerformer(notes, shape); view = MTKView(frame: .zero, device: r.device)
        angle = HandAngle(rawValue: Store.shared.prefs.handAngle ?? "") ?? .player
        super.init(frame: .zero)
        view.colorPixelFormat = HandRenderer.format; view.depthStencilPixelFormat = .depth32Float; view.sampleCount = HandRenderer.samples; view.clearColor = HandRenderer.background; view.delegate = self
        fill(view); fill(marks)
        let pick = SegmentsView(HandAngle.allCases, angle, { tr($0.rawValue) }) { [weak self] in self?.angle = $0; Store.shared.prefs.handAngle = $0.rawValue }
        pick.controlSize = .small; pick.translatesAutoresizingMaskIntoConstraints = false; addSubview(pick)
        NSLayoutConstraint.activate([pick.topAnchor.constraint(equalTo: topAnchor, constant: 8), pick.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)])
        clipsToBounds = true; setAccessibilityElement(true); setAccessibilityLabel(loc("手势演示"))
        SelfTestHook.keepDrawing(view)
    }
    required init?(coder: NSCoder) { fatalError() }

    nonisolated func mtkView(_ v: MTKView, drawableSizeWillChange s: CGSize) {}
    nonisolated func draw(in v: MTKView) { MainActor.assumeIsolated { frame() } }

    /// 现在该示范到哪一刻（秒）。
    private func moment(_ dt: Double) -> Double {
        let p = c.position / 1000
        idle = abs(p - seen) > 0.0005 ? 0 : idle + dt; seen = p
        // 停下来等人弹：退回到将要落键的样子；停久了，每隔两秒多按一下给你看
        var goal = 0.0
        if c.mode == .wait || !c.playing, idle > 0.12 {
            goal = 0.15
            let k = (idle - 1.4).truncatingRemainder(dividingBy: 2.6)
            if c.mode == .wait, idle > 1.4, k < 0.7 { goal = -0.03 }
        }
        back += (goal - back) * (1 - exp(-dt * 14))
        return max(p - back, 0)
    }

    #if DEBUG || SELFTEST
    static var frames = 0, cost = 0.0
    func look(_ a: HandAngle) { angle = a }
    #endif

    private func frame() {
        let now = CACurrentMediaTime(), dt = min(now - last, 0.1); last = now
        let t = moment(dt); performer.at(t)
        #if DEBUG || SELFTEST
        Self.frames += 1; Self.cost += (CACurrentMediaTime() - now - Self.cost) * 0.05
        #endif
        let l = -performer.left.origin.x, r = performer.right.origin.x, hands = practiced, onlyLeft = hands == [.left]
        let goal: (Double, Double) = hands.count == 2 ? ((l + r) / 2, max(abs(r - l) + 320, 480)) : (onlyLeft ? l + 12 : r - 12, 320)
        let k = 1 - exp(-dt * 2.2)
        if let x = center { center = x + (goal.0 - x) * k; span += (goal.1 - span) * k } else { center = goal.0; span = goal.1 }
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }
        renderer.draw(performer, hands, at: t, angle: angle, fromRight: onlyLeft, center: center!, span: span, into: pass, size: view.drawableSize) { $0.present(drawable); $0.commit() }
        marks.show(performer, renderer, hands, angle)
    }
}

/// 指尖旁的手指编号：正在按的最清楚，准备要按的淡一些，被手挡住的几乎看不见。
private final class FingerMarks: NSView {
    private var items: [(at: CGPoint, finger: Int, color: NSColor, alpha: Double)] = []
    override func hitTest(_ p: NSPoint) -> NSView? { nil }

    @MainActor func show(_ p: HandPerformer, _ r: HandRenderer, _ used: Set<Hand>, _ angle: HandAngle) {
        items = []
        func flip(_ v: V3) -> V3 { V3(-v.x, v.y, v.z) }
        for (h, other, side, hand) in [(p.left, p.right, -1.0, Hand.left), (p.right, p.left, 1.0, .right)] where used.contains(hand) {
            for i in 0..<5 where h.tips[i].pin > 0.02 {
                let own = angle.spot(h.joints[i], i), q = side < 0 ? flip(own) : own, eye = r.eye
                // 从身后看，编号贴在手指中节，只有拇指会钻到手掌下面
                let hidden = (angle != .player || i == 0) && (h.hides(own, from: side < 0 ? flip(eye) : eye, finger: i) || used.count == 2 && other.hides(side < 0 ? q : flip(q), from: side < 0 ? eye : flip(eye), finger: -1))
                if let c = r.project(q) { items.append((c, i + 1, Palette.of(hand), (h.tips[i].touch ? 1 : h.tips[i].pin * 0.7) * (hidden ? 0.22 : 1))) }
            }
        }
        needsDisplay = true
    }
    override func draw(_ d: NSRect) {
        for m in items {
            let p = CGPoint(x: m.at.x * bounds.width, y: m.at.y * bounds.height), circle = NSBezierPath(ovalIn: NSRect(x: p.x - 11, y: p.y - 11, width: 22, height: 22))
            m.color.withAlphaComponent(m.alpha).setFill(); circle.fill(); NSColor.white.withAlphaComponent(m.alpha).setStroke(); circle.lineWidth = 1.5; circle.stroke()
            write("\(m.finger)", at: p, 13, .white.withAlphaComponent(m.alpha), weight: .bold)
        }
    }
}
