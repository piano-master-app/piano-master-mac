import AppKit
import PracticeKit

/// 弹奏相关的固定颜色，与平板端相同；其余界面用系统颜色，跟随深浅色外观。
enum Palette {
    static func hex(_ v: Int, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: a) }
    static let ink = hex(0x1F2A44), paper = hex(0xFFFDF8), right = hex(0x2F6FDE), left = hex(0xD97A1E), ok = hex(0x1F9D63), bad = hex(0xD64545), amber = hex(0xF2A33A), muted = hex(0x6B7080), line = hex(0xE4E0D6)
    static func of(_ h: Hand) -> NSColor { h == .right ? right : left }

    /// 乐谱字体，从程序包里载入一次。
    static func music(_ size: CGFloat) -> NSFont {
        _ = registered
        return NSFont(name: "Bravura", size: size) ?? .systemFont(ofSize: size)
    }
    private static let registered: Bool = {
        guard let u = Bundle.main.resourceURL?.appendingPathComponent("engraver/Bravura.otf") else { return false }
        return CTFontManagerRegisterFontsForURL(u as CFURL, .process, nil)
    }()
}

extension NSColor {
    func mixed(_ o: NSColor, _ t: CGFloat) -> NSColor { blended(withFraction: t, of: o) ?? self }
}

/// 居中写一行字。
func write(_ s: String, at p: CGPoint, _ size: CGFloat, _ color: NSColor, weight: NSFont.Weight = .regular, centered: Bool = true, maxWidth: CGFloat = .greatestFiniteMagnitude) {
    let a = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]), t = a.size()
    guard t.width <= maxWidth else { return }
    a.draw(at: CGPoint(x: centered ? p.x - t.width / 2 : p.x, y: p.y - t.height / 2))
}

func isBlack(_ midi: Int) -> Bool { [1, 3, 6, 8, 10].contains(midi % 12) }

/// 键盘几何：下落音符和键盘共用，保证上下对齐。横坐标以 0..1 表示。
struct KeyLayout: Equatable {
    let range: ClosedRange<Int>
    private let whites: [Int]
    var whiteWidth: CGFloat { 1 / CGFloat(whites.count) }
    static let blackHeight: CGFloat = 0.62
    // 真实琴键上，黑键并不都居中：两边的稍微靠外
    private static let shift: [Int: CGFloat] = [1: 0.6, 3: 0.4, 6: 0.64, 8: 0.5, 10: 0.36]

    init(_ r: ClosedRange<Int>) { range = r; whites = r.filter { !isBlack($0) } }

    func width(_ m: Int) -> CGFloat { isBlack(m) ? whiteWidth * 0.6 : whiteWidth }
    func left(_ m: Int) -> CGFloat {
        if !isBlack(m) { return CGFloat(whites.firstIndex(of: m) ?? 0) * whiteWidth }
        return CGFloat((whites.firstIndex(of: m - 1) ?? -1) + 1) * whiteWidth - width(m) * Self.shift[m % 12]!
    }
    func hit(_ x: CGFloat, _ y: CGFloat) -> Int? {
        if y < Self.blackHeight, let b = range.first(where: { isBlack($0) && x >= left($0) && x < left($0) + width($0) }) { return b }
        let i = Int(x / whiteWidth)
        return x >= 0 && whites.indices.contains(i) ? whites[i] : nil
    }

    /// 按音域取整八度，至少 minKeys 个键，放不下时用完整的 88 键。
    static func fitting(_ low: Int, _ high: Int, _ minKeys: Int = 36) -> KeyLayout {
        var a = low / 12 * 12, b = high / 12 * 12 + 11
        let center = Double(low + high) / 2
        while b - a + 1 < minKeys { if center - Double(a) < Double(b) - center { a -= 12 } else { b += 12 } }
        a = max(a, 21); b = min(b, 108)
        return b - a + 1 >= 80 ? KeyLayout(21...108) : KeyLayout(a...b)
    }
}

