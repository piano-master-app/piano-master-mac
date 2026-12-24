import AppKit
import PracticeKit

/// 自动换行的横排容器，用来放卡片和按钮。
final class FlowView: NSView {
    var gap: CGFloat = 10
    /// 大于 0 时每项等宽，按可用宽度决定一行放几个。
    var minItemWidth: CGFloat = 0
    private var height: CGFloat = 0
    override var isFlipped: Bool { true }

    convenience init(_ views: [NSView], gap: CGFloat = 10, minItemWidth: CGFloat = 0) {
        self.init(frame: .zero)
        self.gap = gap; self.minItemWidth = minItemWidth
        views.forEach(addSubview)
        setContentHuggingPriority(.required, for: .vertical)
    }
    func replace(_ views: [NSView]) { subviews.forEach { $0.removeFromSuperview() }; views.forEach(addSubview); needsLayout = true; invalidateIntrinsicContentSize() }

    override func layout() {
        super.layout()
        let w = bounds.width
        guard w > 0 else { return }
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        let columns = minItemWidth > 0 ? max(floor((w + gap) / (minItemWidth + gap)), 1) : 0
        let each = columns > 0 ? (w - gap * (columns - 1)) / columns : 0
        for v in subviews where !v.isHidden {
            v.translatesAutoresizingMaskIntoConstraints = true
            var s = v.fittingSize
            if each > 0 { s.width = each }
            s.width = min(s.width, w)
            if x > 0, x + s.width > w + 0.5 { x = 0; y += line + gap; line = 0 }
            v.frame = NSRect(x: x, y: y, width: s.width, height: s.height)
            x += s.width + gap; line = max(line, s.height)
        }
        if height != y + line { height = y + line; invalidateIntrinsicContentSize() }
    }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height) }
}

/// 圆角卡片，可以整块点击。
final class CardView: NSView {
    private var run: (() -> Void)?
    private var fillColor: NSColor, border: NSColor?
    private var hovering = false

    init(_ content: NSView, inset: CGFloat = 14, color: NSColor = .controlBackgroundColor, border: NSColor? = nil, name: String? = nil, _ run: (() -> Void)? = nil) {
        self.run = run; fillColor = color; self.border = border
        super.init(frame: .zero)
        wantsLayer = true; layer?.cornerRadius = 10
        fill(content, NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset))
        if run != nil {
            setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityLabel(name)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = (hovering ? fillColor.mixed(.controlAccentColor, 0.08) : fillColor).cgColor
        layer?.borderWidth = border == nil ? 1 : 2; layer?.borderColor = (border ?? .separatorColor).cgColor
    }
    override func mouseEntered(with e: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with e: NSEvent) { hovering = false; needsDisplay = true }
    /// 卡片里的按钮照常响应，其余位置算点卡片。
    override func hitTest(_ p: NSPoint) -> NSView? { let v = super.hitTest(p); return run != nil && !(v is NSControl && !(v is NSTextField)) ? (v == nil ? nil : self) : v }
    override func mouseDown(with e: NSEvent) { if run == nil { super.mouseDown(with: e) } }
    override func mouseUp(with e: NSEvent) { if let run, bounds.contains(convert(e.locationInWindow, from: nil)) { run() } else { super.mouseUp(with: e) } }
    override func accessibilityPerformPress() -> Bool { run?(); return run != nil }
}

