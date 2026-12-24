import AppKit
import PracticeKit
import ScoreKit
import SyncKit
@preconcurrency import UserNotifications

/// 本机的全部数据：曲库、练习进度、共用设置，以及与平板的同步。
/// 目录：~/Library/Application Support/Piano Master
///   state.json   SyncState，与平板交换的就是它      local.json  本机信息：设备编号、名称、已配对的平板（只有本人可读）
///   Library/     曲谱文件，以编号命名
@MainActor
final class Store {
    static let shared = Store()

    private struct Local: Codable {
        init() {}
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id); name = try c.decode(String.self, forKey: .name)
            enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false; paired = try c.decodeIfPresent([PairedDevice].self, forKey: .paired) ?? []
            have = try c.decodeIfPresent([String: String].self, forKey: .have) ?? [:]; prefs = try c.decodeIfPresent(Prefs.self, forKey: .prefs) ?? Prefs()
        }
        var id = UUID().uuidString
        var name = loc("我的 Mac")
        var enabled = false
        var paired: [PairedDevice] = []
        var prefs = Prefs()
        /// 编号 → 磁盘上那份文件的 SHA-256。与记录里的不同，说明新内容还没传过来。
        var have: [String: String] = [:]
    }

    /// 只属于这台 Mac 的设置，不与平板同步。
    struct Prefs: Codable, Equatable {
        enum Instrument: String, Codable, CaseIterable { case digital, controller, none }
        var onboarded = false
        var instrument = Instrument.digital
        /// 用电脑发出你弹的声音。电钢琴自己会响，接上后默认关闭。
        var monitorMidi = false
        /// 伴奏和试听改由电钢琴发声。
        var playOnInstrument = false
        var volume = 0.8
        var clickVolume = 0.6
        var latencyMs = 0
        var scoreScale = 55
        /// 手势演示：试听和慢练时显示（默认开）、跟拍时显示（默认关）、看的角度。都用可选值，旧数据里没有也能读。
        var hands: Bool?
        var handsInTempo: Bool?
        var handAngle: String?
        /// 每日提醒时间，从零点起的分钟数；nil 为不提醒。
        var reminderAt: Int?
    }

    struct Job { var id: String; var device: String; var name: String; var state: String; var page = 0; var pages = 1; var stage = ""; var value = 0.0; var error: String? }

    let root: URL
    private(set) var state = SyncState()
    private var local = Local()
    private(set) var server: SyncServer!
    private(set) var jobs: [String: Job] = [:]
    private(set) var pairRequest: PairRequest?
    private var queue: [(Job, [PhotoTools.Photo], [Quad?])] = []
    private var running = false
    private var uploads: [(sha: String, data: Data)] = []
    private var observers: [() -> Void] = []

    var prefs: Prefs {
        get { local.prefs }
        set { guard newValue != local.prefs else { return }; local.prefs = newValue; saveLocal(); notify() }
    }
    var deviceID: String { local.id }

    /// 修改练习进度或共用设置。所有改动都经过这里，才会存盘并同步到平板。
    func update(_ change: (inout SyncState) -> Void) {
        var s = state
        change(&s)
        guard s != state else { return }
        state = s
        changed()
    }

    private init() {
        #if DEBUG || SELFTEST
        let test = UserDefaults.standard.string(forKey: "storeDir").map { URL(fileURLWithPath: $0) }
        #else
        let test: URL? = nil
        #endif
        root = test ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Piano Master")
        try? FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        state = load("state.json") ?? SyncState()
        if let l: Local = load("local.json") { local = l } else { saveLocal() }
        server = SyncServer(deviceID: local.id, name: local.name, paired: local.paired) { [weak self] in
            guard let self else { throw SyncError("closed", "已退出") }
            return try await self.handle($0, $1, $2, $3)
        }
        server.savePaired = { [weak self] in self?.local.paired = $0; self?.saveLocal() }
        server.onChange = { [weak self] in self?.notify() }
        server.onPairRequest = { [weak self] in self?.pairRequest = $0; self?.notify() }
    }

    func observe(_ f: @escaping () -> Void) { observers.append(f) }
    private func notify() { observers.forEach { $0() } }

    // MARK: 存取

    var library: URL { root.appendingPathComponent("Library") }

    private func load<T: Decodable>(_ name: String) -> T? {
        let url = root.appendingPathComponent(name)
        guard let d = try? Data(contentsOf: url) else { return nil }
        do { return try JSONDecoder().decode(T.self, from: d) } catch {
            // 读不懂时留一份原文件，不直接覆盖
            try? FileManager.default.copyItem(at: url, to: url.appendingPathExtension("bad-\(Int(Date().timeIntervalSince1970))"))
            return nil
        }
    }

    private func saveLocal() {
        let url = root.appendingPathComponent("local.json")
        guard let d = try? JSONEncoder().encode(local) else { return }
        // 里面有配对密钥，只允许本人读写
        FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        try? d.write(to: url)
    }

    private var saving = false
    private func save() {
        guard !saving else { return }
        saving = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.flush() }
    }
    func flush() {
        guard saving else { return }
        saving = false
        if let d = try? JSONEncoder().encode(state) { try? d.write(to: root.appendingPathComponent("state.json"), options: .atomic) }
    }

    /// 本机改了数据：存盘、刷新界面、告诉在线的平板。
    private func changed(from device: String? = nil) {
        save(); notify()
        server.broadcast("changed", except: device)
    }

    // MARK: 曲库

    struct Entry: Identifiable { var id: String; var record: ItemRecord; var ready: Bool }

    /// 曲谱，不含课包。
    var entries: [Entry] { all.filter { $0.record.ext != CoursePack.fileExtension } }
    /// 课包，按加入的先后。
    var courses: [Entry] { all.filter { $0.record.ext == CoursePack.fileExtension && $0.ready }.reversed() }
    private var all: [Entry] {
        state.items.filter { !$0.value.deleted }.map { Entry(id: $0.key, record: $0.value, ready: local.have[$0.key] != nil) }.sorted { ($0.record.addedAt, $0.id) > ($1.record.addedAt, $1.id) }
    }

    func url(_ id: String) -> URL? { state.items[id].map { library.appendingPathComponent("\(id).\($0.ext)") } }

    func id(of url: URL) -> String? {
        guard url.deletingLastPathComponent().standardizedFileURL.path == library.standardizedFileURL.path else { return nil }
        let id = url.deletingPathExtension().lastPathComponent
        return state.items[id] == nil ? nil : id
    }

    /// 把一份还没存过的曲谱收进曲库。
    func adopt(_ doc: ScoreDocument) {
        guard doc.fileURL == nil, let data = try? doc.data(ofType: "com.recordare.musicxml.compressed") else { return }
        let id = UUID().uuidString.lowercased()
        add(id, data: data, ext: "mxl", title: doc.score?.title ?? "", composer: doc.score?.composer ?? "", score: doc.score)
        guard let url = url(id) else { return }
        doc.save(to: url, ofType: "com.recordare.musicxml.compressed", for: .saveAsOperation) { e in if let e { NSApp.presentError(e) } }
    }

    /// 导入外部文件，解析成功才入库。返回编号。
    @discardableResult
    func importFile(_ from: URL) throws -> String {
        let data = try Data(contentsOf: from)
        if CoursePack.matches(data) { return try putCourse(data) }
        let sheet = try ScoreImporter.load(data, fileName: from.lastPathComponent)
        guard !Timeline.of(sheet).steps.isEmpty else { throw ScoreFormatError(loc("这份曲谱里没有可以弹奏的音符")) }
        let id = UUID().uuidString.lowercased(), p = try? ScorePackage(data)
        add(id, data: data, ext: from.pathExtension.lowercased(), title: [p?.title ?? "", sheet.title, from.deletingPathExtension().lastPathComponent].first { !$0.isEmpty }!, composer: [p?.composer ?? "", sheet.composer].first { !$0.isEmpty } ?? "")
        return id
    }

    /// 存入课包，逐份检查过才入库。编号相同就是更新，学习进度保留。
    @discardableResult
    func putCourse(_ data: Data) throws -> String {
        let p = try CoursePack.read(data); try p.verify()
        if p.id == Content.builtinCourse { throw ScoreFormatError(loc("这就是应用自带的入门课程，不用再导入")) }
        let old = state.items[p.id]
        if let old, !old.deleted, old.ext != CoursePack.fileExtension { throw ScoreFormatError(loc("课包的编号和一份曲谱重复了")) }
        var r = ItemRecord()
        r.title = p.title; r.composer = p.info.author; r.ext = CoursePack.fileExtension; r.difficulty = 1; r.measures = p.lessons.count; r.sha = sha256Hex(data)
        r.updatedAt = stamp(old?.updatedAt ?? 0); r.addedAt = old.flatMap { $0.deleted ? nil : $0.addedAt } ?? r.updatedAt
        try data.write(to: library.appendingPathComponent("\(p.id).\(r.ext)"), options: .atomic)
        state.items[p.id] = r; local.have[p.id] = r.sha
        saveLocal(); changed()
        return p.id
    }

    private func add(_ id: String, data: Data, ext: String, title: String, composer: String, score: Score? = nil) {
        var r = ItemRecord()
        r.title = title.isEmpty ? loc("未命名曲谱") : title; r.composer = composer.components(separatedBy: "\n")[0]; r.ext = ext; r.addedAt = stamp(0); r.updatedAt = r.addedAt
        describe(&r, data)
        r.sha = sha256Hex(data)
        do { try data.write(to: library.appendingPathComponent("\(id).\(ext)"), options: .atomic) } catch { NSApp.presentError(error); return }
        state.items[id] = r; local.have[id] = r.sha
        saveLocal(); changed()
    }

    /// 从内容算出难度、时长、小节数和各声部名称。
    private func describe(_ r: inout ItemRecord, _ data: Data) {
        guard let sheet = try? ScoreImporter.load(data, fileName: "x.\(r.ext)", partIndex: r.partNames.isEmpty ? nil : r.partIndex) else { return }
        let t = Timeline.of(sheet)
        r.measures = sheet.measures.count; r.seconds = Int(t.durationMs / 1000); r.difficulty = Difficulty.of(sheet, t); r.partNames = sheet.partNames; r.partIndex = sheet.partIndex
    }

    /// 换成练习另一个声部。
    func setPart(_ id: String, _ part: Int) {
        guard var r = state.items[id], r.partNames.indices.contains(part), let url = url(id), let data = try? Data(contentsOf: url) else { return }
        r.partIndex = part; describe(&r, data); r.updatedAt = stamp(r.updatedAt); state.items[id] = r
        changed()
    }

    /// 曲库里的文件被存过了。自动保存很频繁，内容没变就什么也不做。
    func saved(_ url: URL) {
        guard let id = id(of: url), var r = state.items[id], let data = try? Data(contentsOf: url) else { return }
        let sha = sha256Hex(data)
        guard sha != r.sha || sha != local.have[id] else { return }
        local.have[id] = sha; saveLocal()
        if let p = try? ScorePackage(data), let s = p.score.flatMap({ try? Score(xml: $0) }) {
            r.title = p.title.isEmpty ? r.title : p.title; r.composer = p.composer
            _ = s; describe(&r, data)
        }
        r.sha = sha; r.updatedAt = stamp(r.updatedAt)
        state.items[id] = r
        changed()
    }

    func rename(_ id: String, _ title: String) {
        guard var r = state.items[id], !title.isEmpty else { return }
        r.title = title; r.updatedAt = stamp(r.updatedAt); state.items[id] = r
        changed()
    }

    func remove(_ id: String) {
        guard var r = state.items[id] else { return }
        discard(id)
        r.deleted = true; r.sha = ""; r.updatedAt = stamp(r.updatedAt); state.items[id] = r
        changed()
    }

    /// 文件移到废纸篓，误删还能找回。
    private func discard(_ id: String) {
        guard let url = url(id) else { return }
        for d in NSDocumentController.shared.documents where d.fileURL?.standardizedFileURL == url.standardizedFileURL { d.close() }
        if isTest { try? FileManager.default.removeItem(at: url) } // 自检的临时文件不进用户的废纸篓
        else if FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        local.have[id] = nil; saveLocal()
    }

    // MARK: 与平板连接

    var macName: String { local.name }
    var isEnabled: Bool { local.enabled }
    var pads: [PairedDevice] { server.paired }

    /// 自检时只在本机回环地址上监听，不向局域网广播。
    private var isTest: Bool {
        #if DEBUG || SELFTEST
        return UserDefaults.standard.string(forKey: "storeDir") != nil
        #else
        return false
        #endif
    }

    func startIfNeeded() { if local.enabled { server.start(advertise: !isTest) } }
    func setEnabled(_ on: Bool) { local.enabled = on; saveLocal(); if on { server.start(advertise: !isTest) } else { server.stop() } }
    func setMacName(_ s: String) { let t = s.trimmingCharacters(in: .whitespaces); guard !t.isEmpty else { return }; local.name = String(t.prefix(40)); saveLocal(); server.rename(local.name); notify() }
    func setPairing(_ on: Bool) { if on, !local.enabled { setEnabled(true) }; server.acceptsPairing = on; notify() }

    private func handle(_ device: PairedDevice, _ op: String, _ body: JSONValue, _ blob: Data) async throws -> (JSONValue, Data) {
        let none = JSONValue.object([:])
        switch op {
        case "sync":
            let theirs = try JSONDecoder().decode(SyncState.self, from: JSONEncoder().encode(body))
            merge(theirs, from: device.id)
            let missing = state.items.filter { !$0.value.deleted && !$0.value.sha.isEmpty && local.have[$0.key] != $0.value.sha }, want = Set(missing.map(\.value.sha))
            // 文件还没传到这台 Mac 的，先不告诉别的平板，免得它来取却取不到；传到以后再通知（arrived）
            var visible = state
            for (id, r) in missing where theirs.items[id]?.sha != r.sha { visible.items[id] = nil }
            let mine = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(visible))
            return (.object(["state": mine, "want": .array(want.sorted().map { .string($0) })]), Data())
        case "get":
            guard let sha = body["sha"]?.string, let id = local.have.first(where: { $0.value == sha })?.key, let url = url(id) else { throw SyncError("missing", "Mac 上没有这个文件") }
            return (none, try Data(contentsOf: url))
        case "put":
            guard let sha = body["sha"]?.string, sha256Hex(blob) == sha else { throw SyncError("badFile", "文件传输不完整") }
            if receive(sha, blob) { arrived(from: device.id) }
            return (none, Data())
        case "recognize":
            try accept(device, body)
            return (none, Data())
        case "cancel":
            if let id = body["job"]?.string { cancel(id) }
            return (none, Data())
        default: throw SyncError("unknown", "这个版本的 Mac 端不支持此操作，请更新")
        }
    }

    private func merge(_ theirs: SyncState, from device: String) {
        let new = state.merged(theirs)
        guard new != state else { return }
        for (id, r) in new.items where r.deleted && state.items[id]?.deleted == false { discard(id) }
        state = new
        changed(from: device)
    }

    /// 曲谱文件传到后通知其他平板。一次传很多份时合成一次通知。
    private func arrived(from device: String) {
        senders.insert(device)
        announcing?.cancel()
        announcing = Task {
            try await Task.sleep(for: .milliseconds(300))
            let from = senders; senders = []
            server.broadcast("changed", except: from.count == 1 ? from.first : nil)
        }
    }
    private var senders: Set<String> = [], announcing: Task<Void, Error>?

    /// 收到文件：是曲库缺的就入库，返回真；否则当作待识别的照片暂存在内存里。
    private func receive(_ sha: String, _ data: Data) -> Bool {
        let ids = state.items.filter { !$0.value.deleted && $0.value.sha == sha && local.have[$0.key] != sha }.map(\.key)
        if ids.isEmpty {
            uploads.removeAll { $0.sha == sha }
            uploads.append((sha, data))
            while uploads.count > 40 || uploads.reduce(0, { $0 + $1.data.count }) > 400 << 20 { uploads.removeFirst() }
            return false
        }
        for id in ids {
            guard let url = url(id) else { continue }
            try? data.write(to: url, options: .atomic)
            local.have[id] = sha
            // 正开着这份曲谱、又没有未保存的修改时，换成新内容
            if let d = NSDocumentController.shared.documents.first(where: { $0.fileURL?.standardizedFileURL == url.standardizedFileURL }), !d.isDocumentEdited {
                try? d.revert(toContentsOf: url, ofType: d.fileType ?? "com.recordare.musicxml.compressed")
            }
        }
        saveLocal(); notify()
        return true
    }

    // MARK: 替平板识谱

    private func accept(_ device: PairedDevice, _ body: JSONValue) throws {
        guard let id = body["job"]?.string, UUID(uuidString: id) != nil, let pages = body["pages"]?.array, !pages.isEmpty, pages.count <= 20 else { throw SyncError("badFrame", "请求不完整") }
        // 同一个任务重复发来（平板重连后）只回报状态
        if state.items[id] != nil { report(Job(id: id, device: device.id, name: "", state: "done")); return }
        if let j = jobs[id], j.state != "failed" { report(j); return }
        var photos: [PhotoTools.Photo] = [], quads: [Quad?] = []
        for p in pages {
            guard let sha = p["sha"]?.string, let data = uploads.first(where: { $0.sha == sha })?.data, let photo = PhotoTools.load(data, name: "") else { throw SyncError("missing", "照片没有传完整，请重试") }
            photos.append(photo)
            let q = p["quad"]?.array?.compactMap { c -> CGPoint? in guard let a = c.array, a.count == 2, let x = a[0].double, let y = a[1].double else { return nil }; return CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1)) }
            quads.append(q.flatMap { $0.count == 4 && Quad($0).isUsable ? Quad($0) : nil })
        }
        let job = Job(id: id, device: device.id, name: String((body["name"]?.string ?? loc("平板拍的曲谱")).prefix(80)), state: "working", pages: pages.count, stage: "queued")
        jobs[id] = job; queue.append((job, photos, quads))
        report(job); notify()
        runNext()
    }

    private func report(_ j: Job) {
        var o: [String: JSONValue] = ["job": .string(j.id), "state": .string(j.state), "page": .int(Int64(j.page)), "pages": .int(Int64(j.pages)), "stage": .string(j.stage), "value": .double(j.value)]
        if let e = j.error { o["error"] = .string(e) }
        server.broadcast("job", .object(o))
    }

    private func cancel(_ id: String) { queue.removeAll { $0.0.id == id }; if jobs[id]?.state == "working" { jobs[id] = nil }; notify() }

    private func runNext() {
        guard !running, !queue.isEmpty else { return }
        running = true
        let (job, photos, quads) = queue.removeFirst()
        Task {
            do {
                let doc = try await ScoreDocument.recognize(photos, quads: quads, name: job.name) { page, stage, value in
                    guard var j = self.jobs[job.id] else { return }
                    j.page = page; j.stage = stage; j.value = value; self.jobs[job.id] = j
                    self.report(j); self.notify()
                }
                let data = try doc.data(ofType: "com.recordare.musicxml.compressed")
                // 平板中途取消了就不留结果
                if jobs[job.id] != nil {
                    add(job.id, data: data, ext: "mxl", title: doc.score?.title ?? job.name, composer: doc.score?.composer ?? "", score: doc.score)
                    var j = jobs[job.id]!; j.state = "done"; j.value = 1; jobs[job.id] = j
                    report(j)
                    tell(job.id, loc("识别好了：\(doc.score?.title ?? job.name)"), doc.issues.isEmpty ? loc("没有发现可疑的地方。") : loc("有 \(doc.issues.count) 处建议核对，点这里打开。"))
                }
            } catch {
                if var j = jobs[job.id] { j.state = "failed"; j.error = error.localizedDescription; jobs[job.id] = j; report(j) }
            }
            running = false; notify()
            runNext()
        }
    }

    private func tell(_ id: String, _ title: String, _ body: String) {
        if isTest { return }
        let c = UNUserNotificationCenter.current()
        c.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let n = UNMutableNotificationContent(); n.title = title; n.body = body; n.userInfo = ["item": id]
            c.add(UNNotificationRequest(identifier: id, content: n, trigger: nil))
        }
    }
}