/// 钢琴键盘。可以用鼠标按，也可以用电脑键盘弹（见 ComputerKeys）。
final class KeyboardView: NSView {
    var layout: KeyLayout { didSet { needsDisplay = true } }
    let state: KeyboardState
    var showsNames = true, showsFingers = true
    var labels: [Int: String] = [:]
    var naming = Naming.letter
    var onDown: ((Int) -> Void)?, onUp: ((Int) -> Void)?
    private var held: Int?

    init(_ layout: KeyLayout, _ state: KeyboardState) {
        self.layout = layout; self.state = state
        super.init(frame: .zero)
        clipsToBounds = true
        state.onChange = { [weak self] in self?.needsDisplay = true }
        setAccessibilityElement(true); setAccessibilityLabel(loc("钢琴键盘"))
        setContentHuggingPriority(.required, for: .vertical)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private func key(_ e: NSEvent) -> Int? { let p = convert(e.locationInWindow, from: nil); return bounds.contains(p) ? layout.hit(p.x / bounds.width, p.y / bounds.height) : nil }
    private func move(to k: Int?) { guard k != held else { return }; if let h = held { onUp?(h) }; held = k; if let k { onDown?(k) } }
    override func mouseDown(with e: NSEvent) { move(to: key(e)) }
    override func mouseDragged(with e: NSEvent) { move(to: key(e)) }
    override func mouseUp(with e: NSEvent) { move(to: nil) }

    override func draw(_ dirty: NSRect) {
        Palette.hex(0x15181F).setFill(); bounds.fill()
        let s = state.snapshot()
        for m in layout.range where !isBlack(m) { draw(m, s.keys[m], s.hints[m]) }
        for m in layout.range where isBlack(m) { draw(m, s.keys[m], s.hints[m]) }
        Palette.hex(0x8C1D2B).setFill(); NSRect(x: 0, y: 0, width: bounds.width, height: 2.5).fill() // 键盘顶端的红绒条
    }

    private func draw(_ m: Int, _ k: KeyState, _ hint: (finger: String?, hand: Hand)?) {
        let black = isBlack(m), x = layout.left(m) * bounds.width, w = layout.width(m) * bounds.width, h = black ? bounds.height * KeyLayout.blackHeight : bounds.height
        let base = black ? Palette.hex(0x22252E) : Palette.hex(0xFDFCF9)
        let active: NSColor? = switch k { case .none: nil; case .user: Palette.hex(0x8A93A8); case .ok: Palette.ok; case .bad: Palette.bad; case .autoRight: Palette.right; case .autoLeft: Palette.left }
        (active ?? hint.map { base.mixed(Palette.of($0.hand), black ? 0.75 : 0.42) } ?? base).setFill()
        let gap: CGFloat = black ? 0 : 0.6, r: CGFloat = black ? 3 : 4
        NSBezierPath(roundedRect: NSRect(x: x + gap, y: -r, width: w - gap * 2, height: h + r - (active != nil ? 0 : 2)), xRadius: r, yRadius: r).fill()
        if black, active == nil { NSColor.white.withAlphaComponent(0.1).setFill(); NSBezierPath(roundedRect: NSRect(x: x + w * 0.14, y: 0, width: w * 0.72, height: h * 0.88), xRadius: r, yRadius: r).fill() }
        if let label = labels[m] ?? (showsFingers ? hint?.finger : nil), !label.isEmpty {
            write(label, at: CGPoint(x: x + w / 2, y: h - (black ? 14 : 36)), 15, black || active != nil ? .white : Palette.ink, weight: .bold, maxWidth: w * 1.6)
        }
        if !black, showsNames, w > 18 || m % 12 == 0 {
            // 八度编号对初学者没有用处，只把中央 C 单独标出来
            let size: CGFloat = w > 26 ? 12 : 9
            let full = loc("中央C"), fits = NSAttributedString(string: full, attributes: [.font: NSFont.systemFont(ofSize: size)]).size().width <= w - 2
            write(m == 60 && naming == .letter && fits ? full : naming.of(m), at: CGPoint(x: x + w / 2, y: h - 13), size, active != nil ? .white : Palette.hex(0x9A978E))
        }
    }
}

/// 用电脑键盘弹琴：A 行是白键、上面一行是黑键，Z / X 换八度。按物理键位，与输入法和键盘语言无关。
final class ComputerKeys {
    private static let codes: [UInt16: Int] = [0: 0, 13: 1, 1: 2, 14: 3, 2: 4, 3: 5, 17: 6, 5: 7, 16: 8, 4: 9, 32: 10, 38: 11, 40: 12, 31: 13, 37: 14, 35: 15, 41: 16, 39: 17]
    private(set) var base = 60
    private var held: [UInt16: Int] = [:]
    var onDown: (Int) -> Void = { _ in }, onUp: (Int) -> Void = { _ in }
    static let help = loc("没有琴时可以用电脑键盘弹：A S D F G H J K L 是白键，W E T Y U O P 是黑键，Z / X 低 / 高八度")

