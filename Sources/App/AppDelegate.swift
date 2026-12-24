import AppKit
import PracticeKit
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

    func applicationWillFinishLaunching(_ n: Notification) { MainActor.assumeIsolated { NSApp.mainMenu = MainMenu.make() } }

    func applicationDidFinishLaunching(_ n: Notification) {
        #if DEBUG || SELFTEST
        if isTesting { MainActor.assumeIsolated { SelfTest.start() }; return }
        #endif
        UNUserNotificationCenter.current().delegate = self
        MainActor.assumeIsolated { Store.shared.startIfNeeded(); applyVolume(); Store.shared.observe { [weak self] in self?.applyVolume(); Reminder.refresh() }; Reminder.refresh(); MidiHub.shared.start() }
    }

    /// 在访达里双击：课包导入到课程，曲谱照旧打开修改窗口。
    func application(_ a: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            let packs = urls.filter { $0.pathExtension.lowercased() == CoursePack.fileExtension }
            if !packs.isEmpty { MainWindowController.shared.importFiles(packs) }
            for u in urls where !packs.contains(u) { NSDocumentController.shared.openDocument(withContentsOf: u, display: true) { _, _, e in if let e { NSApp.presentError(e) } } }
        }
    }

    /// 启动时没有要打开的文件、或点程序坞图标时没有窗口：显示主窗口，第一次用先做引导。
    func applicationOpenUntitledFile(_ s: NSApplication) -> Bool { showMain(nil); return true }
    func applicationShouldOpenUntitledFile(_ s: NSApplication) -> Bool { !isTesting }
    /// 关掉窗口后继续留着，平板才能随时连上来。
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ n: Notification) { MainActor.assumeIsolated { Engine.shared.stop(); Store.shared.flush(); if Language.reopens { Language.reopen() } } }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @MainActor private func applyVolume() { let p = Store.shared.prefs; PianoSynth.shared.volume = Float(p.volume); PianoSynth.shared.clickVolume = Float(p.clickVolume) }
    @objc func showMain(_ s: Any?) { MainActor.assumeIsolated { MainWindowController.shared.showWindow(s); if !Store.shared.prefs.onboarded { Onboarding.begin() } } }
    @objc func showSection(_ s: NSMenuItem) { MainActor.assumeIsolated { MainWindowController.shared.show(MainWindowController.Section.allCases[s.tag]); MainWindowController.shared.showWindow(s) } }
    @objc func showSettings(_ s: Any?) { MainActor.assumeIsolated { SettingsWindowController.shared.showWindow(s) } }
    @objc func showConnect(_ s: Any?) { MainActor.assumeIsolated { ConnectWindowController.shared.showWindow(s) } }
    @objc func importToLibrary(_ s: Any?) { MainActor.assumeIsolated { MainWindowController.shared.show(.library); MainWindowController.shared.showWindow(s); NSApp.sendAction(#selector(LibraryPage.importFiles), to: MainWindowController.shared.page(.library), from: s) } }
    @objc func showPads(_ s: Any?) { MainActor.assumeIsolated { PadWindowController.shared.showWindow(s) } }

    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        await MainActor.run { if let id = r.notification.request.content.userInfo["item"] as? String { LibraryPage.edit(id) } else { MainWindowController.shared.show(.today); MainWindowController.shared.showWindow(nil) } }
    }
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner] }

    @objc func showLicenses(_ s: Any?) { MainActor.assumeIsolated { LicensesWindowController.shared.showWindow(s) } }
    @objc func showAbout(_ s: Any?) {
        let credits = loc("""
            自由软件，GPL-3.0 或更新版本，不提供担保。

            Uses homr (https://github.com/liebharc/homr), licensed under AGPL-3.0
            模型权重 CC BY-SA 4.0，作者 Christian Liebhardt 等
            排版：Verovio（LGPL-3.0），RISM Digital Center
            钢琴音色：Salamander Grand Piano（CC BY 3.0），Alexander Holm
            手势演示：改写自 OpenPiano（MIT），手模型 Dan Ulrich / Blender Studio（CC0）
            乐谱字体：Bravura（SIL OFL 1.1），Steinberg

            全部许可证见“帮助”菜单里的“开源许可”。
            """)
        NSApp.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(string: credits, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])])
    }
}

