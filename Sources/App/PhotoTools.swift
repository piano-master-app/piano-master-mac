import AppKit
import CoreImage
import PDFKit
import ScoreKit
import UniformTypeIdentifiers
import Vision
import PracticeKit

/// 照片的读取、摆正和文字识别。都可以在后台线程上跑。
enum PhotoTools {
    static let context = CIContext()
    static let types: [UTType] = [.jpeg, .png, .heic, .heif, .tiff, .webP, .bmp, .pdf]
    static let longest: CGFloat = 4000
    static let maxPages = 60

    /// 是不是要识别的照片或 PDF。
    static func accepts(_ url: URL) -> Bool { UTType(filenameExtension: url.pathExtension.lowercased()).map { t in types.contains { t.conforms(to: $0) } } ?? false }

    struct Photo {
        var data: Data  // JPEG，方向已摆正
        var image: CGImage
        var name: String
        var origin: PDFPart?
    }

    /// 图是从哪份 PDF 的第几页来的。同一份 PDF 的各页共用一个 `file`，只读一次。
    struct PDFPart { let file: PDFFile; let page: Int }

    final class PDFFile: @unchecked Sendable {
        let url: URL
        @MainActor private var reading: Task<PDFReading?, Never>?
        init(_ url: URL) { self.url = url }

        /// 不经过图像识别，直接读出曲谱；不能直接读的是 nil。
        @MainActor func read(progress: @escaping (String, Double) -> Void = { _, _ in }) async -> PDFReading? {
            if reading == nil { reading = Task { [url] in (try? await Engine.shared.read(pdf: url, progress: progress)) ?? nil } }
            return await reading!.value
        }
    }

    /// 读一个文件。PDF 每页算一张。
    static func load(_ url: URL) -> [Photo] {
        let name = url.lastPathComponent
        if url.pathExtension.lowercased() == "pdf" {
            guard let pdf = PDFDocument(url: url) else { return [] }
            let file = PDFFile(url)
            return (0..<min(pdf.pageCount, maxPages)).compactMap { i in
                guard let page = pdf.page(at: i), var p = render(page).flatMap({ encode($0, name: name) }) else { return nil }
                p.origin = PDFPart(file: file, page: i)
                return p
            }
        }
        guard let data = try? Data(contentsOf: url) else { return [] }
        return load(data, name: name).map { [$0] } ?? []
    }

    static func load(_ data: Data, name: String) -> Photo? {
        guard let ci = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return nil }
        let k = min(1, longest / max(ci.extent.width, ci.extent.height))
        let scaled = k < 1 ? ci.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: k]) : ci
        guard let cg = context.createCGImage(scaled, from: scaled.extent.integral, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
        // 本来就是摆正的 JPEG 时直接留用原文件，不再压缩一遍
        let turned = (CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any])?[kCGImagePropertyOrientation] as? Int ?? 1
        if data.starts(with: [0xFF, 0xD8]), k == 1, turned == 1 { return Photo(data: data, image: cg, name: name) }
        return encode(cg, name: name)
    }

    static func encode(_ image: CGImage, name: String) -> Photo? {
        guard let d = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.88]) else { return nil }
        return Photo(data: d, image: image, name: name)
    }

    private static func render(_ page: PDFPage) -> CGImage? {
        let box = page.bounds(for: .cropBox), turned = page.rotation % 180 != 0
        let size = turned ? CGSize(width: box.height, height: box.width) : box.size
        let k = min(220 / 72, longest / max(size.width, size.height))
        guard let c = CGContext(data: nil, width: Int(size.width * k), height: Int(size.height * k), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
        c.scaleBy(x: k, y: k)
        page.draw(with: .cropBox, to: c)
        return c.makeImage()
    }

    /// 顺时针转 90 度。
    static func turn(_ image: CGImage) -> CGImage? {
        let ci = CIImage(cgImage: image).oriented(.right)
        return context.createCGImage(ci, from: ci.extent)
    }

    /// 把框出的四边形拉成长方形。
    static func flatten(_ image: CGImage, _ quad: Quad) -> CGImage? {
        if quad == .full { return image }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        func v(_ i: Int) -> CIVector { CIVector(x: quad.points[i].x * w, y: (1 - quad.points[i].y) * h) }
        let size = quad.flatSize(in: CGSize(width: w, height: h))
        let ci = CIImage(cgImage: image).applyingFilter("CIPerspectiveCorrection", parameters: [
            "inputTopLeft": v(0), "inputTopRight": v(1), "inputBottomRight": v(2), "inputBottomLeft": v(3), "inputCrop": true,
        ])
        guard ci.extent.width > 1, ci.extent.height > 1 else { return nil }
        let fit = ci.transformed(by: CGAffineTransform(scaleX: size.width / ci.extent.width, y: size.height / ci.extent.height))
        return context.createCGImage(fit, from: CGRect(origin: fit.extent.origin, size: size), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    /// 找出纸张的四个角。找不到，或找到的范围小得不合理时，用整张照片。
    static func findPaper(_ image: CGImage) -> Quad {
        let r = VNDetectDocumentSegmentationRequest()
        try? VNImageRequestHandler(cgImage: image).perform([r])
        guard let o = r.results?.first, o.confidence > 0.6 else { return .full }
        let q = Quad([o.topLeft, o.topRight, o.bottomRight, o.bottomLeft].map { CGPoint(x: min(max($0.x, 0), 1), y: min(max(1 - $0.y, 0), 1)) })
        let p = q.points
        let area = abs((0..<4).reduce(0.0) { $0 + Double(p[$1].x * p[($1 + 1) % 4].y - p[($1 + 1) % 4].x * p[$1].y) }) / 2
        return q.isUsable && area > 0.3 ? q : .full
    }

    /// 读照片上的文字（曲名、速度、表情术语）。只用系统自带的识别，不联网。
    static func readText(_ image: CGImage) -> [ReadText] {
        let r = VNRecognizeTextRequest()
        r.recognitionLevel = .accurate
        r.recognitionLanguages = ["zh-Hans", "en-US"]
        r.usesLanguageCorrection = false
        r.minimumTextHeight = 0.008
        try? VNImageRequestHandler(cgImage: image).perform([r])
        return (r.results ?? []).compactMap { o in
            guard o.confidence >= 0.3, let t = o.topCandidates(1).first else { return nil }
            let b = o.boundingBox
            return ReadText(text: t.string, box: CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height))
        }
    }

    static func writePNG(_ image: CGImage) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pm-\(UUID().uuidString).png")
        guard let d = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw Engine.Failure.failed(loc("照片无法转换")) }
        try d.write(to: url)
        return url
    }
}
