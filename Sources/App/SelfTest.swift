#if DEBUG || SELFTEST
import AppKit
import PracticeKit
import ScoreKit
import SyncKit
import WebKit

/// 只在调试版里有：`PianoMaster -selftest 照片 -selftestOut 输出目录`，走一遍完整流程并拍下自己的窗口，然后退出。
/// 窗口放在最底层，不抢焦点；只拍本程序的窗口，不需要录屏权限。
@MainActor
enum SelfTest {
    /// 用“-名称 值”的写法：直接写路径会被系统当成要打开的文档。
    nonisolated static var arguments: (photo: URL, out: URL)? {
        let d = UserDefaults.standard
        guard let a = d.string(forKey: "selftest"), let b = d.string(forKey: "selftestOut") else { return nil }
        return (URL(fileURLWithPath: a), URL(fileURLWithPath: b))
    }

    nonisolated static var isOn: Bool { ["selftest", "syncserve", "libtest", "practicetest", "coursetest", "handtest", "scantest"].contains { UserDefaults.standard.string(forKey: $0) != nil } }

    static func start() {
        if let a = arguments { Task { await run(photo: a.photo, out: a.out) } }
        else if let out = UserDefaults.standard.string(forKey: "libtest") { Task { await library(URL(fileURLWithPath: out)) } }
        else if let out = UserDefaults.standard.string(forKey: "practicetest") { Task { await practice(URL(fileURLWithPath: out)) } }
        else if let out = UserDefaults.standard.string(forKey: "scantest") { Task { await scan(URL(fileURLWithPath: out)) } }
        else if let out = UserDefaults.standard.string(forKey: "coursetest") { Task { await courses(URL(fileURLWithPath: out)) } }
        else if let out = UserDefaults.standard.string(forKey: "handtest") { Task { await hands(URL(fileURLWithPath: out)) } }
        else if let port = UserDefaults.standard.string(forKey: "syncserve").flatMap(UInt16.init) { serve(port) }
    }

    /// `-syncserve 端口 -storeDir 目录`：只在本机回环地址上提供同步服务，自动同意配对，供安卓端的 InteropTest 对接。
    /// 因为会自动同意，绝不能向局域网广播。
    static func serve(_ port: UInt16) {
        let store = Store.shared
        store.server.acceptsPairing = true
        store.observe { if let r = store.pairRequest { say("核对码 \(r.code)"); r.answer(true) } }
        store.server.start(port: port, advertise: false)
        say("同步自检服务已启动")
    }

    /// `-libtest 输出目录 -storeDir 目录`：拍下曲库、平板窗口，打开一份曲谱修改保存，检查记录是否更新。
    static func library(_ out: URL) async {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let store = Store.shared, lib = MainWindowController.shared.window!, pad = PadWindowController.shared.window!
        MainWindowController.shared.show(.library); lib.orderBack(nil); pad.orderBack(nil)
        await wait(1)
        capture(lib, out.appendingPathComponent("library.png")); capture(pad, out.appendingPathComponent("pad.png"))
        // 光标在名称框里时来了配对请求，核对码也必须立刻显示
        func field(_ v: NSView) -> NSTextField? { (v as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? v.subviews.lazy.compactMap(field).first }
        store.setPairing(true); await wait(0.4)
        capture(pad, out.appendingPathComponent("pad-waiting.png"))
        pad.makeFirstResponder(field(pad.contentView!))
        store.server.onPairRequest(PairRequest(name: "小米平板", code: "042917") { _ in }); await wait(0.4)
        capture(pad, out.appendingPathComponent("pad-code.png"))
        store.server.onPairRequest(nil); store.setPairing(false)
        guard let e = store.entries.first(where: { ["mxl", "musicxml"].contains($0.record.ext) }), let url = store.url(e.id) else { say("曲库里没有能打开的曲谱"); exit(1) }
        do {
            let (d, _) = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: false)
            let doc = d as! ScoreDocument
            say("打开“\(doc.displayName!)”，音 \(doc.score!.notes.count)，在曲库中 \(store.id(of: url) == e.id)")
            doc.edit("修改曲名") { $0.title = "改过的曲名"; return nil }
            try await doc.save(to: url, ofType: "com.recordare.musicxml.compressed", for: .saveOperation)
            await wait(0.5)
            let r = store.state.items[e.id]!
            say("保存后：记录曲名“\(r.title)”，内容变了 \(r.sha != e.record.sha)，时间更新 \(r.updatedAt > e.record.updatedAt)")
            store.remove(e.id); await wait(0.3)
            say("删除后：文件还在 \(FileManager.default.fileExists(atPath: url.path))，留有删除记录 \(store.state.items[e.id]!.deleted)")
        } catch { say("失败：\(error)") }
        if let dir = UserDefaults.standard.string(forKey: "importDir") { await importAll(URL(fileURLWithPath: dir)) }
        store.flush()
        exit(0)
    }