/// 竖直滚动的页面，内容宽度跟随窗口，太宽时居中。
class ScrollPage: NSView {
    let body = NSStackView()
    init(maxWidth: CGFloat = 1100) {
        super.init(frame: .zero)
        let scroll = NSScrollView(), doc = FlippedView()
        body.orientation = .vertical; body.alignment = .leading; body.spacing = 18
        doc.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = doc; scroll.hasVerticalScroller = true; scroll.drawsBackground = false; scroll.automaticallyAdjustsContentInsets = true
        fill(scroll)
        body.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(body)
        let full = body.widthAnchor.constraint(equalTo: doc.widthAnchor, constant: -56); full.priority = .defaultHigh
        NSLayoutConstraint.activate([
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor), doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            body.topAnchor.constraint(equalTo: doc.topAnchor, constant: 20), body.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -28), body.centerXAnchor.constraint(equalTo: doc.centerXAnchor),
            body.widthAnchor.constraint(lessThanOrEqualToConstant: maxWidth), body.widthAnchor.constraint(lessThanOrEqualTo: doc.widthAnchor, constant: -56), full,
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    func clear() { body.arrangedSubviews.forEach { $0.removeFromSuperview() } }
    /// 加一行，占满宽度。
    func add(_ v: NSView, wide: Bool = true) { body.addArrangedSubview(v); if wide { v.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true } }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

func spacer() -> NSView { let v = NSView(); v.setContentHuggingPriority(.init(1), for: .horizontal); v.setContentHuggingPriority(.init(1), for: .vertical); return v }

/// 让这一项占掉横排里剩下的宽度。
func wide<T: NSView>(_ v: T) -> T { v.setContentHuggingPriority(.init(1), for: .horizontal); (v as? NSStackView)?.setHuggingPriority(.init(1), for: .horizontal); return v }

func symbol(_ name: String, _ size: CGFloat, _ color: NSColor, _ text: String? = nil) -> NSImageView {
    let v = NSImageView(image: NSImage(systemSymbolName: name, accessibilityDescription: text) ?? NSImage())
    v.symbolConfiguration = .init(pointSize: size, weight: .medium); v.contentTintColor = color
    v.setContentHuggingPriority(.required, for: .horizontal); v.setContentCompressionResistancePriority(.required, for: .horizontal)
    if text == nil { v.setAccessibilityElement(false) }
    return v
}

func oneLine(_ l: NSTextField) -> NSTextField { l.maximumNumberOfLines = 1; l.lineBreakMode = .byTruncatingTail; l.toolTip = l.stringValue; return l }

/// 主要操作按钮。
func primary(_ title: String, symbol: String? = nil, _ run: @escaping () -> Void) -> ActionButton {
    let b = ActionButton(title, symbol: symbol, run)
    b.controlSize = .large; b.bezelColor = .controlAccentColor
    return b
}

final class SegmentsView<T: Equatable>: NSSegmentedControl {
    private var items: [T] = [], run: (T) -> Void = { _ in }
    convenience init(_ items: [T], _ selected: T, _ name: (T) -> String, _ run: @escaping (T) -> Void) {
        self.init(labels: items.map { tr(name($0)) }, trackingMode: .selectOne, target: nil, action: nil)
        self.items = items; self.run = run; target = self; action = #selector(fire); select(selected)
        refusesFirstResponder = true
    }
    func select(_ v: T) { selectedSegment = items.firstIndex(of: v) ?? -1 }
    @objc private func fire() { if items.indices.contains(selectedSegment) { run(items[selectedSegment]) } }
}

/// 进度条，颜色固定，不受强调色影响。
final class BarView: NSView {
    var value: Double { didSet { needsDisplay = true } }
    private let color: NSColor
    init(_ v: Double, _ c: NSColor = Palette.ok) { value = v; color = c; super.init(frame: .zero); heightAnchor.constraint(equalToConstant: 6).isActive = true; setContentHuggingPriority(.init(1), for: .horizontal) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ d: NSRect) {
        NSColor.quaternaryLabelColor.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
        color.setFill(); NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: bounds.width * min(max(value, 0), 1), height: bounds.height), xRadius: 3, yRadius: 3).fill()
    }
}

func stars(_ n: Int, _ size: CGFloat) -> NSStackView { row((0..<3).map { symbol($0 < n ? "star.fill" : "star", size, $0 < n ? Palette.amber : .tertiaryLabelColor) }, spacing: 4) }

func difficultyWord(_ d: Int) -> String { d <= 2 ? loc("入门") : d <= 4 ? loc("初级") : d <= 6 ? loc("中级") : d <= 8 ? loc("较难") : loc("高级") }
func clockText(_ ms: Double) -> String { String(format: "%d:%02d", Int(ms / 1000) / 60, Int(ms / 1000) % 60) }
func modeName(_ m: PracticeMode) -> String { switch m { case .listen: loc("试听"); case .wait: loc("等待"); case .tempo: loc("跟拍") } }
