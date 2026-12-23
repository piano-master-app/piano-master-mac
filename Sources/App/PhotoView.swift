import AppKit
import ScoreKit

/// 看照片的画布。框选状态显示原照片和可拖动的四角；核对状态显示拉正后的图和音符标记。
final class PhotoView: NSView {
    struct Mark { var id: String; var point: CGPoint; var doubt: Bool }

    var onQuad: ((Quad, Bool) -> Void)?
    var onPick: ((String?) -> Void)?
    var onDrop: (([URL]) -> Void)?

    private(set) var image: CGImage?
    private var quad: Quad?
    private var marks: [Mark] = []
    private var selected: CGPoint?
    private var focus: CGPoint?
    private var playing: [CGPoint] = []
    private var zoom: CGFloat = 1
    private var offset = CGPoint.zero
    private let picture = CALayer(), overlay = CALayer()
    private var grabbed: Int?
    private var panFrom: CGPoint?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(picture); layer?.addSublayer(overlay)
        picture.contentsGravity = .resize
        picture.minificationFilter = .trilinear
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.underPageBackgroundColor.cgColor }
    override var wantsUpdateLayer: Bool { true }

    func show(_ image: CGImage?, quad: Quad?, marks: [Mark]) {
        let new = image !== self.image
        self.image = image; self.quad = quad; self.marks = marks
        if new { CATransaction.begin(); CATransaction.setDisableActions(true); picture.contents = image; CATransaction.commit(); fit() }
        redraw()
    }

    func highlight(selected: CGPoint?, focus: CGPoint?, playing: [CGPoint] = []) {
        self.selected = selected; self.focus = focus; self.playing = playing
        if let p = selected ?? focus, playing.isEmpty { reveal(p) }
        redraw()
    }

    func fit() { zoom = 1; offset = .zero; redraw() }

    // MARK: 坐标

    private var base: CGFloat {
        guard let image else { return 1 }
        return min((bounds.width - 32) / CGFloat(image.width), (bounds.height - 32) / CGFloat(image.height))
    }
    private var frameInView: CGRect {
        guard let image else { return .zero }
        let k = max(base, 0.01) * zoom, w = CGFloat(image.width) * k, h = CGFloat(image.height) * k
        return CGRect(x: (bounds.width - w) / 2 + offset.x, y: (bounds.height - h) / 2 + offset.y, width: w, height: h)
    }
    private func toView(_ p: CGPoint) -> CGPoint { let f = frameInView; return CGPoint(x: f.minX + p.x * f.width, y: f.minY + p.y * f.height) }
    private func toImage(_ p: CGPoint) -> CGPoint { let f = frameInView; return CGPoint(x: (p.x - f.minX) / max(f.width, 1), y: (p.y - f.minY) / max(f.height, 1)) }

    private func clampOffset() {
        guard let image else { return }
        let k = base * zoom
        let x = max(0, (CGFloat(image.width) * k - bounds.width) / 2 + 40), y = max(0, (CGFloat(image.height) * k - bounds.height) / 2 + 40)
        offset = CGPoint(x: min(max(offset.x, -x), x), y: min(max(offset.y, -y), y))
    }

    private func reveal(_ p: CGPoint) {
        let v = toView(p), area = bounds.insetBy(dx: min(80, bounds.width / 4), dy: min(80, bounds.height / 4))
        guard zoom > 1.01, !area.contains(v) else { return }
        offset.x += bounds.midX - v.x; offset.y += bounds.midY - v.y
        clampOffset()
    }

    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); clampOffset(); redraw() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); redraw() }

    // MARK: 绘制

    private func redraw() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        picture.frame = frameInView
        overlay.sublayers?.forEach { $0.removeFromSuperlayer() }
        guard image != nil else { return }
        func shape(_ path: CGPath, stroke: NSColor?, fill: NSColor? = nil, width: CGFloat = 2) {
            let s = CAShapeLayer()
            s.path = path; s.strokeColor = stroke?.cgColor; s.fillColor = fill?.cgColor; s.lineWidth = width; s.fillRule = .evenOdd
            s.contentsScale = window?.backingScaleFactor ?? 2
            overlay.addSublayer(s)
        }
        if let quad {
            let p = quad.points.map(toView)
            let outline = CGMutablePath(); outline.addLines(between: p); outline.closeSubpath()
            let shade = CGMutablePath(); shade.addRect(frameInView); shade.addPath(outline)
            shape(shade, stroke: nil, fill: .black.withAlphaComponent(0.35))
            shape(outline, stroke: .controlAccentColor)
            for (i, c) in p.enumerated() { shape(CGPath(ellipseIn: CGRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18), transform: nil), stroke: .controlAccentColor, fill: grabbed == i ? .controlAccentColor : .white, width: 3) }
            for i in 0..<4 {
                let m = CGPoint(x: (p[i].x + p[(i + 1) % 4].x) / 2, y: (p[i].y + p[(i + 1) % 4].y) / 2)
                shape(CGPath(roundedRect: CGRect(x: m.x - 6, y: m.y - 6, width: 12, height: 12), cornerWidth: 3, cornerHeight: 3, transform: nil), stroke: .controlAccentColor, fill: .white)
            }
            return
        }
        let r = max(5, frameInView.width / 150)
        func ring(_ p: CGPoint, _ k: CGFloat) -> CGPath { let v = toView(p); return CGPath(ellipseIn: CGRect(x: v.x - r * k, y: v.y - r * k, width: r * 2 * k, height: r * 2 * k), transform: nil) }
        let doubts = CGMutablePath(); marks.filter(\.doubt).forEach { doubts.addPath(ring($0.point, 1.2)) }
        shape(doubts, stroke: .systemOrange)
        for p in playing { shape(ring(p, 1.4), stroke: .systemGreen, width: 3) }
        if let focus { shape(ring(focus, 2.2), stroke: .systemRed, width: 3) }
        if let selected { shape(ring(selected, 1.6), stroke: .controlAccentColor, width: 3) }
    }

    // MARK: 鼠标

    private func handle(at v: CGPoint) -> Int? {
        guard let quad else { return nil }
        let p = quad.points.map(toView)
        let spots = p + (0..<4).map { CGPoint(x: (p[$0].x + p[($0 + 1) % 4].x) / 2, y: (p[$0].y + p[($0 + 1) % 4].y) / 2) }
        let near = spots.enumerated().min { hypot($0.element.x - v.x, $0.element.y - v.y) < hypot($1.element.x - v.x, $1.element.y - v.y) }!
        return hypot(near.element.x - v.x, near.element.y - v.y) < 22 ? near.offset : nil
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let v = convert(e.locationInWindow, from: nil)
        if e.clickCount == 2, quad == nil { zoomBy(zoom > 1.01 ? 1 / zoom : 2.5, at: v); return }
        if let h = handle(at: v) { grabbed = h; redraw(); return }
        if quad == nil, let m = marks.min(by: { dist($0.point, v) < dist($1.point, v) }), dist(m.point, v) < max(16, frameInView.width / 70) { onPick?(m.id); return }
        panFrom = v
    }
    private func dist(_ p: CGPoint, _ v: CGPoint) -> CGFloat { let q = toView(p); return hypot(q.x - v.x, q.y - v.y) }

    override func mouseDragged(with e: NSEvent) {
        let v = convert(e.locationInWindow, from: nil)
        if let g = grabbed, let q = quad {
            var p = toImage(v); p = CGPoint(x: min(max(p.x, 0), 1), y: min(max(p.y, 0), 1))
            var n = q
            if g < 4 { n.points[g] = p } else {
                // 拖边：两个角一起平移
                let a = g - 4, b = (a + 1) % 4, m = CGPoint(x: (q.points[a].x + q.points[b].x) / 2, y: (q.points[a].y + q.points[b].y) / 2)
                let horizontal = a % 2 == 0
                for i in [a, b] {
                    if horizontal { n.points[i].y = min(max(q.points[i].y + p.y - m.y, 0), 1) } else { n.points[i].x = min(max(q.points[i].x + p.x - m.x, 0), 1) }
                }
            }
            if n.isUsable { quad = n; onQuad?(n, false); redraw() }
        } else if let f = panFrom {
            offset.x += v.x - f.x; offset.y += v.y - f.y; panFrom = v
            clampOffset(); redraw()
        }
    }

    override func mouseUp(with e: NSEvent) {
        if grabbed != nil, let quad { grabbed = nil; onQuad?(quad, true); redraw() }
        panFrom = nil
    }

    override func scrollWheel(with e: NSEvent) {
        if e.modifierFlags.contains(.command) { zoomBy(1 + e.scrollingDeltaY * 0.01, at: convert(e.locationInWindow, from: nil)); return }
        let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 12
        offset.x += e.scrollingDeltaX * k; offset.y += e.scrollingDeltaY * k
        clampOffset(); redraw()
    }
    override func magnify(with e: NSEvent) { zoomBy(1 + e.magnification, at: convert(e.locationInWindow, from: nil)) }

    func zoomBy(_ k: CGFloat, at v: CGPoint? = nil) {
        let v = v ?? CGPoint(x: bounds.midX, y: bounds.midY), p = toImage(v)
        zoom = min(max(zoom * k, 1), 12)
        let q = toView(p)
        offset.x += v.x - q.x; offset.y += v.y - q.y
        if zoom == 1 { offset = .zero }
        clampOffset(); redraw()
    }

    // MARK: 拖入文件

    private func files(_ s: NSDraggingInfo) -> [URL] {
        (s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: PhotoTools.types.map(\.identifier)]) as? [URL]) ?? []
    }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { files(s).isEmpty ? [] : .copy }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool { let f = files(s); onDrop?(f); return !f.isEmpty }
}
