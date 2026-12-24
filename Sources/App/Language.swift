import AppKit
import PracticeKit

/// 界面语言。用系统自己的机制：和“系统设置 › 语言与地区 › 应用程序”里选的是同一项，打开文件的窗口等系统界面也跟着换。
enum Language {
    private static let key = "AppleLanguages"

    /// 程序一启动就要调用，之后不变；换语言要重新打开程序。
    static func start() { Lang.use(Lang.pick(Locale.preferredLanguages), directory: Bundle.main.resourceURL?.appendingPathComponent("lang")) }

    /// 单独给本程序选的语言；nil 是跟随系统。
    static var chosen: String? {
        guard let id = Bundle.main.bundleIdentifier, let l = UserDefaults.standard.persistentDomain(forName: id)?[key] as? [String], !l.isEmpty else { return nil }
        return Lang.pick(l)
    }

    @MainActor static func choose(_ code: String?) {
        if let code { UserDefaults.standard.set([code == Lang.source ? "zh-Hans" : code], forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        // 用将要显示的语言问，免得看不懂
        let a = NSAlert(); a.messageText = loc("换语言后要重新打开 Piano Master 才生效。")
        a.addButton(withTitle: loc("现在重新打开")); a.addButton(withTitle: loc("以后再说"))
        guard a.runModal() == .alertFirstButtonReturn else { return }
        // 有没保存的文档时系统会先问；用户取消退出，就不重新打开
        reopens = true; NSApp.terminate(nil); reopens = false
    }

    private(set) static var reopens = false
    /// 退出前最后一步：稍等一下再打开，免得新旧两个同时读写数据、抢同一个端口。
    static func reopen() {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? p.run()
    }
}
