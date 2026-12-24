import AppKit
import PracticeKit
import UserNotifications

/// 每日练习提醒。提前排好最近七天的通知，程序没开着也能提醒；当天练够就撤掉当天那条。
@MainActor
enum Reminder {
    private static let prefix = "daily-"
    private static var last = ""

    /// 进度或设置变了之后调用；内容没变就什么也不做。
    static func refresh() {
        let s = Store.shared, center = UNUserNotificationCenter.current(), days = (0..<7).map { Calendar.current.date(byAdding: .day, value: $0, to: Date())! }
        guard let at = s.prefs.reminderAt else {
            if last != "off" { last = "off"; center.removePendingNotificationRequests(withIdentifiers: ids(days)) }
            return
        }
        let enough = s.minutes(on: Date()) >= s.dailyGoal, next = s.plan.flatMap { p in p.items.first { !p.done.contains($0.key) }?.title }
        let key = "\(at)|\(enough)|\(s.streak)|\(next ?? "")|\(Store.key())"
        guard key != last else { return }
        last = key
        center.removePendingNotificationRequests(withIdentifiers: ids(days))
        for (i, d) in days.enumerated() where !(i == 0 && enough) {
            var c = Calendar.current.dateComponents([.year, .month, .day], from: d); c.hour = at / 60; c.minute = at % 60
            guard let date = Calendar.current.date(from: c), date > Date() else { continue }
            let n = UNMutableNotificationContent()
            n.title = i == 0 && s.streak > 0 ? loc("已经连续练了 \(s.streak) 天，今天也弹一会儿？") : loc("今天弹几分钟琴？")
            n.body = i == 0 && next != nil ? loc("接下来：\(next!)") : loc("五分钟也算数")
            center.add(UNNotificationRequest(identifier: prefix + Store.key(d), content: n, trigger: UNCalendarNotificationTrigger(dateMatching: c, repeats: false)))
        }
    }
    private static func ids(_ days: [Date]) -> [String] { days.map { prefix + Store.key($0) } }

    static func turnOn(_ minute: Int, _ done: @escaping (Bool) -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
            DispatchQueue.main.async { if ok { Store.shared.prefs.reminderAt = minute; refresh() }; done(ok) }
        }
    }
}

/// 延迟校准：跟着“嗒”声敲琴键，量出固定的延迟。
@MainActor
final class CalibrateWindowController: NSWindowController, NSWindowDelegate {
    static let shared = CalibrateWindowController()
    private let beats = 12, gap = 0.7
    private let dots = NSStackView(), note = label(" ", .title3), start = ActionButton(loc("开始")) { CalibrateWindowController.shared.run() }
    private var input: KeyInput?, clicks: [Double] = [], presses: [Double] = [], round = 0, computer = ComputerKeys()

    private final class KeyWindow: NSWindow {
        var onKey: ((NSEvent) -> Bool)?
        override func sendEvent(_ e: NSEvent) { if e.type == .keyDown || e.type == .keyUp, onKey?(e) == true { return }; super.sendEvent(e) }
    }

    private init() {
        let w = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 280), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init(window: w)
        w.title = loc("校准延迟"); w.isReleasedWhenClosed = false; w.delegate = self; w.center()
        for _ in 0..<beats { dots.addArrangedSubview(symbol("circle.fill", 15, .tertiaryLabelColor)) }
        let s = NSStackView(views: [label(loc("跟着“嗒”声敲琴键"), .title1, bold: true), wrapped(loc("每听到一声就按一次键，哪个键都行，一共 \(beats) 下。会据此校正跟拍评分。请用平时练习的那台琴来测。"), width: 420), dots, note, row([start, ActionButton(loc("关闭")) { [weak self] in self?.close() }])])
        s.orientation = .vertical; s.spacing = 16
        w.contentView!.fill(s, NSEdgeInsets(top: 28, left: 40, bottom: 24, right: 40))
        w.onKey = { [weak self] in self?.computer.handle($0) ?? false }
        computer.onDown = { [weak self] in self?.input?.touchDown($0) }; computer.onUp = { [weak self] in self?.input?.touchUp($0) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func showWindow(_ s: Any?) {
        MidiHub.shared.start()
        let i = KeyInput(); input = i
        i.onKey = { [weak self] _ in self?.presses.append(ProcessInfo.processInfo.systemUptime); return nil }
        note.stringValue = " "; start.title = loc("开始"); start.isEnabled = true; light(0)
        super.showWindow(s)
    }
    func windowWillClose(_ n: Notification) { round += 1; input?.close(); input = nil }

    private func light(_ n: Int) { for (i, v) in dots.arrangedSubviews.enumerated() { (v as? NSImageView)?.contentTintColor = i < n ? Palette.right : .tertiaryLabelColor } }

    private func run() {
        round += 1; clicks = []; presses = []; note.stringValue = loc("先听几声，找到节奏再敲"); note.textColor = .secondaryLabelColor; start.isEnabled = false
        let mine = round, t0 = ProcessInfo.processInfo.systemUptime + 0.6
        for i in 0..<beats {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6 + Double(i) * gap) { [weak self] in
                guard let self, self.round == mine else { return }
                PianoSynth.shared.click(i % 4 == 0); self.clicks.append(ProcessInfo.processInfo.systemUptime); self.light(i + 1)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (t0 - ProcessInfo.processInfo.systemUptime) + Double(beats) * gap) { [weak self] in if self?.round == mine { self?.finish() } }
    }

    private func finish() {
        // 前三拍用来找感觉，不计入
        let heard = clicks.dropFirst(3), deltas = presses.compactMap { p in heard.min { abs($0 - p) < abs($1 - p) }.map { (p - $0) * 1000 } }.filter { abs($0) < gap * 500 }
        if let ms = latencyFrom(deltas) { Store.shared.prefs.latencyMs = ms; note.stringValue = loc("校准好了：\(ms) 毫秒"); note.textColor = Palette.ok } else { note.stringValue = loc("这次节奏不太稳，再试一次"); note.textColor = Palette.bad }
        start.title = loc("再测一次"); start.isEnabled = true; light(0)
    }
}
