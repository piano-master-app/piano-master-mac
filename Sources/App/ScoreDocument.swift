import AppKit
import ScoreKit
import PracticeKit

/// 一份曲谱：照片、识别结果和人工修改。文件就是手机 / 平板端能直接导入的 .mxl。
@objc(ScoreDocument)
final class ScoreDocument: NSDocument {
    enum Change { case pages, score, selection, issues, progress }

    private(set) var package = ScorePackage()
    private(set) var score: Score?
    private(set) var issues: [Issue] = []
    private(set) var images: [String: CGImage] = [:]
    private(set) var selection: String?
    private(set) var measure: Int?
    /// 正在识别的页和进度；nil 表示没有在识别。
    private(set) var working: (page: Int, stage: String, value: Double)?
    var page = 0 { didSet { if page != oldValue { notify(.pages) } } }
    /// 已识别的页临时回到框选状态。
    private(set) var reframing: Set<String> = []
    /// 从 PDF 来的页，可以不经图像识别直接读。只在打开期间有效；转过方向的页不再算。
    private var origins: [String: PhotoTools.PDFPart] = [:]
    private var task: Task<Void, Never>?
    private var observers: [(Change) -> Void] = []
    let player = Player()

    func observe(_ f: @escaping (Change) -> Void) { observers.append(f) }
    private func notify(_ c: Change) { observers.forEach { $0(c) } }

    // MARK: 文件

    override class var autosavesInPlace: Bool { true }
    override class var readableTypes: [String] { ["com.recordare.musicxml.compressed", "com.recordare.musicxml.uncompressed"] }
    override class var writableTypes: [String] { ["com.recordare.musicxml.compressed"] }
    override class func isNativeType(_ type: String) -> Bool { type == "com.recordare.musicxml.compressed" }
    override func fileNameExtension(forType typeName: String, saveOperation: NSDocument.SaveOperationType) -> String? { "mxl" }

    override func read(from data: Data, ofType typeName: String) throws {
        let p = try ScorePackage(data), s = try p.score.map { try Score(xml: $0) }
        var pictures: [String: CGImage] = [:]
        for page in p.pages { if let d = p.files[page.file], let photo = PhotoTools.load(d, name: "") { pictures[page.file] = photo.image } }
        MainActor.assumeIsolated {
            package = p; images = pictures
            // 照片加好但还没识别的文件，里面是占位的空曲谱
            score = p.pages.isEmpty || p.pages.contains { $0.recognized } ? s : nil
            page = 0; selection = nil; measure = nil; reframing = []
            refreshIssues()
            notify(.pages); notify(.score)
        }
    }

    override func data(ofType typeName: String) throws -> Data {
        try MainActor.assumeIsolated {
            var p = package
            p.score = score?.data()
            p.title = score?.title ?? p.title
            p.composer = score?.composer ?? p.composer
            return try p.data()
        }
    }

    /// 曲库里的文件以编号命名，窗口上显示曲名。
    override var displayName: String! {
        get {
            guard let url = fileURL, MainActor.assumeIsolated({ Store.shared.id(of: url) }) != nil else { return super.displayName }
            let t = MainActor.assumeIsolated { score?.title ?? package.title }
            return t.isEmpty ? loc("未命名曲谱") : t
        }
        set { super.displayName = newValue }
    }

    override func save(to url: URL, ofType type: String, for op: NSDocument.SaveOperationType, completionHandler: @escaping (Error?) -> Void) {
        super.save(to: url, ofType: type, for: op) { error in
            if error == nil { MainActor.assumeIsolated { Store.shared.saved(url) } }
            completionHandler(error)
        }
    }

    /// 新建的曲谱按 ⌘S 直接进曲库，不必选位置；另存到别处用“导出”。
    override func save(_ sender: Any?) {
        if fileURL == nil { MainActor.assumeIsolated { Store.shared.adopt(self) } } else { super.save(sender) }
    }

    override func makeWindowControllers() { addWindowController(ScoreWindowController(document: self)) }

    override func close() {
        task?.cancel(); player.stop()
        super.close()
    }