@MainActor
enum MainMenu {
    static func make() -> NSMenu {
        let main = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) { let i = NSMenuItem(), m = NSMenu(title: title); items.forEach(m.addItem); i.submenu = m; main.addItem(i) }
        func item(_ t: String, _ a: Selector?, _ k: String = "", _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem { let i = NSMenuItem(title: t, action: a, keyEquivalent: k); i.keyEquivalentModifierMask = mods; return i }
        let line = { NSMenuItem.separator() }
        let services = item(loc("服务"), nil); services.submenu = NSMenu(); NSApp.servicesMenu = services.submenu
        menu("Piano Master", [item(loc("关于 Piano Master"), #selector(AppDelegate.showAbout)), line(), item(loc("设置…"), #selector(AppDelegate.showSettings), ","), line(), services, line(), item(loc("隐藏 Piano Master"), #selector(NSApplication.hide), "h"),
                              item(loc("隐藏其他"), #selector(NSApplication.hideOtherApplications), "h", [.command, .option]), item(loc("全部显示"), #selector(NSApplication.unhideAllApplications)), line(), item(loc("退出 Piano Master"), #selector(NSApplication.terminate), "q")])
        let recent = item(loc("最近打开"), nil), recentMenu = NSMenu(title: loc("最近打开"))
        recentMenu.addItem(item(loc("清除菜单"), #selector(NSDocumentController.clearRecentDocuments(_:)))); recent.submenu = recentMenu
        menu(loc("文件"), [item(loc("照片识谱"), #selector(NSDocumentController.newDocument(_:)), "n"), item(loc("打开…"), #selector(NSDocumentController.openDocument(_:)), "o"), recent, line(),
                    item(loc("关闭"), #selector(NSWindow.performClose), "w"), item(loc("保存…"), #selector(NSDocument.save(_:)), "s"), item(loc("导出…"), #selector(NSDocument.saveTo(_:)), "e", [.command, .shift]), line(),
                    item(loc("导入到曲库…"), #selector(AppDelegate.importToLibrary), "i", [.command, .shift])])
        menu(loc("编辑"), [item(loc("撤销"), Selector(("undo:")), "z"), item(loc("重做"), Selector(("redo:")), "z", [.command, .shift]), line(), item(loc("剪切"), #selector(NSText.cut), "x"), item(loc("拷贝"), #selector(NSText.copy(_:)), "c"),
                    item(loc("粘贴"), #selector(NSText.paste), "v"), item(loc("全选"), #selector(NSText.selectAll), "a")])
        menu(loc("前往"), MainWindowController.Section.allCases.enumerated().map { i, s in let m = item(tr(s.rawValue), #selector(AppDelegate.showSection), "\(i + 1)"); m.tag = i; return m } + [line(), item(loc("连接钢琴…"), #selector(AppDelegate.showConnect), "k")])
        menu(loc("照片"), [item(loc("添加照片…"), #selector(ScoreWindowController.addPhotos), "i"), item(loc("识别当前照片"), #selector(ScoreWindowController.recognizePage), "r"), line(),
                    item(loc("用这张照片另建一份曲谱"), #selector(ScoreWindowController.newFromSamePhoto), "n", [.command, .option]), item(loc("移除当前照片"), #selector(ScoreWindowController.removePhoto))])
        menu(loc("曲谱"), [item(loc("试听"), #selector(ScoreWindowController.playScore), "p", [.command, .option]), item(loc("下一处可疑"), #selector(ScoreWindowController.nextIssue), "e"), line(),
                    item(loc("放大曲谱"), #selector(ScoreWindowController.zoomScoreIn), "+"), item(loc("缩小曲谱"), #selector(ScoreWindowController.zoomScoreOut), "-")])
        let window = NSMenuItem(), wm = NSMenu(title: loc("窗口"))
        wm.addItem(item(loc("最小化"), #selector(NSWindow.performMiniaturize), "m")); wm.addItem(item(loc("缩放"), #selector(NSWindow.performZoom))); wm.addItem(line()); wm.addItem(item(loc("主窗口"), #selector(AppDelegate.showMain), "0")); wm.addItem(item(loc("平板"), #selector(AppDelegate.showPads), "9"))
        wm.addItem(line()); wm.addItem(item(loc("全部移到最前"), #selector(NSApplication.arrangeInFront)))
        window.submenu = wm; main.addItem(window); NSApp.windowsMenu = wm
        menu(loc("帮助"), [item(loc("开源许可"), #selector(AppDelegate.showLicenses))]); NSApp.helpMenu = main.items.last?.submenu
        return main
    }
}
