import AppKit
import ScoreKit
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var isTesting: Bool {
        #if DEBUG || SELFTEST
        return SelfTest.isOn
        #else
        return false
        #endif
    }

    func applicationWillFinishLaunching(_ n: Notification) { NSApp.mainMenu = MainMenu.make() }

    func applicationDidFinishLaunching(_ n: Notification) {
        #if DEBUG || SELFTEST
        if isTesting { MainActor.assumeIsolated { SelfTest.start() }; return }
        #endif
        UNUserNotificationCenter.current().delegate = self
        MainActor.assumeIsolated { Store.shared.startIfNeeded() }
    }

    /// 启动时没有要打开的文件、或点程序坞图标时没有窗口：显示曲库。
    func applicationOpenUntitledFile(_ s: NSApplication) -> Bool { showLibrary(nil); return true }
    func applicationShouldOpenUntitledFile(_ s: NSApplication) -> Bool { !isTesting }
    /// 关掉窗口后继续留着，平板才能随时连上来。
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ n: Notification) { MainActor.assumeIsolated { Engine.shared.stop(); Store.shared.flush() } }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @objc func showLibrary(_ s: Any?) { MainActor.assumeIsolated { LibraryWindowController.shared.showWindow(s) } }
    @objc func showPads(_ s: Any?) { MainActor.assumeIsolated { PadWindowController.shared.showWindow(s) } }

    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        if let id = r.notification.request.content.userInfo["item"] as? String { await MainActor.run { LibraryWindowController.open(id) } }
    }
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner] }

    @objc func showAbout(_ s: Any?) {
        let credits = """
            识谱：Uses homr（AGPL-3.0，附加条款见许可说明），模型权重 CC BY-SA 4.0，作者 Christian Liebhardt 等
            排版：Verovio（LGPL-3.0），RISM Digital Center
            乐谱字体：Bravura（SIL OFL 1.1），Steinberg
            运行环境：Python、ONNX Runtime、OpenCV、NumPy
            """
        NSApp.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(string: credits, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])])
    }
}

enum MainMenu {
    static func make() -> NSMenu {
        let main = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) { let i = NSMenuItem(), m = NSMenu(title: title); items.forEach(m.addItem); i.submenu = m; main.addItem(i) }
        func item(_ t: String, _ a: Selector?, _ k: String = "", _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem { let i = NSMenuItem(title: t, action: a, keyEquivalent: k); i.keyEquivalentModifierMask = mods; return i }
        let line = { NSMenuItem.separator() }
        let services = item("服务", nil); services.submenu = NSMenu(); NSApp.servicesMenu = services.submenu
        menu("Piano Master", [item("关于 Piano Master", #selector(AppDelegate.showAbout)), line(), services, line(), item("隐藏 Piano Master", #selector(NSApplication.hide), "h"),
                              item("隐藏其他", #selector(NSApplication.hideOtherApplications), "h", [.command, .option]), item("全部显示", #selector(NSApplication.unhideAllApplications)), line(), item("退出 Piano Master", #selector(NSApplication.terminate), "q")])
        let recent = item("最近打开", nil), recentMenu = NSMenu(title: "最近打开")
        recentMenu.addItem(item("清除菜单", #selector(NSDocumentController.clearRecentDocuments(_:)))); recent.submenu = recentMenu
        menu("文件", [item("照片识谱", #selector(NSDocumentController.newDocument(_:)), "n"), item("打开…", #selector(NSDocumentController.openDocument(_:)), "o"), recent, line(),
                    item("关闭", #selector(NSWindow.performClose), "w"), item("保存…", #selector(NSDocument.save(_:)), "s"), item("导出…", #selector(NSDocument.saveTo(_:)), "e", [.command, .shift]), line(),
                    item("导入到曲库…", #selector(LibraryWindowController.importFiles))])
        menu("编辑", [item("撤销", Selector(("undo:")), "z"), item("重做", Selector(("redo:")), "z", [.command, .shift]), line(), item("剪切", #selector(NSText.cut), "x"), item("拷贝", #selector(NSText.copy(_:)), "c"),
                    item("粘贴", #selector(NSText.paste), "v"), item("全选", #selector(NSText.selectAll), "a")])
        menu("照片", [item("添加照片…", #selector(ScoreWindowController.addPhotos), "i"), item("识别当前照片", #selector(ScoreWindowController.recognizePage), "r"), line(),
                    item("用这张照片另建一份曲谱", #selector(ScoreWindowController.newFromSamePhoto), "n", [.command, .option]), item("移除当前照片", #selector(ScoreWindowController.removePhoto))])
        menu("曲谱", [item("试听", #selector(ScoreWindowController.playScore), "p", [.command, .option]), item("下一处可疑", #selector(ScoreWindowController.nextIssue), "e"), line(),
                    item("放大曲谱", #selector(ScoreWindowController.zoomScoreIn), "+"), item("缩小曲谱", #selector(ScoreWindowController.zoomScoreOut), "-")])
        let window = NSMenuItem(), wm = NSMenu(title: "窗口")
        wm.addItem(item("最小化", #selector(NSWindow.performMiniaturize), "m")); wm.addItem(item("缩放", #selector(NSWindow.performZoom))); wm.addItem(line()); wm.addItem(item("曲库", #selector(AppDelegate.showLibrary), "0")); wm.addItem(item("平板", #selector(AppDelegate.showPads), "9"))
        wm.addItem(line()); wm.addItem(item("全部移到最前", #selector(NSApplication.arrangeInFront)))
        window.submenu = wm; main.addItem(window); NSApp.windowsMenu = wm
        return main
    }
}