    /// 新文件默认用曲名命名。
    override func defaultDraftName() -> String {
        let t = MainActor.assumeIsolated { score?.title ?? "" }
        return t.isEmpty ? loc("未命名曲谱") : t.replacingOccurrences(of: "/", with: "-")
    }

    // MARK: 撤销：整份状态存一次。曲谱几十 KB，照片只存引用，开销很小

    private struct Snapshot { var package: ScorePackage; var xml: Data?; var images: [String: CGImage]; var selection: String?; var page: Int }
    private func snapshot() -> Snapshot { Snapshot(package: package, xml: score?.data(), images: images, selection: selection, page: page) }

    override init() {
        super.init()
        // 系统默认按“事件”合并撤销步骤，而识别完成、照片读完都不在事件里，会和后面第一次修改并成一步。
        // 所以关掉自动合并，每次修改在 register 里自己成对地开始和结束。
        undoManager?.groupsByEvent = false
    }

    private func register(_ name: String, _ before: Snapshot) {
        // 撤销、重做进行中时，系统已经开好了一步
        let own = undoManager.map { !$0.isUndoing && !$0.isRedoing } ?? false
        if own { undoManager?.beginUndoGrouping() }
        defer { if own { undoManager?.endUndoGrouping() } }
        undoManager?.registerUndo(withTarget: self) { d in
            MainActor.assumeIsolated {
                let now = d.snapshot()
                d.package = before.package; d.images = before.images
                d.score = before.xml.flatMap { try? Score(xml: $0) }
                d.selection = before.selection.flatMap { d.score?.note($0) == nil ? nil : $0 }
                d.page = min(before.page, max(d.package.pages.count - 1, 0))
                d.reframing = []
                d.register(name, now)
                d.refreshIssues()
                d.notify(.pages); d.notify(.score)
            }
        }
        undoManager?.setActionName(name)
    }

    /// 所有对曲谱的修改都走这里。
    func edit(_ name: String, _ change: (Score) -> String?) {
        guard let score, working == nil else { NSSound.beep(); return }
        let before = snapshot()
        if let id = change(score) { selection = id }
        if let s = selection, score.note(s) == nil { selection = nil }
        if let s = selection { package.doubts.removeAll { $0.note == s }; measure = score.note(s)?.measure }
        measure = measure.map { min($0, score.measures.count - 1) }
        register(name, before)
        refreshIssues()
        notify(.score)
    }

    private func refreshIssues() {
        issues = score?.issues(doubts: package.doubts) ?? []
        notify(.issues)
    }

    // MARK: 选中

    func select(_ id: String?, sound: Bool = true) {
        guard id == nil || score?.note(id!) != nil else { return }
        selection = id
        if let id, let n = score?.note(id) {
            measure = n.measure
            if let p = package.positions[id]?.page, p != page, package.pages.indices.contains(p) { page = p }
            if sound, let p = n.pitch { player.tap(p.midi) }
        }
        notify(.selection)
    }

    func select(measure i: Int?) { selection = nil; measure = i; notify(.selection) }

    /// 左右键：同一只手里前后移动，和弦里的音依次经过。
    func step(_ by: Int) {
        guard let score, !score.notes.isEmpty else { return }
        guard let s = selection, let n = score.note(s) else { select(score.notes.first { $0.measure >= (measure ?? 0) }?.id); return }
        let line = score.notes.filter { $0.staff == n.staff }
        if let i = line.firstIndex(where: { $0.id == s }), line.indices.contains(i + by) { select(line[i + by].id) }
    }

    /// 看下一条可疑处。
    func nextIssue(_ by: Int) {
        guard !issues.isEmpty else { return }
        let at = issues.firstIndex { $0.note != nil && $0.note == selection } ?? (by > 0 ? -1 : 0)
        show(issues[(at + by + issues.count) % issues.count])
    }

    func show(_ issue: Issue) {
        if let id = issue.note { select(id) } else { select(measure: issue.measure) }
        if let s = issue.spot { page = s.page; notify(.selection) }
        focused = issue.spot
        notify(.issues)
    }
    /// 正在看的可疑位置，照片上画圈。
    private(set) var focused: ScorePackage.Spot?

