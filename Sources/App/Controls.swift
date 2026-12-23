import AppKit

/// 用闭包响应点击的按钮等小控件。
final class ActionButton: NSButton {
    private var run: () -> Void = {}
    convenience init(_ title: String, symbol: String? = nil, tip: String? = nil, _ run: @escaping () -> Void) {
        self.init(title: title, target: nil, action: nil)
        self.run = run; target = self; action = #selector(fire)
        bezelStyle = .rounded
        if let symbol, let i = NSImage(systemSymbolName: symbol, accessibilityDescription: title) { image = i; imagePosition = title.isEmpty ? .imageOnly : .imageLeading }
        toolTip = tip
        if title.isEmpty { setAccessibilityLabel(tip) }
        refusesFirstResponder = true
        setContentHuggingPriority(.required, for: .horizontal)
    }
    @objc private func fire() { run() }
}

final class ActionPopup: NSPopUpButton {
    private var run: (Int) -> Void = { _ in }
    convenience init(_ items: [String], _ run: @escaping (Int) -> Void) {
        self.init(frame: .zero, pullsDown: false)
        addItems(withTitles: items); self.run = run
        target = self; action = #selector(fire)
        refusesFirstResponder = true
    }
    @objc private func fire() { run(indexOfSelectedItem) }
}

final class ActionField: NSTextField, NSTextFieldDelegate {
    private var run: (String) -> Void = { _ in }
    private var before = ""
    convenience init(placeholder: String, _ run: @escaping (String) -> Void) {
        self.init(string: "")
        placeholderString = placeholder; self.run = run; delegate = self
        lineBreakMode = .byTruncatingTail; usesSingleLineMode = true
    }
    func controlTextDidBeginEditing(_ n: Notification) { before = stringValue }
    /// 按回车或离开输入框时提交。
    func controlTextDidEndEditing(_ n: Notification) { if stringValue != before { before = stringValue; run(stringValue) } }
    func show(_ s: String) { if currentEditor() == nil { stringValue = s; before = s } }
}

func label(_ text: String, _ style: NSFont.TextStyle = .body, _ color: NSColor = .labelColor, bold: Bool = false) -> NSTextField {
    let l = NSTextField(labelWithString: text)
    let f = NSFont.preferredFont(forTextStyle: style)
    l.font = bold ? NSFont.systemFont(ofSize: f.pointSize, weight: .semibold) : f
    l.textColor = color; l.lineBreakMode = .byWordWrapping; l.maximumNumberOfLines = 0
    l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return l
}

func row(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
    let s = NSStackView(views: views)
    s.orientation = .horizontal; s.spacing = spacing; s.alignment = .centerY
    // 有可伸缩的项（spacer、wide）才拉伸，否则靠左排
    if views.contains(where: { $0.contentHuggingPriority(for: .horizontal).rawValue <= 1 }) { s.distribution = .fill }
    return s
}

func column(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
    let s = NSStackView(views: views)
    s.orientation = .vertical; s.alignment = .leading; s.spacing = spacing
    return s
}

extension NSView {
    func fill(_ child: NSView, _ inset: NSEdgeInsets = .init()) {
        child.translatesAutoresizingMaskIntoConstraints = false
        addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset.left), child.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset.right),
            child.topAnchor.constraint(equalTo: topAnchor, constant: inset.top), child.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset.bottom),
        ])
    }
}