    /// 处理了就返回 true。
    func handle(_ e: NSEvent) -> Bool {
        guard e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        if e.type == .keyUp { if let m = held.removeValue(forKey: e.keyCode) { onUp(m); return true }; return false }
        if e.keyCode == 6 || e.keyCode == 7 { if !e.isARepeat { releaseAll(); base = min(max(base + (e.keyCode == 6 ? -12 : 12), 24), 96) }; return true }
        guard let i = Self.codes[e.keyCode] else { return false }
        if !e.isARepeat, held[e.keyCode] == nil, base + i <= 108 { held[e.keyCode] = base + i; onDown(base + i) }
        return true
    }
    func releaseAll() { held.values.forEach(onUp); held = [:] }
}

/// 下落音符。音符落到底边的时刻就是该按下的时刻。
final class NoteFallView: NSView {
    private let controller: PracticeController
    var layout: KeyLayout { didSet { needsDisplay = true } }
    var showsFingers = true
    private let notes: [PerfNote], longest: Double
    private var link: CADisplayLink?
    private var drawn = -1e9

    init(_ c: PracticeController, _ l: KeyLayout) {
        controller = c; layout = l
        notes = c.timeline.notes.enumerated().sorted { ($0.element.startMs, $0.offset) < ($1.element.startMs, $1.offset) }.map(\.element)
        longest = notes.map { $0.endMs - $0.startMs }.max() ?? 0
        super.init(frame: .zero)
        clipsToBounds = true // 系统默认不裁剪，长音符会画到上面的曲谱里
        setAccessibilityElement(true); setAccessibilityLabel(loc("下落音符"))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate(); link = nil
        if window != nil { link = displayLink(target: self, selector: #selector(frameTick)); link?.add(to: .main, forMode: .common) }
    }
    @objc private func frameTick() { let p = controller.position; if p != drawn { needsDisplay = true } }

    override func draw(_ dirty: NSRect) {
        let position = controller.position
        drawn = position
        Palette.hex(0x1B2130).setFill(); bounds.fill()
        // 速度越慢，同样高度容纳的曲谱时间越短，看起来下落速度保持一致
        let window = 3600 * min(max(controller.speed, 0.4), 1), scale = bounds.height / window
        for m in layout.range where m % 12 == 0 || m % 12 == 5 {
            NSColor.white.withAlphaComponent(m % 12 == 0 ? 0.12 : 0.05).setFill(); NSRect(x: layout.left(m) * bounds.width, y: 0, width: 1, height: bounds.height).fill()
        }
        for pm in controller.timeline.measures where pm.startMs >= position - 50 && pm.startMs <= position + window {
            let y = bounds.height - (pm.startMs - position) * scale
            NSColor.white.withAlphaComponent(0.22).setFill(); NSRect(x: 0, y: y, width: bounds.width, height: 1).fill()
            write("\(pm.written.number)", at: CGPoint(x: 8, y: y - 9), 11, .white.withAlphaComponent(0.45), centered: false)
        }
        var lo = 0, hi = notes.count
        while lo < hi { let mid = (lo + hi) / 2; if notes[mid].startMs < position - longest { lo = mid + 1 } else { hi = mid } }
        for n in notes[lo...] {
            if n.startMs > position + window { break }
            if n.endMs < position { continue }
            let black = isBlack(n.midi), x = layout.left(n.midi) * bounds.width, w = layout.width(n.midi) * bounds.width
            let bottom = bounds.height - (n.startMs - position) * scale, top = bounds.height - (n.endMs - position) * scale + 2, h = max(bottom - top, 6)
            var c = Palette.of(n.hand)
            if black { c = c.mixed(.black, 0.22) }
            c.withAlphaComponent(controller.hands.contains(n.hand) ? 1 : 0.35).setFill()
            let inset = black ? 0 : w * 0.06
            NSBezierPath(roundedRect: NSRect(x: x + inset, y: bottom - h, width: w - inset * 2, height: h), xRadius: 5, yRadius: 5).fill()
            if showsFingers, let f = n.shownFinger, h > 20 { write(f, at: CGPoint(x: x + w / 2, y: bottom - 12), 13, .white, weight: .bold, maxWidth: w) }
        }
    }
}

/// 课程和识谱练习用的小五线谱，只画几个音。
final class StaffView: NSView {
    var midis: [Int] = [] { didSet { needsDisplay = true } }
    var colors: [Int: NSColor] = [:] { didSet { needsDisplay = true } }
    var chord = false, names = false
    var treble: Bool? { didSet { needsDisplay = true } }
    convenience init(_ midis: [Int], treble: Bool? = nil, chord: Bool = false, names: Bool = false) { self.init(frame: .zero); self.midis = midis; self.treble = treble; self.chord = chord; self.names = names }
    override var isFlipped: Bool { true }

    override func draw(_ dirty: NSRect) { Self.draw(in: bounds, midis, colors: colors, treble: treble, chord: chord, names: names) }

    static func draw(in r: NSRect, _ midis: [Int], colors: [Int: NSColor] = [:], treble: Bool?, chord: Bool, names: Bool) {
        let ink = NSColor.labelColor
        let high = treble ?? (midis.isEmpty || Double(midis.reduce(0, +)) / Double(midis.count) > 56)
        let space = r.height / 13, bottom = r.midY + space * 2, font = Palette.music(space * 4)
        func glyph(_ s: String, _ x: CGFloat, _ y: CGFloat, _ c: NSColor) {
            // draw(at:) 以行框左上角定位，换算成基线
            NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: c]).draw(with: NSRect(x: x, y: y, width: 0, height: 0), options: [])
        }
        func line(_ x0: CGFloat, _ x1: CGFloat, _ y: CGFloat, _ w: CGFloat) { NSColor.secondaryLabelColor.setFill(); NSRect(x: x0, y: y - w / 2, width: x1 - x0, height: w).fill() }
        for i in 0...4 { line(r.minX, r.maxX, bottom - CGFloat(i) * space, max(space * 0.11, 1)) }
        glyph(high ? "\u{E050}" : "\u{E062}", r.minX + space * 0.8, bottom - space * (high ? 1 : 3), ink)
        // 音级位置：最下面一条线为 0，每级半个间
        let base = high ? 4 * 7 + 2 : 2 * 7 + 4, start = r.minX + space * 5.5
        let gap = midis.count <= 1 || chord ? 0 : min((r.maxX - start - space * 2) / CGFloat(midis.count), space * 6)
        for (i, m) in midis.enumerated() {
            let s = spell(m, guessTpc(m, 0)), step = s.octave * 7 + Array("CDEFGAB").firstIndex(of: s.step)! - base
            let y = bottom - CGFloat(step) * space / 2, x = midis.count == 1 || chord ? (start + r.maxX - space * 2) / 2 : start + gap * CGFloat(i), c = colors[m] ?? ink
            for l in stride(from: -2, through: step, by: -2) { line(x - space * 0.45, x + space * 1.65, bottom - CGFloat(l) * space / 2, space * 0.16) }
            for l in stride(from: 10, through: step, by: 2) { line(x - space * 0.45, x + space * 1.65, bottom - CGFloat(l) * space / 2, space * 0.16) }
            glyph("\u{E0A4}", x, y, c)
            if s.alter != 0 { glyph(s.alter > 0 ? "\u{E262}" : "\u{E260}", x - space * 1.3, y, c) }
            if !chord {
                let up = step < 4, sx = up ? x + space * 1.12 : x + space * 0.06
                c.setFill(); NSRect(x: sx - space * 0.065, y: up ? y - space * 3.5 : y, width: space * 0.13, height: space * 3.5).fill()
            }
            if names { write(String(s.step), at: CGPoint(x: x + space * 0.6, y: r.maxY - 10), 14, .secondaryLabelColor) }
        }
    }
}

/// 课程插图，全部现画，画在白底卡片上，不随深浅色变化。
final class LessonPictureView: NSView {
    private let picture: PracticeKit.Picture
    init(_ p: PracticeKit.Picture) { picture = p; super.init(frame: .zero); wantsLayer = true; clipsToBounds = true; layer?.cornerRadius = 12; layer?.backgroundColor = Palette.paper.cgColor; setAccessibilityElement(true); setAccessibilityLabel(loc("插图")) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    private let skin = Palette.hex(0xF4E2CE), ink = Palette.ink

    /// 在画布中央取宽高比为 ratio 的最大区域。
    private func center(_ ratio: CGFloat) -> NSRect { let b = bounds.insetBy(dx: 16, dy: 16), w = min(b.width, b.height * ratio), h = w / ratio; return NSRect(x: b.midX - w / 2, y: b.midY - h / 2, width: w, height: h) }

    override func draw(_ dirty: NSRect) {
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
            let b = bounds.insetBy(dx: 16, dy: 16)
            switch picture {
            case .rightFingers: hand(center(0.95), false)
            case .leftFingers: hand(center(0.95), true)
            case .bothHands:
                let w = min(b.width / 2.1, b.height * 0.92), y = b.midY - w * 0.51
                hand(NSRect(x: b.midX - w * 1.03, y: y, width: w, height: w), true); hand(NSRect(x: b.midX + w * 0.03, y: y, width: w, height: w), false)
            case .handShape: handShape(center(1.35))
            case .posture: posture(center(1.25))
            case .grandStaff:
                let h = b.height / 2
                write(loc("右手"), at: CGPoint(x: b.minX, y: b.minY + 10), 14, Palette.right, weight: .bold, centered: false)
                StaffView.draw(in: NSRect(x: b.minX, y: b.minY + 14, width: b.width, height: h - 18), [60, 64, 67], treble: true, chord: false, names: false)
                write(loc("左手"), at: CGPoint(x: b.minX, y: b.midY + 10), 14, Palette.left, weight: .bold, centered: false)
                StaffView.draw(in: NSRect(x: b.minX, y: b.midY + 14, width: b.width, height: h - 18), [48, 52, 55], treble: false, chord: false, names: false)
            case .noteValues, .eighths, .dotted: values(b)
            }
        }
    }