    /// “没问题，不用改”：从清单里去掉。
    func dismiss(_ issue: Issue) {
        let before = snapshot()
        package.doubts.removeAll { d in issue.note != nil ? d.note == issue.note : d.spot == issue.spot && d.kind == .missed }
        register(loc("忽略可疑处"), before)
        refreshIssues()
    }

    // MARK: 照片

    func add(_ photos: [PhotoTools.Photo]) {
        guard !photos.isEmpty else { return }
        let before = snapshot(), first = package.pages.count
        var parts: [(String, CGImage)] = []
        for p in photos {
            var i = package.pages.count + 1
            while package.files["pianomaster/pages/\(i).jpg"] != nil { i += 1 }
            let file = "pianomaster/pages/\(i).jpg"
            package.files[file] = p.data; images[file] = p.image
            package.pages.append(.init(file: file, width: p.image.width, height: p.image.height))
            if let o = p.origin { origins[file] = o; parts.append((file, p.image)) } else { findPaper(file, p.image) }
        }
        if package.sourceName.isEmpty { package.sourceName = photos[0].name; package.sourceKind = "photo" }
        register(loc("添加照片"), before)
        page = first
        notify(.pages)
        if !parts.isEmpty { readDirectly(parts) }
    }

    private func findPaper(_ file: String, _ image: CGImage) {
        Task.detached(priority: .userInitiated) {
            let quad = PhotoTools.findPaper(image)
            await MainActor.run {
                guard quad != .full, let k = self.package.pages.firstIndex(where: { $0.file == file }), self.package.pages[k].quad == .full, !self.package.pages[k].recognized else { return }
                self.package.pages[k].quad = quad; self.notify(.pages)
            }
        }
    }

    /// 制谱软件导出的 PDF 不必框选，放进来就直接读完；扫描件照旧由用户框好再识别。
    private func readDirectly(_ parts: [(file: String, image: CGImage)]) {
        Task { @MainActor in
            var ready: [String] = []
            for (file, image) in parts {
                guard let o = origins[file] else { continue }
                if await o.file.read() != nil { ready.append(file) } else { findPaper(file, image) }
            }
            while working != nil { try? await Task.sleep(for: .milliseconds(200)) }
            // 等待的时候用户可能已经识别、移除或另外框选了
            let targets = package.pages.indices.filter { ready.contains(package.pages[$0].file) && !package.pages[$0].recognized && package.pages[$0].quad == .full && origins[package.pages[$0].file] != nil }
            if !targets.isEmpty { recognize(targets) }
        }
    }

    var isFraming: Bool { package.pages.indices.contains(page) && (!package.pages[page].recognized || reframing.contains(package.pages[page].file)) }

    func reframe() { if package.pages.indices.contains(page) { reframing.insert(package.pages[page].file); notify(.pages) } }
    func cancelReframe() { if package.pages.indices.contains(page) { reframing.remove(package.pages[page].file); notify(.pages) } }

    /// 拖动四角时连续调用，松手后 done 为真才记一步撤销。
    private var dragging: Snapshot?
    func setQuad(_ quad: Quad, done: Bool) {
        guard package.pages.indices.contains(page) else { return }
        if dragging == nil { dragging = snapshot() }
        if quad.isUsable { package.pages[page].quad = quad }
        if done, let b = dragging { dragging = nil; register(loc("调整范围"), b); notify(.pages) }
    }

    func turnPage() {
        guard package.pages.indices.contains(page), working == nil else { return }
        let file = package.pages[page].file
        guard let image = images[file], let turned = PhotoTools.turn(image), let photo = PhotoTools.encode(turned, name: "") else { return }
        let before = snapshot()
        origins[file] = nil
        images[file] = photo.image; package.files[file] = photo.data
        package.pages[page].width = photo.image.width; package.pages[page].height = photo.image.height
        // 四个角跟着转：(x, y) → (1 − y, x)，左下角成为新的左上角
        let p = package.pages[page].quad.points.map { CGPoint(x: 1 - $0.y, y: $0.x) }
        package.pages[page].quad = Quad([p[3], p[0], p[1], p[2]])
        for (id, s) in package.positions where s.page == page { package.positions[id]?.point = CGPoint(x: 1 - s.point.y, y: s.point.x) }
        register(loc("旋转照片"), before)
        notify(.pages)
    }

