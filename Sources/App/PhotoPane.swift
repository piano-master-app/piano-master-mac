import AppKit
import PDFKit
import ScoreKit
import PracticeKit

/// 左边一栏：多张照片时的缩略图条、照片画布、底部操作。
final class PhotoPane: NSView {
    private unowned let doc: ScoreDocument
    let canvas = PhotoView(frame: .zero)
    private let strip = NSStackView(), stripScroll = NSScrollView()
    private let bar = NSStackView(), message = label("", .callout, .secondaryLabelColor)
    private let progress = NSProgressIndicator()
    private let empty = NSStackView()
    private let auto: ActionButton, turn: ActionButton, primary: ActionButton, all: ActionButton, cancel: ActionButton, again: ActionButton

    init(_ doc: ScoreDocument) {
        self.doc = doc
        auto = ActionButton(loc("找纸边"), symbol: "viewfinder", tip: loc("自动找出纸张的四个角")) { [weak doc] in
            guard let doc, let image = doc.images[doc.package.pages[doc.page].file] else { return }
            doc.setQuad(PhotoTools.findPaper(image), done: true)
        }
        turn = ActionButton(loc("旋转"), symbol: "rotate.right", tip: loc("顺时针转 90 度")) { [weak doc] in doc?.turnPage() }
        primary = ActionButton(loc("识别这一页")) { [weak doc] in doc?.recognize() }
        all = ActionButton(loc("识别全部")) { [weak doc] in doc?.recognize(all: true) }
        cancel = ActionButton(loc("取消")) { [weak doc] in if doc?.working != nil { doc?.cancelRecognition() } else { doc?.cancelReframe() } }
        again = ActionButton(loc("重新框选"), symbol: "crop", tip: loc("调整范围后重新识别这一页")) { [weak doc] in doc?.reframe() }
        super.init(frame: .zero)

        strip.orientation = .horizontal; strip.spacing = 8; strip.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        stripScroll.documentView = strip; stripScroll.hasHorizontalScroller = true; stripScroll.autohidesScrollers = true; stripScroll.drawsBackground = false
        strip.translatesAutoresizingMaskIntoConstraints = false
        progress.isIndeterminate = false; progress.maxValue = 1; progress.controlSize = .small
        primary.keyEquivalent = "\r"; primary.bezelColor = .controlAccentColor
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12); bar.spacing = 8
        message.setContentHuggingPriority(.init(1), for: .horizontal)
        for v in [message, progress, auto, turn, again, cancel, all, primary] as [NSView] { bar.addArrangedSubview(v) }
        progress.widthAnchor.constraint(equalToConstant: 120).isActive = true

        let icon = NSImageView(image: NSImage(systemSymbolName: "photo.badge.plus", accessibilityDescription: nil)!)
        icon.symbolConfiguration = .init(pointSize: 44, weight: .light); icon.contentTintColor = .secondaryLabelColor
        empty.orientation = .vertical; empty.spacing = 12
        for v in [icon, label(loc("把曲谱照片拖到这里"), .title2, bold: true), label(loc("支持 JPG、PNG、HEIC 和 PDF，可以一次放多页；也可以直接粘贴"), .callout, .secondaryLabelColor),
                  ActionButton(loc("选择照片…")) { [weak self] in self?.choose() }] as [NSView] { empty.addArrangedSubview(v) }

