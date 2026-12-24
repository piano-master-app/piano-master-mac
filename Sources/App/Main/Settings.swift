import AppKit
import PracticeKit

/// 设置窗口。
@MainActor
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()
    private let body = NSStackView()
    private init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 560), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init(window: w)
        w.title = loc("设置"); w.isReleasedWhenClosed = false
        body.orientation = .vertical; body.alignment = .leading; body.spacing = 10
        w.contentView!.fill(body, NSEdgeInsets(top: 20, left: 28, bottom: 24, right: 28))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func showWindow(_ s: Any?) { rebuild(); window?.layoutIfNeeded(); if window?.isVisible == false { window?.center() }; SelfTestHook.present(window!) }

    @objc private func pickTime(_ p: NSDatePicker) { let c = Calendar.current.dateComponents([.hour, .minute], from: p.dateValue); Store.shared.prefs.reminderAt = c.hour! * 60 + c.minute!; Reminder.refresh() }

    private func rebuild() {
        let s = Store.shared
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }
        func title(_ t: String) { if !body.arrangedSubviews.isEmpty { body.setCustomSpacing(20, after: body.arrangedSubviews.last!) }; body.addArrangedSubview(label(t, .headline)) }
        func line(_ name: String, _ v: NSView...) { let l = label(name); l.alignment = .right; l.widthAnchor.constraint(equalToConstant: 110).isActive = true; body.addArrangedSubview(row([l] + v, spacing: 12)) }
        func note(_ t: String) { let l = label(t, .callout, .secondaryLabelColor); l.preferredMaxLayoutWidth = 370; let gap = NSView(); gap.widthAnchor.constraint(equalToConstant: 110).isActive = true; body.addArrangedSubview(row([gap, l], spacing: 12)) }
        func check(_ t: String, _ on: Bool, _ f: @escaping (Bool) -> Void) -> CheckBox { CheckBox(t, on, f) }

        title(loc("学习（和平板共用）"))
        line(loc("起点"), SegmentsView(Level.allCases, s.level, \.label) { s.level = $0 })
        line(loc("每天练习"), SegmentsView([5, 10, 15, 20, 30, 45, 60], s.dailyGoal, { "\($0)" }) { s.dailyGoal = $0 }, label(loc("分钟"), .body, .secondaryLabelColor))
        line(loc("音名写法"), SegmentsView(Naming.allCases, s.naming, \.label) { s.naming = $0 })
        line(loc("推荐指法"), SegmentsView(FingerMode.allCases, s.fingerMode, \.label) { s.fingerMode = $0 })
        line(loc("琴键提示"), SegmentsView(HintMode.allCases, s.hintMode, \.label) { s.hintMode = $0 })
        line(loc("显示"), column([check(loc("键盘上显示音名"), s.showNoteNames) { s.showNoteNames = $0 }, check(loc("五线谱音符旁标音名"), s.namesOnScore) { s.namesOnScore = $0 }], spacing: 6))

        let time = NSDatePicker(); time.datePickerElements = .hourMinute; time.datePickerStyle = .textFieldAndStepper; time.target = self; time.action = #selector(pickTime)
        let at = s.prefs.reminderAt ?? 19 * 60 + 30
        time.dateValue = Calendar.current.date(bySettingHour: at / 60, minute: at % 60, second: 0, of: Date())!; time.isEnabled = s.prefs.reminderAt != nil
        let hint = label(loc("没有通知权限，请在系统设置 › 通知里允许 Piano Master"), .callout, .systemRed); hint.isHidden = true
        line(loc("每日提醒"), check(loc("当天没练够时提醒"), s.prefs.reminderAt != nil) { on in
            if on { Reminder.turnOn(at) { ok in time.isEnabled = ok; hint.isHidden = ok } } else { s.prefs.reminderAt = nil; time.isEnabled = false; Reminder.refresh() }
        }, time)
        body.addArrangedSubview(hint)

        let choice = Language.chosen
        line(loc("语言"), SegmentsView([nil] + Lang.all.map { $0.code as String? }, choice, { c in c == nil ? loc("跟随系统") : Lang.all.first { $0.code == c }!.name }) { Language.choose($0) })

        title(loc("钢琴（只用于这台 Mac）"))
        line(loc("声音"), column([check(loc("由电脑发出我弹的声音"), s.prefs.monitorMidi) { s.prefs.monitorMidi = $0 }, check(loc("试听和伴奏由电钢琴发声"), s.prefs.playOnInstrument) { s.prefs.playOnInstrument = $0 }], spacing: 6))
        note(loc("电钢琴自己会响，第一项通常不用开；接没有声音的 MIDI 键盘时打开。第二项要电钢琴支持双向 MIDI。"))
        line(loc("延迟补偿"), SliderField(Double(s.prefs.latencyMs), 0...150, 5, loc(" 毫秒")) { s.prefs.latencyMs = Int($0) }, ActionButton(loc("测一下…")) { CalibrateWindowController.shared.showWindow(nil) })
        note(loc("跟拍时总被判“偏晚”就调大。"))
        line(loc("钢琴音量"), SliderField(s.prefs.volume * 100, 0...100, 1, "%") { s.prefs.volume = $0 / 100 })
        line(loc("节拍器音量"), SliderField(s.prefs.clickVolume * 100, 0...100, 1, "%") { s.prefs.clickVolume = $0 / 100 })
        line("", ActionButton(loc("连接钢琴…")) { ConnectWindowController.shared.showWindow(nil) }, ActionButton(loc("和平板互通…")) { PadWindowController.shared.showWindow(nil) })
    }
}