    func removePage() {
        guard package.pages.indices.contains(page), working == nil else { return }
        let before = snapshot(), i = page, old = package.pages[i]
        if let r = measures(ofPage: i), let score {
            if r.count >= score.measures.count { self.score = nil } else { score.removeMeasures(r); score.renumberAll() }
        }
        package.pages.remove(at: i); package.files[old.file] = nil; images[old.file] = nil
        package.positions = package.positions.filter { $0.value.page != i }.mapValues { .init(page: $0.page > i ? $0.page - 1 : $0.page, point: $0.point) }
        package.doubts = package.doubts.filter { $0.spot?.page != i && ($0.note == nil || score?.note($0.note!) != nil) }
        for k in package.doubts.indices { if let s = package.doubts[k].spot, s.page > i { package.doubts[k].spot = .init(page: s.page - 1, point: s.point) } }
        selection = nil; measure = nil
        page = max(0, min(i, package.pages.count - 1))
        register(loc("移除照片"), before)
        refreshIssues(); notify(.pages); notify(.score)
    }

    func setReviewed(_ on: Bool) {
        let before = snapshot()
        for i in package.pages.indices { package.pages[i].reviewed = on }
        register(on ? loc("标为已核对") : loc("取消已核对"), before)
        notify(.issues)
    }

    /// 拉正后的图，界面显示用。
    func flat(_ i: Int) -> CGImage? {
        let p = package.pages[i]
        if let c = flatCache, c.file == p.file, c.quad == p.quad, c.width == p.width { return c.image }
        guard let image = images[p.file], let f = PhotoTools.flatten(image, p.quad) else { return nil }
        flatCache = (p.file, p.quad, p.width, f)
        return f
    }
    private var flatCache: (file: String, quad: Quad, width: Int, image: CGImage)?

    // MARK: 识别

    /// 这一页的音所在的小节范围。手工插入的小节没有位置，归到前一页。
    private func measures(ofPage i: Int) -> ClosedRange<Int>? {
        guard let score else { return nil }
        let mine = score.notes.filter { package.positions[$0.id]?.page == i }.map(\.measure)
        guard let a = mine.min(), let b = mine.max() else { return nil }
        let next = score.notes.filter { (package.positions[$0.id]?.page ?? -1) > i }.map(\.measure).min() ?? score.measures.count
        return a...max(a, b, next - 1)
    }

    /// 识别当前页；`all` 为真时把还没识别的页按顺序都识别完。
    func recognize(all: Bool = false) {
        guard !package.pages.isEmpty else { return }
        recognize(all ? package.pages.indices.filter { !package.pages[$0].recognized } : [page])
    }

    private func recognize(_ targets: [Int]) {
        guard working == nil, let first = targets.first else { return }
        player.stop()
        working = (first, "", 0); notify(.progress)
        task = Task { @MainActor in
            for i in targets {
                do { try await recognize(page: i) } catch is CancellationError { break } catch {
                    page = i
                    working = nil; notify(.progress)
                    presentError(error)
                    return
                }
            }
            working = nil
            if targets.count > 1 { page = first }
            notify(.progress)
            if fileURL == nil, score != nil { Store.shared.adopt(self) }
        }
    }

    func cancelRecognition() { task?.cancel() }

    /// 不开窗口，直接识别几张照片并返回曲谱文件。平板交来的任务走这里。
    /// - quads: 平板上框好的范围；nil 表示自动找纸边
    static func recognize(_ photos: [PhotoTools.Photo], quads: [Quad?], name: String, progress: @escaping (Int, String, Double) -> Void) async throws -> ScoreDocument {
        let d = ScoreDocument()
        d.add(photos)
        d.package.sourceName = name
        for (i, q) in quads.enumerated() where d.package.pages.indices.contains(i) {
            let image = photos[i].image
            if let q { d.package.pages[i].quad = q } else { d.package.pages[i].quad = await Task.detached { PhotoTools.findPaper(image) }.value }
        }
        d.observe { [weak d] c in if case .progress = c, let w = d?.working { progress(w.page, w.stage, w.value) } }
        for i in d.package.pages.indices { try await d.recognize(page: i) }
        d.working = nil
        if d.score?.title.isEmpty != false { d.score?.title = name }
        return d
    }