        for v in [stripScroll, canvas, bar, empty] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        stripHeight = stripScroll.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            stripScroll.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor), stripScroll.leadingAnchor.constraint(equalTo: leadingAnchor), stripScroll.trailingAnchor.constraint(equalTo: trailingAnchor), stripHeight,
            strip.heightAnchor.constraint(equalTo: stripScroll.heightAnchor),
            canvas.topAnchor.constraint(equalTo: stripScroll.bottomAnchor), canvas.leadingAnchor.constraint(equalTo: leadingAnchor), canvas.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.topAnchor.constraint(equalTo: canvas.bottomAnchor), bar.leadingAnchor.constraint(equalTo: leadingAnchor), bar.trailingAnchor.constraint(equalTo: trailingAnchor), bar.bottomAnchor.constraint(equalTo: bottomAnchor),
            empty.centerXAnchor.constraint(equalTo: canvas.centerXAnchor), empty.centerYAnchor.constraint(equalTo: canvas.centerYAnchor),
        ])
        canvas.onQuad = { [weak doc] q, done in doc?.setQuad(q, done: done) }
        canvas.onPick = { [weak doc] id in doc?.select(id) }
        canvas.onDrop = { [weak self] urls in self?.add(urls) }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    private var stripHeight: NSLayoutConstraint!

    func choose() {
        let p = NSOpenPanel()
        p.allowedContentTypes = PhotoTools.types; p.allowsMultipleSelection = true; p.prompt = loc("添加")
        guard let window else { return }
        p.beginSheetModal(for: window) { [weak self] r in if r == .OK { self?.add(p.urls) } }
    }

    func add(_ urls: [URL]) {
        let sorted = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        Task { [doc] in
            let photos = await Task.detached(priority: .userInitiated) { sorted.flatMap(PhotoTools.load) }.value
            if !photos.isEmpty { doc.add(photos) }
            var notes = sorted.filter { u in !photos.contains { $0.name == u.lastPathComponent } }.map { loc("“\($0.lastPathComponent)”打不开，可能已损坏或加了密码。") }
            notes += sorted.filter { $0.pathExtension.lowercased() == "pdf" && PDFDocument(url: $0).map { $0.pageCount > PhotoTools.maxPages } == true }.map { loc("“\($0.lastPathComponent)”太长，只放入了前 \(PhotoTools.maxPages) 页。") }
            if !notes.isEmpty, let window { let a = NSAlert(); a.messageText = photos.isEmpty ? loc("没能放入照片") : loc("有的内容没有放入"); a.informativeText = notes.joined(separator: "\n"); a.beginSheetModal(for: window, completionHandler: nil) }
        }
    }

    func paste() -> Bool {
        let b = NSPasteboard.general
        if let urls = b.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: PhotoTools.types.map(\.identifier)]) as? [URL], !urls.isEmpty { add(urls); return true }
        for t in [NSPasteboard.PasteboardType.png, .tiff, .init("public.jpeg"), .init("public.heic")] {
            if let d = b.data(forType: t), let p = PhotoTools.load(d, name: loc("粘贴的图片")) { doc.add([p]); return true }
        }
        return false
    }

    static let stages = ["prepare": loc("正在拉正照片…"), "clean": loc("正在去掉背面透字…"), "staffs": loc("正在找五线谱…"), "notes": loc("正在读音符…"), "details": loc("正在读指法…"), "marks": loc("正在读指法和记号…"), "done": loc("整理结果…")]

    func refresh() {
        let pages = doc.package.pages
        empty.isHidden = !pages.isEmpty; bar.isHidden = pages.isEmpty
        stripHeight.constant = pages.count > 1 ? 86 : 0
        strip.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if pages.count > 1 { for i in pages.indices { strip.addArrangedSubview(thumbnail(i)) } }
        guard pages.indices.contains(doc.page) else { canvas.show(nil, quad: nil, marks: []); return }
        let framing = doc.isFraming, info = pages[doc.page]
        if framing { canvas.show(doc.images[info.file], quad: info.quad, marks: []) } else { canvas.show(doc.flat(doc.page), quad: nil, marks: marks()) }
        refreshSelection(); refreshProgress()
    }

    private func marks() -> [PhotoView.Mark] {
        let quad = doc.package.pages[doc.page].quad, doubts = Set(doc.issues.compactMap(\.note))
        return doc.package.positions.compactMap { id, s in
            guard s.page == doc.page, doc.score?.note(id)?.pitch != nil else { return nil }
            return .init(id: id, point: quad.toFlat(s.point), doubt: doubts.contains(id))
        }
    }

    func refreshSelection(playing: [String] = []) {
        guard doc.package.pages.indices.contains(doc.page), !doc.isFraming else { canvas.highlight(selected: nil, focus: nil); return }
        let quad = doc.package.pages[doc.page].quad
        func at(_ id: String) -> CGPoint? { doc.package.positions[id].flatMap { $0.page == doc.page ? quad.toFlat($0.point) : nil } }
        canvas.highlight(selected: doc.selection.flatMap(at), focus: doc.focused.flatMap { $0.page == doc.page ? quad.toFlat($0.point) : nil }, playing: playing.compactMap(at))
    }

    func refreshProgress() {
        let framing = doc.isFraming, busy = doc.working != nil, info = doc.package.pages.indices.contains(doc.page) ? doc.package.pages[doc.page] : nil
        let left = doc.package.pages.filter { !$0.recognized }.count
        progress.isHidden = !busy; progress.doubleValue = doc.working?.value ?? 0
        for b in [auto, turn] { b.isHidden = !framing || busy }
        again.isHidden = framing || busy
        primary.isHidden = !framing || busy
        all.isHidden = !framing || busy || left < 2; all.title = loc("识别全部 \(left) 页")
        cancel.isHidden = !(busy || (framing && info?.recognized == true))
        if let w = doc.working {
            message.stringValue = (doc.package.pages.count > 1 ? loc("第 \(w.page + 1) 页 · ") : "") + (Self.stages[w.stage] ?? loc("正在准备…"))
        } else if framing {
            message.stringValue = info?.recognized == true ? loc("重新识别会替换这一页，手工改动会丢失") : loc("拖动四个角，框住要识别的这一首")
        } else {
            message.stringValue = loc("点音符可以对照；双击放大")
        }
    }

    private func thumbnail(_ i: Int) -> NSView {
        let page = doc.package.pages[i]
        let b = ActionButton("") { [weak doc] in doc?.page = i }
        b.isBordered = false; b.imagePosition = .imageOnly; b.imageScaling = .scaleProportionallyUpOrDown
        if let cg = doc.images[page.file] {
            let h: CGFloat = 62, w = min(max(h * CGFloat(cg.width) / CGFloat(cg.height), 40), 110)
            b.image = NSImage(size: NSSize(width: w, height: h), flipped: false) { r in
                NSGraphicsContext.current?.imageInterpolation = .medium
                NSGraphicsContext.current?.cgContext.draw(cg, in: r)
                return true
            }
            b.widthAnchor.constraint(equalToConstant: w + 6).isActive = true
        }
        b.heightAnchor.constraint(equalToConstant: 68).isActive = true
        b.wantsLayer = true; b.layer?.cornerRadius = 5
        b.layer?.borderWidth = i == doc.page ? 3 : 0; b.layer?.borderColor = NSColor.controlAccentColor.cgColor
        b.setAccessibilityLabel(loc("第 \(i + 1) 页") + (page.recognized ? loc("，已识别") : loc("，未识别")))
        b.toolTip = page.recognized ? loc("第 \(i + 1) 页") : loc("第 \(i + 1) 页（未识别）")
        b.alphaValue = page.recognized || i == doc.page ? 1 : 0.6
        return b
    }
}
