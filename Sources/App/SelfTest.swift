#if DEBUG || SELFTEST
import AppKit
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

    nonisolated static var isOn: Bool { ["selftest", "syncserve", "libtest"].contains { UserDefaults.standard.string(forKey: $0) != nil } }

    static func start() {
        if let a = arguments { Task { await run(photo: a.photo, out: a.out) } }
        else if let out = UserDefaults.standard.string(forKey: "libtest") { Task { await library(URL(fileURLWithPath: out)) } }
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
        let store = Store.shared, lib = LibraryWindowController.shared.window!, pad = PadWindowController.shared.window!
        lib.orderBack(nil); pad.orderBack(nil)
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
        guard let e = store.entries.first(where: { LibraryWindowController.playable.contains($0.record.ext) }), let url = store.url(e.id) else { say("曲库里没有能打开的曲谱"); exit(1) }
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
        store.flush()
        exit(0)
    }

    static func say(_ s: String) { print(s); fflush(stdout) }
    static func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    static func capture(_ w: NSWindow, _ url: URL) {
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