final class CheckBox: NSButton {
    private var run: (Bool) -> Void = { _ in }
    convenience init(_ t: String, _ on: Bool, _ f: @escaping (Bool) -> Void) { self.init(checkboxWithTitle: t, target: nil, action: nil); run = f; state = on ? .on : .off; target = self; action = #selector(fire) }
    @objc private func fire() { run(state == .on) }
}

final class SliderField: NSStackView {
    private let slider = NSSlider(), text = label(""), step: Double, unit: String, run: (Double) -> Void
    init(_ v: Double, _ r: ClosedRange<Double>, _ step: Double, _ unit: String, _ f: @escaping (Double) -> Void) {
        self.step = step; self.unit = unit; run = f
        super.init(frame: .zero)
        slider.minValue = r.lowerBound; slider.maxValue = r.upperBound; slider.doubleValue = v; slider.target = self; slider.action = #selector(fire); slider.widthAnchor.constraint(equalToConstant: 220).isActive = true
        orientation = .horizontal; spacing = 10; addArrangedSubview(slider); addArrangedSubview(text); show(v)
    }
    required init?(coder: NSCoder) { fatalError() }
    private func show(_ v: Double) { text.stringValue = "\(Int(v.rounded()))\(unit)" }
    @objc private func fire() { let v = (slider.doubleValue / step).rounded() * step; show(v); run(v) }
}

/// 连琴向导：插线 → 自动识别 → 按键确认 → 确认由谁发声。每一步都看得到进展。
@MainActor
final class ConnectWindowController: NSWindowController, NSWindowDelegate {
    static let shared = ConnectWindowController()
    private let body = NSStackView()
    private var input: KeyInput?, last: Int?, sound: Bool?
    private init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 520), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init(window: w)
        w.title = loc("连接钢琴"); w.isReleasedWhenClosed = false; w.delegate = self; w.center()
        body.orientation = .vertical; body.alignment = .leading; body.spacing = 14
        w.contentView!.fill(body, NSEdgeInsets(top: 22, left: 28, bottom: 22, right: 28))
        MidiHub.shared.onChange.append { [weak self] in if MidiHub.shared.devices.isEmpty { self?.last = nil }; self?.rebuild() }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func showWindow(_ s: Any?) {
        MidiHub.shared.start()
        last = nil; sound = nil
        let i = KeyInput(); input = i
        i.onKey = { [weak self] k in self?.last = k; self?.rebuild(); return nil }
        rebuild(); SelfTestHook.present(window!)
    }
    func windowWillClose(_ n: Notification) { input?.close(); input = nil }