    private func recognize(page i: Int) async throws {
        page = i
        working = (i, "prepare", 0); notify(.progress)
        let info = package.pages[i]
        guard let image = images[info.file] else { return }
        let quad = info.quad
        if quad == .full, let o = origins[info.file], let all = await o.file.read(progress: { [weak self] stage, value in
            guard let self, self.working != nil else { return }
            self.working = (i, stage, value); self.notify(.progress)
        }), all.pages.indices.contains(o.page) {
            try Task.checkCancellation()
            if let raw = all.pages[o.page] { put(try RecognizedPage(raw, texts: [], quad: .full, page: i), page: i) } else {
                // 封面、说明这类没有谱的页
                let before = snapshot()
                package.pages[i].recognized = true; reframing.remove(info.file)
                register(loc("识别"), before); notify(.pages)
            }
            return
        }
        let (url, texts) = try await Task.detached(priority: .userInitiated) {
            guard let flat = PhotoTools.flatten(image, quad) else { throw Engine.Failure.failed(loc("框选的范围无法拉正")) }
            return (try PhotoTools.writePNG(flat), PhotoTools.readText(flat))
        }.value
        defer { try? FileManager.default.removeItem(at: url) }
        let raw = try await Engine.shared.recognize(url) { [weak self] stage, value in
            guard let self, self.working != nil else { return }
            self.working = (i, stage, value); self.notify(.progress)
        }
        try Task.checkCancellation()
        let result = try RecognizedPage(raw, texts: texts, quad: quad, page: i)
        guard !result.score.notes.isEmpty else { throw Engine.Failure.notAScore }
        put(result, page: i)
    }

    /// 把一页的结果并进曲谱。
    private func put(_ result: RecognizedPage, page i: Int) {
        let before = snapshot()
        let old = measures(ofPage: i)
        // 替换这一页原来的小节；没有的话接在前面各页之后
        let at = old?.lowerBound ?? package.pages.indices.prefix(i).reversed().compactMap { measures(ofPage: $0)?.upperBound }.first.map { $0 + 1 } ?? 0
        package.positions = package.positions.filter { $0.value.page != i }
        package.doubts.removeAll { $0.spot?.page == i || ($0.note.flatMap { score?.note($0)?.measure }).map { old?.contains($0) ?? false } ?? false }
        var renamed: [String: String] = [:]
        if let score, let old, old.count < score.measures.count {
            score.removeMeasures(old)
            renamed = score.append(result.score, at: at)
        } else if let score, old == nil {
            renamed = score.append(result.score, at: at)
        } else {
            let (title, composer) = (score?.title ?? "", score?.composer ?? "")
            score = result.score
            if !title.isEmpty { score?.title = title }
            if !composer.isEmpty { score?.composer = composer }
        }
        for (id, p) in result.positions { package.positions[renamed[id] ?? id] = .init(page: i, point: p) }
        package.doubts += result.doubts.map { d in var d = d; d.note = d.note.map { renamed[$0] ?? $0 }; return d }
        if score?.title.isEmpty == true, let t = result.title { score?.title = t }
        package.pages[i].recognized = true; package.pages[i].reviewed = false
        reframing.remove(package.pages[i].file)
        selection = nil; measure = nil; focused = nil
        register(loc("识别"), before)
        refreshIssues(); notify(.pages); notify(.score)
    }

    // MARK: 试听

    func togglePlay() {
        if player.isPlaying { player.stop(); return }
        guard let score else { return }
        let from: Double
        if let s = selection.flatMap({ score.note($0) }) { from = score.start(of: s.measure) + s.onset } else { from = score.start(of: measure ?? 0) }
        do { try player.play(score.sounds(), from: from, bpm: score.tempo.bpm ?? 90) } catch { presentError(error) }
        notify(.progress)
    }
}