    private func stroke(_ p: NSBezierPath, _ c: NSColor, _ w: CGFloat, dash: [CGFloat]? = nil) {
        p.lineWidth = w; p.lineCapStyle = dash == nil ? .round : .butt; p.lineJoinStyle = .round
        if let dash { p.setLineDash(dash, count: dash.count, phase: 0) }
        c.setStroke(); p.stroke()
    }
    private func path(_ p: [CGPoint]) -> NSBezierPath { let b = NSBezierPath(); b.move(to: p[0]); p.dropFirst().forEach(b.line); return b }
    private func dot(_ c: CGPoint, _ r: CGFloat, _ color: NSColor) { color.setFill(); NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)).fill() }

    /// 俯视的手，手指用圆头粗线画，指尖标编号。
    private func hand(_ r: NSRect, _ left: Bool) {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + r.width * (left ? 1 - x : x), y: r.minY + r.height * y) }
        let u = r.width, o = u * 0.012
        let fingers: [(CGPoint, CGPoint, CGFloat)] = [(at(0.34, 0.72), at(0.11, 0.50), 0.125), (at(0.37, 0.52), at(0.31, 0.20), 0.112), (at(0.505, 0.50), at(0.50, 0.11), 0.116), (at(0.635, 0.52), at(0.68, 0.17), 0.110), (at(0.755, 0.58), at(0.865, 0.32), 0.096)]
        let a = at(0.29, 0.52), b = at(0.80, 0.92), palm = NSBezierPath(roundedRect: NSRect(x: min(a.x, b.x), y: a.y, width: abs(a.x - b.x), height: b.y - a.y), xRadius: u * 0.15, yRadius: u * 0.15)
        for f in fingers { stroke(path([f.0, f.1]), ink, u * f.2 + o * 2) }
        stroke(palm, ink, o * 2)
        for f in fingers { stroke(path([f.0, f.1]), skin, u * f.2) }
        skin.setFill(); palm.fill()
        for (i, f) in fingers.enumerated() { dot(f.1, u * 0.058, left ? Palette.left : Palette.right); write("\(i + 1)", at: f.1, 18, .white, weight: .bold) }
        write(left ? loc("左手") : loc("右手"), at: at(0.545, 0.74), 18, ink, weight: .bold)
    }

    /// 侧面看手型：手指弯曲，手心像握着球，手腕放平。
    private func handShape(_ r: NSRect) {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * y) }
        let u = r.height, key = NSBezierPath(roundedRect: NSRect(origin: at(0.06, 0.80), size: CGSize(width: r.width * 0.88, height: u * 0.10)), xRadius: u * 0.02, yRadius: u * 0.02)
        NSColor.white.setFill(); key.fill(); stroke(key, ink, u * 0.01)
        let arm = path([at(0.97, 0.47), at(0.70, 0.46), at(0.54, 0.40)])
        let finger = NSBezierPath(); finger.move(to: at(0.54, 0.40)); finger.curve(to: at(0.265, 0.73), controlPoint1: at(0.42, 0.30), controlPoint2: at(0.29, 0.38))
        let thumb = NSBezierPath(); thumb.move(to: at(0.60, 0.52)); thumb.curve(to: at(0.42, 0.74), controlPoint1: at(0.547, 0.613), controlPoint2: at(0.487, 0.687))
        let parts: [(NSBezierPath, CGFloat)] = [(arm, 0.17), (finger, 0.095), (thumb, 0.085)]
        for (p, t) in parts { stroke(p, ink, u * (t + 0.022)) }
        for (p, t) in parts { stroke(p, skin, u * t) }
        let dash = [u * 0.025, u * 0.02], c = at(0.435, 0.575), k = u * 0.115
        stroke(NSBezierPath(ovalIn: NSRect(x: c.x - k, y: c.y - k, width: k * 2, height: k * 2)), Palette.amber, u * 0.012, dash: dash)
        write(loc("球"), at: c, 15, Palette.hex(0x8A5A12), weight: .bold)
        stroke(path([at(0.62, 0.345), at(0.97, 0.345)]), Palette.ok, u * 0.012, dash: dash)
        write(loc("手腕放平"), at: at(0.80, 0.27), 15, Palette.ok, weight: .bold); write(loc("指尖触键"), at: at(0.14, 0.68), 15, Palette.right, weight: .bold)
    }

    /// 侧面看坐姿。
    private func posture(_ r: NSRect) {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * y) }
        let u = r.height
        func box(_ c: NSColor, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) { c.setFill(); NSBezierPath(roundedRect: NSRect(origin: at(x, y), size: CGSize(width: r.width * w, height: u * h)), xRadius: u * 0.015, yRadius: u * 0.015).fill() }
        func limb(_ c: NSColor, _ t: CGFloat, _ p: CGPoint...) { stroke(path(p), c, u * t) }
        let wood = Palette.hex(0xB08A5B), cloth = Palette.hex(0x5B79B8)
        box(ink, 0.03, 0.34, 0.15, 0.60); box(ink, 0.16, 0.545, 0.19, 0.05); box(.white, 0.185, 0.53, 0.16, 0.022)
        box(wood, 0.575, 0.672, 0.24, 0.045); limb(wood, 0.022, at(0.61, 0.72), at(0.60, 0.94)); limb(wood, 0.022, at(0.785, 0.72), at(0.795, 0.94))
        limb(Palette.hex(0x3B4663), 0.085, at(0.645, 0.64), at(0.445, 0.66), at(0.455, 0.90)); limb(ink, 0.045, at(0.455, 0.925), at(0.385, 0.93))
        limb(cloth, 0.12, at(0.645, 0.61), at(0.63, 0.33)); limb(skin, 0.05, at(0.625, 0.27), at(0.622, 0.21))
        dot(at(0.62, 0.165), u * 0.080, ink); dot(at(0.62, 0.165), u * 0.070, skin)
        limb(Palette.hex(0x425E9E), 0.058, at(0.63, 0.33), at(0.585, 0.515)); limb(skin, 0.042, at(0.585, 0.515), at(0.33, 0.505))
        stroke(path([at(0.20, 0.515), at(0.93, 0.515)]), Palette.ok, u * 0.008, dash: [u * 0.022, u * 0.018])
        write(loc("手肘和琴键同高"), at: at(0.86, 0.465), 15, Palette.ok, weight: .bold); write(loc("背挺直"), at: at(0.79, 0.33), 15, Palette.right, weight: .bold)
        write(loc("只坐前半部分"), at: at(0.91, 0.69), 15, Palette.right, weight: .bold); write(loc("双脚平放"), at: at(0.30, 0.87), 15, Palette.right, weight: .bold)
    }

    /// 时值：左边音符，右边用色块表示占几拍。
    private func values(_ r: NSRect) {
        let rows: [(String, String, CGFloat)] = switch picture {
        case .eighths: [("\u{E1D5}", loc("四分音符"), 1), ("\u{E1D7}", loc("八分音符"), 0.5), ("\u{E1D7}", "", 0.5)]
        case .dotted: [("\u{E1D5}\u{2009}\u{E1E7}", loc("附点四分音符"), 1.5), ("\u{E1D7}", loc("八分音符"), 0.5)]
        default: [("\u{E1D5}", loc("四分音符"), 1), ("\u{E1D3}", loc("二分音符"), 2), ("\u{E1D2}", loc("全音符"), 4)]
        }
        let beats = picture == .noteValues ? 4 : 2, h = min(r.height / CGFloat(rows.count + 1), r.width * 0.2), top = r.midY - h * CGFloat(rows.count + 1) / 2, x0 = r.minX + r.width * 0.42, unit = r.width * 0.55 / CGFloat(beats)
        for b in 0...beats { Palette.line.setFill(); NSRect(x: x0 + unit * CGFloat(b), y: top + h * 0.7, width: 1, height: h * (CGFloat(rows.count) + 0.15)).fill() }
        for b in 0..<beats { write([loc("一‖数拍子"), loc("二‖数拍子"), loc("三‖数拍子"), loc("四‖数拍子")][b], at: CGPoint(x: x0 + unit * (CGFloat(b) + (beats == 2 ? 0.25 : 0.5)), y: top + h * 0.35), 15, ink, weight: .bold) }
        if beats == 2 { for b in 0..<2 { write(loc("和‖数拍子"), at: CGPoint(x: x0 + unit * (CGFloat(b) + 0.75), y: top + h * 0.35), 15, Palette.muted, weight: .bold) } }
        var start: CGFloat = 0
        for (i, row) in rows.enumerated() {
            let y = top + h * (CGFloat(i) + 1.25)
            NSAttributedString(string: row.0, attributes: [.font: Palette.music(h * 0.85), .foregroundColor: ink]).draw(with: NSRect(x: r.minX + r.width * 0.03, y: y + h * 0.28, width: 0, height: 0), options: [])
            if !row.1.isEmpty { write(row.1, at: CGPoint(x: r.minX + r.width * 0.19, y: y), 15, ink, centered: false) }
            // 时值图里各行从头比较长短；八分音符和附点按实际先后摆放
            let at = picture == .noteValues || (picture == .eighths && i == 0) ? 0 : picture == .eighths ? CGFloat(i - 1) * 0.5 : start
            Palette.right.setFill(); NSBezierPath(roundedRect: NSRect(x: x0 + unit * at + 2, y: y - h * 0.2, width: unit * row.2 - 4, height: h * 0.4), xRadius: h * 0.1, yRadius: h * 0.1).fill()
            start += row.2
        }
    }
}