    private func rebuild() {
        guard input != nil else { return }
        let s = Store.shared, devices = MidiHub.shared.devices, connected = !devices.isEmpty
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }
        func step(_ n: Int, _ title: String, _ ok: Bool, _ more: NSView...) {
            let text = column([label(title, .title3, bold: true)] + more, spacing: 6)
            let line = row([symbol(ok ? "checkmark.circle.fill" : "\(n).circle", 22, ok ? Palette.ok : .secondaryLabelColor, ok ? loc("完成") : nil), text], spacing: 12); line.alignment = .top
            body.addArrangedSubview(line)
        }
        func note(_ t: String) -> NSTextField { let l = label(t, .body, .secondaryLabelColor); l.preferredMaxLayoutWidth = 500; return l }
        step(1, loc("用 USB 线把琴接到 Mac"), connected, note(loc("琴上通常是方形接口，旁边写着 USB TO HOST。接好后把琴的电源打开。\n蓝牙 MIDI 琴请先在“音频 MIDI 设置”里连接。")))
        step(2, connected ? loc("已识别：\(devices.map(\.name).joined(separator: loc("、")))") : loc("等待识别…"), connected, note(connected ? "" : loc("插上后几秒内会自动出现。没反应就换一根能传数据的线，或者把琴的电源关掉再打开。")))
        step(3, last.map { loc("收到了，你按的是 \(s.naming.of($0))") } ?? loc("在琴上随便按一个键"), last != nil)
        if last != nil, connected {
            if let sound { step(4, sound ? loc("声音由琴发出") : loc("声音由电脑发出"), true, note(sound ? "" : loc("再按几个键试试，电脑会发出琴声。还是没有的话，请调大电脑音量。"))) } else {
                step(4, loc("刚才听到声音了吗？"), false, row([ActionButton(loc("听到了")) { [weak self] in s.prefs.monitorMidi = false; self?.pick(true) }, ActionButton(loc("没有声音")) { [weak self] in s.prefs.monitorMidi = true; self?.pick(false) }]))
            }
        }
        body.addArrangedSubview(note(loc("没有琴也能用：练习时可以用鼠标点屏幕上的键盘，或者用电脑键盘弹。\n\(ComputerKeys.help)。")))
        body.addArrangedSubview(primary(connected ? loc("完成") : loc("先不连接")) { [weak self] in self?.close() })
    }
    private func pick(_ s: Bool) {
        sound = s
        // 换了发声方式，重新接收按键
        input?.close(); let i = KeyInput(); input = i; i.onKey = { [weak self] k in self?.last = k; return nil }
        rebuild()
    }
}

/// 第一次打开：从平板同步过数据的，说明已经在用了，不再问。
@MainActor
enum Onboarding {
    private static var window: NSWindow?
    static func begin() {
        let s = Store.shared
        if !s.progress.lessons.isEmpty || !s.progress.pieces.isEmpty || s.setting("level") != nil { s.prefs.onboarded = true; return }
        guard window == nil else { return }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window = w
        w.isReleasedWhenClosed = false
        question(w, loc("你弹过钢琴吗？"), loc("用来决定从哪里开始，以后随时可以改。"), Level.allCases.map { l in (tr(l.label), tr(l.note), { s.level = l; minutes(w) }) })
        MainWindowController.shared.window?.beginSheet(w)
    }
    private static func minutes(_ w: NSWindow) {
        let s = Store.shared
        question(w, loc("每天想练多久？"), loc("刚开始宁可短一点，天天练比一次练很久更有效。"), [(5, loc("先养成习惯")), (10, loc("每天学一点新东西")), (15, loc("热身、复习、新课都有")), (30, loc("想学得快一些"))].map { m, note in
            (loc("\(m) 分钟"), note, { s.dailyGoal = m; finish(w); if MidiHub.shared.devices.isEmpty { ConnectWindowController.shared.showWindow(nil) } })
        })
    }
    private static func finish(_ w: NSWindow) { Store.shared.prefs.onboarded = true; MainWindowController.shared.window?.endSheet(w); window = nil }

    private static func question(_ w: NSWindow, _ title: String, _ note: String, _ choices: [(String, String, () -> Void)]) {
        let cards = choices.map { t, n, f in CardView(row([label(t, .title3, bold: true), spacer(), label(n, .body, .secondaryLabelColor)]), inset: 16, name: t, f) as NSView }
        let v = NSView()
        v.fill(stack([label(title, .largeTitle, bold: true), label(note, .body, .secondaryLabelColor)] + cards + [row([ActionButton(loc("和平板同步，接着用平板上的进度")) { finish(w); PadWindowController.shared.showWindow(nil) }, spacer(), ActionButton(loc("跳过")) { finish(w) }])], spacing: 12), NSEdgeInsets(top: 28, left: 32, bottom: 24, right: 32))
        w.contentView = v
    }
}