    /// `-importDir 目录`：逐个导入，再从曲库读回来，确认排得出练习步骤。原文件只读。
    private static func importAll(_ dir: URL) async {
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).filter { !$0.lastPathComponent.hasPrefix(".") }.sorted { $0.path < $1.path }
        var ok = 0, slowest = 0.0
        for f in files {
            let start = Date()
            do {
                let piece = try await Library.load(try Store.shared.importFile(f))
                if piece.timeline.steps.isEmpty || piece.path.stages.isEmpty { say("\(f.lastPathComponent)：没有练习步骤") } else { ok += 1 }
                slowest = max(slowest, Date().timeIntervalSince(start))
            } catch { say("没导入 \(f.lastPathComponent)：\(error.localizedDescription)") }
        }
        say("导入 \(ok)/\(files.count) 份，最慢 \(String(format: "%.2f", slowest)) 秒")
    }

    /// `-handtest 输出目录 -storeDir 目录`：在分步学习里看手势演示，量一下流畅度。
    static func hands(_ out: URL) async {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let store = Store.shared, player = PlayerWindowController.shared
        store.prefs.onboarded = true
        for (song, stage, name) in [("czerny599-36", "s0-both", "双手慢合"), ("twinkle", "s0-right", "只练右手"), ("scale-C", "s0-listen", "试听音阶")] {
            guard let p = try? await Library.load(song), let v = StageView(p, stage) else { say("打不开 \(song)"); continue }
            player.show(v); await wait(1.8)
            let c = v.guided.controller
            if c.mode == .listen { c.play(); await wait(3) }
            for a in HandAngle.allCases {
                store.prefs.handAngle = a.rawValue; v.guided.handForTest?.look(a); await wait(0.5)
                capture(player.window!, out.appendingPathComponent("\(name)-\(a.rawValue).png"))
            }
            let n = HandView.frames; await wait(2); say("\(name)：每秒 \((HandView.frames - n) / 2) 帧，算动作平均 \(String(format: "%.2f", HandView.cost * 1000)) 毫秒")
        }
        // 从头弹对一遍，看手跟不跟得上
        if let p = try? await Library.load("twinkle"), let v = StageView(p, "s0-right") {
            player.show(v); await wait(1.5); let c = v.guided.controller
            for i in 0..<6 { for k in c.keys.snapshot().hints.keys { c.touchDown(k); await wait(0.12); c.touchUp(k) }; await wait(0.3); if i == 3 { capture(player.window!, out.appendingPathComponent("弹到一半.png")) } }
        }
        if let p = try? await Library.load("ode") { player.show(FreePracticeView(p)); await wait(2); capture(player.window!, out.appendingPathComponent("自由练习.png")) }
        player.close(); store.flush(); exit(0)
    }

    /// `-scantest 输出目录 -scanFile 文件 -storeDir 目录`：把 PDF 或照片交给曲库的导入，识别全部页，看有没有进曲库。
    static func scan(_ out: URL) async {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let main = MainWindowController.shared, before = Set(Store.shared.entries.map(\.id)); Store.shared.prefs.onboarded = true; main.showWindow(nil); main.show(.library)
        main.importFiles([URL(fileURLWithPath: UserDefaults.standard.string(forKey: "scanFile") ?? "")])
        for _ in 0..<100 where (NSDocumentController.shared.documents.first as? ScoreDocument)?.package.pages.isEmpty != false { await wait(0.1) }
        guard let doc = NSDocumentController.shared.documents.first as? ScoreDocument, let w = doc.windowControllers.first?.window else { say("没有打开识谱窗口"); exit(1) }
        await wait(1); say("放入 \(doc.package.pages.count) 页"); capture(w, out.appendingPathComponent("1-放入.png"))
        doc.recognize(all: true); var last = -1; let t = Date()
        while let k = doc.working { if k.page != last { last = k.page; say(String(format: "  %.0f 秒 第 %d 页", Date().timeIntervalSince(t), k.page + 1)) }; await wait(0.2) }
        await wait(1.5); doc.page = 0; await wait(1); capture(w, out.appendingPathComponent("2-识别.png"))
        say("识别了 \(doc.package.pages.filter(\.recognized).count) 页，小节 \(doc.score?.measures.count ?? 0)，音 \(doc.score?.notes.count ?? 0)，要核对 \(doc.issues.count) 处，曲名“\(doc.score?.title ?? "")”")
        for i in doc.issues.prefix(20) { say("  核对：\(i.text)") }
        if let u = doc.fileURL { try? FileManager.default.removeItem(at: out.appendingPathComponent("识别结果.mxl")); try? FileManager.default.copyItem(at: u, to: out.appendingPathComponent("识别结果.mxl")) }
        say("进了曲库 \(Store.shared.entries.filter { !before.contains($0.id) }.map { Library.title($0.id) ?? $0.id })"); Store.shared.flush(); exit(0)
    }

    /// `-coursetest 输出目录 -storeDir 目录`：做课包、写讲解、排序、保存、上课、导出、删除、再导入。
    static func courses(_ out: URL) async {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let store = Store.shared, main = MainWindowController.shared, player = PlayerWindowController.shared
        store.prefs.onboarded = true; main.showWindow(nil); main.show(.lessons); await wait(0.6)
        capture(main.window!, out.appendingPathComponent("1-课程.png"))
        // 另外指定了课包时，只导入它、看几课的页面
        if let path = UserDefaults.standard.string(forKey: "courseFile") {
            main.importFiles([URL(fileURLWithPath: path)]); await wait(1)
            guard let p = Library.packs.first else { say("没导入"); exit(1) }
            say("导入 \(p.title)：\(p.lessons.count) 课"); capture(main.window!, out.appendingPathComponent("课包.png"))
            for (id, step) in (UserDefaults.standard.string(forKey: "courseSteps") ?? "1/0").split(separator: ",").map({ $0.split(separator: "/") }).map({ (String($0[0]), Int($0[1])!) }) {
                guard let l = p.find("\(p.id):\(id)") else { say("没有第 \(id) 课"); continue }
                store.saveStep(l.id, step); Practice.lesson(l.id); await wait(2); capture(player.window!, out.appendingPathComponent("课-\(id)-\(step).png"))
            }
            store.flush(); exit(0)
        }
        CourseEditor.open(nil); await wait(0.4)
        let e = CourseEditor.current!, id = e.info.id
        e.add(["buns", "twinkle", "czerny599-36"]); e.fillForTest(title: "我的第一个课包", explanation: "先看右手：只有三个音。\n\n手放好以后不用移动。"); await wait(0.4)
        capture(e.window!, out.appendingPathComponent("2-编辑.png"))
        e.move(2, to: 0); say("排序后：\(e.info.lessons.map(\.title))")
        guard e.save(), let p = Library.pack(id) else { say("没存上"); exit(1) }
        await wait(0.6); capture(main.window!, out.appendingPathComponent("3-课包.png"))
        say("课包 \(p.lessons.count) 课，步骤 \(p.lessons.map(\.steps.count))，下一课 \(Library.upNext(p)?.title ?? "")")
        Practice.lesson(p.lessons[0].id); await wait(1); capture(player.window!, out.appendingPathComponent("4-讲解.png"))
        store.saveStep(p.lessons[0].id, 5); Practice.lesson(p.lessons[0].id); await wait(1.5); capture(player.window!, out.appendingPathComponent("5-跟拍.png"))
        store.finishLesson(p.lessons[0].id, review: false); player.close()
        say("学完一课后，下一课 \(Library.upNext(p)?.title ?? "")，正在学 \(Library.studying.map { "\($0.course)：\($0.title)" })")
        do {
            let file = out.appendingPathComponent("导出.pmcourse"); try Library.courseData(id).write(to: file)
            store.remove(id); say("删除后还有 \(Library.packs.count) 个课包")
            main.importFiles([file]); await wait(0.4)
            say("再导入：\(Library.packs.map(\.title))，进度还在 \(store.doneLessons.contains(p.lessons[0].id))，版本更新 \(!store.state.items[id]!.deleted)")
            main.open(piece: p.lessons[1].piece!); await wait(0.8); capture(main.window!, out.appendingPathComponent("6-分段细练.png"))
            let built = out.appendingPathComponent("入门课程.pmcourse"); try Library.courseData(Content.builtinCourse).write(to: built)
            say("入门课程导出 \(try CoursePack.read(Data(contentsOf: built)).lessons.count) 课")
            do { try store.importFile(built); say("内置课程不该能导入") } catch { say("再导入内置课程：\(error.localizedDescription)") }
        } catch { say("失败：\(error)") }
        store.flush(); exit(0)
    }

    /// `-practicetest 输出目录 -storeDir 目录`：各页面截图，再用虚拟琴把一首曲子从等待弹到跟拍，检查成绩和进度。
    static func practice(_ out: URL) async {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let store = Store.shared, main = MainWindowController.shared, player = PlayerWindowController.shared, midi = MidiHub.shared
        store.prefs.onboarded = true
        midi.start(); midi.makeVirtualPiano(); main.showWindow(nil)
        for s in MainWindowController.Section.allCases { main.show(s); await wait(0.6); capture(main.window!, out.appendingPathComponent("main-\(s).png")) }
        say("识别到的琴：\(midi.devices.map(\.name))")
        SettingsWindowController.shared.showWindow(nil); await wait(0.4); capture(SettingsWindowController.shared.window!, out.appendingPathComponent("settings.png")); SettingsWindowController.shared.close()
        LicensesWindowController.shared.showWindow(nil); await wait(0.4); capture(LicensesWindowController.shared.window!, out.appendingPathComponent("licenses.png")); LicensesWindowController.shared.close()

        // 课程：前几步截图
        Practice.lesson("start-1"); await wait(1.2)
        capture(player.window!, out.appendingPathComponent("lesson-1.png"))
        if let v = player.page as? LessonView {
            for i in 2...4 { for k in [60, 62, 64, 65, 67, 69] { midi.pressVirtual(k, 80); await wait(0.03); midi.pressVirtual(k, 0) }; await wait(0.2); v.space(); await wait(0.8); capture(player.window!, out.appendingPathComponent("lesson-\(i).png")) }
        }

        let song = Library.content.songs.first { $0.shelf == .song }!
        main.open(piece: song.id); await wait(1); capture(main.window!, out.appendingPathComponent("piece.png"))
        guard let p = try? await Library.load(song.id) else { say("曲子打不开"); exit(1) }

        /// 按提示弹：等待方式下，应该按什么就按什么。
        func play(_ c: PracticeController) async {
            var guardCount = 0
            while c.result == nil, guardCount < 600 {
                guardCount += 1
                let want = Array(c.keys.snapshot().hints.keys)
                for k in want { midi.pressVirtual(k, 80) }
                await wait(0.03)
                for k in want { midi.pressVirtual(k, 0) }
                await wait(0.02)
            }
        }
        /// 跟拍：到了时间就按。
        func follow(_ c: PracticeController) async {
            let notes = c.timeline.notes.filter { !$0.grace && c.hands.contains($0.hand) }
            var i = 0
            c.play()
            while c.result == nil, i <= notes.count {
                let now = c.position
                while i < notes.count, notes[i].startMs <= now { let m = notes[i].midi; midi.pressVirtual(m, 80); DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { midi.pressVirtual(m, 0) }; i += 1 }
                await wait(0.004)
                if i == notes.count, !c.playing { break }
            }
            await wait(0.4)
        }
        let wait1 = p.path.stages.first { $0.mode == .wait }!
        let opened = Date()
        player.show(StageView(p, wait1.id)!)
        while !player.scoreView.isShowing, Date().timeIntervalSince(opened) < 10 { await wait(0.05) }
        say(String(format: "曲谱 %.1f 秒后显示", Date().timeIntervalSince(opened))); await wait(0.5)
        capture(player.window!, out.appendingPathComponent("stage.png"))
        let g = (player.page as! StageView).guided
        await play(g.controller); await wait(0.5)
        capture(player.window!, out.appendingPathComponent("stage-done.png"))
        say("等待“\(wait1.title)”：\(g.controller.result.map { "\($0.percent)%，错音 \($0.wrong)" } ?? "没有完成")；记录的台阶 \(store.progress.pieces[song.id]?.stages ?? [:])，下一步 \(store.progress.pieces[song.id]?.nextStage ?? "无")")

        player.show(FreePracticeView(p)); await wait(1.5)
        let f = player.page as! FreePracticeView
        f.c.setMode(.tempo); f.c.setSpeed(1.5); await wait(0.3)
        let run = Task { await follow(f.c) }
        await wait(4); capture(player.window!, out.appendingPathComponent("free-playing.png"))
        await run.value
        capture(player.window!, out.appendingPathComponent("free-done.png"))
        say("跟拍 150%：\(f.c.result.map { "\($0.percent)%，准时 \($0.perfect)，早 \($0.early)，晚 \($0.late)" } ?? "没有完成")；最好成绩 \(store.progress.pieces[song.id]?.bestPercent ?? 0)%")
        player.close(); await wait(0.3)
        say("今天练习 \((store.progress.days[Store.key()]?.values.reduce(0, +) ?? 0) / 1000) 秒；计划完成 \(store.plan?.done ?? [])")
        main.show(.today); await wait(0.5); capture(main.window!, out.appendingPathComponent("today-after.png"))
        store.flush(); exit(0)
    }

    static func say(_ s: String) { print(s); fflush(stdout) }
    static func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    /// 用别的语言自检时，报出窗口里没翻译的中文（曲名、设备名等用户自己的内容也会报，看一眼就行）。
    static func reportUntranslated(_ w: NSWindow, _ name: String) {
        guard Lang.code != Lang.source else { return }
        var found: [String] = [w.title]
        func walk(_ v: NSView) {
            if v.isHidden { return }
            switch v {
            case let s as NSSegmentedControl: found += (0..<s.segmentCount).compactMap(s.label(forSegment:))
            case let p as NSPopUpButton: found += p.itemTitles
            case let b as NSButton: found.append(b.title)
            case let f as NSTextField: found += [f.stringValue, f.placeholderString ?? ""]
            case let t as NSTextView: found.append(t.string)
            default: break
            }
            if let t = v.toolTip { found.append(t) }
            if let t = (v as? NSTableView)?.tableColumns.map(\.title) { found += t }
            v.subviews.forEach(walk)
        }
        w.contentView.map(walk)
        w.toolbar?.items.forEach { found += [$0.label, $0.toolTip ?? ""] }
        func items(_ m: NSMenu) { for i in m.items { found.append(i.title); i.submenu.map(items) } }
        NSApp.mainMenu.map(items)
        for t in Set(found) where t.unicodeScalars.contains(where: { ("\u{4e00}"..."\u{9fff}").contains($0) }) && t != "中文" { say("没翻译（\(name)）：\(t.prefix(80))") }
    }

    static func capture(_ w: NSWindow, _ url: URL) {
        MainActor.assumeIsolated { reportUntranslated(w, url.lastPathComponent) }
        typealias F = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { say("拍不了窗口"); return }
        let f = unsafeBitCast(p, to: F.self)
        guard let image = f(.null, 8, UInt32(w.windowNumber), 1 | 16)?.takeRetainedValue() else { say("没拍到"); return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    }

    static func run(photo: URL, out: URL) async {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        guard let doc = try? NSDocumentController.shared.makeUntitledDocument(ofType: "com.recordare.musicxml.compressed") as? ScoreDocument else { say("建不了文档"); exit(1) }
        NSDocumentController.shared.addDocument(doc)
        doc.makeWindowControllers()
        let w = doc.windowControllers[0].window!
        w.setContentSize(NSSize(width: 1400, height: 860))
        w.orderBack(nil)
        await wait(1.5)
        capture(w, out.appendingPathComponent("1-empty.png"))

        doc.add(PhotoTools.load(photo))
        await wait(1.5)
        say("框选 \(doc.package.pages[0].quad.points.map { String(format: "%.2f,%.2f", $0.x, $0.y) })")
        capture(w, out.appendingPathComponent("2-photo.png"))

        if let flat = doc.flat(0) { try? FileManager.default.moveItem(at: PhotoTools.writePNG(flat), to: out.appendingPathComponent("flat-\(Int(Date().timeIntervalSince1970)).png")) }
        let t = Date()
        doc.recognize()
        var stage = ""
        while let k = doc.working {
            if k.stage != stage { stage = k.stage; say(String(format: "  %.1f 秒 %@", Date().timeIntervalSince(t), stage)) }
            if Date().timeIntervalSince(t) > 40 { say("识别超过 40 秒；引擎最后的输出：" + String(decoding: Engine.shared.log.suffix(800), as: UTF8.self)); Engine.shared.stop(); exit(2) }
            await wait(0.1)
        }
        say(String(format: "识别用时 %.1f 秒", Date().timeIntervalSince(t)))
        guard let score = doc.score else { say("没有结果：" + String(decoding: Engine.shared.log.suffix(1500), as: UTF8.self)); exit(1) }
        say("小节 \(score.measures.count) 音 \(score.notes.filter { $0.pitch != nil }.count) 指法 \(score.notes.filter { $0.finger != nil }.count) 曲名“\(score.title)” 速度 \(score.tempo)")
        doc.issues.forEach { say("  · \($0.text)") }
        await wait(2)
        capture(w, out.appendingPathComponent("3-result.png"))

        // 选中、改音高、改时值、撤销
        let id = score.notes.first { $0.pitch != nil }!.id, before = score.note(id)!
        doc.select(id, sound: false)
        doc.edit("移动音符") { $0.move(id, by: 1); return nil }
        doc.shiftLength(-1)
        await wait(1)
        say("修改：\(before.pitch!.name) → \(doc.score!.note(id)!.pitch!.name)，时值 \(before.beats) → \(doc.score!.note(id)!.beats)，清单 \(doc.issues.map(\.text))")
        capture(w, out.appendingPathComponent("4-edited.png"))
        // 一步一步撤销：时值 → 音高 → 识别；再全部重做
        let u = doc.undoManager!
        func now() -> String { doc.score?.note(id).map { "\($0.pitch!.name)/\($0.beats)" } ?? "没有曲谱" }
        var trail = [now()]
        for _ in 0..<3 { u.undo(); await wait(0.2); trail.append(now()) }
        for _ in 0..<3 { u.redo(); await wait(0.2); trail.append(now()) }
        say("撤销三步再重做三步：" + trail.joined(separator: " → "))
        u.undo(); u.undo()

        // 存盘后重新打开
        let file = out.appendingPathComponent("result.mxl")
        do {
            try doc.data(ofType: "com.recordare.musicxml.compressed").write(to: file)
            let again = ScoreDocument()
            try again.read(from: Data(contentsOf: file), ofType: "com.recordare.musicxml.compressed")
            say("重新打开：音符一致 \(again.score?.notes == doc.score?.notes)，照片 \(again.package.pages.count)，位置 \(again.package.positions.count)")
        } catch { say("存取失败：\(error)") }
        doc.updateChangeCount(.changeCleared)
        Engine.shared.stop()
        exit(0)
    }
}
#endif
