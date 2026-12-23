import CoreGraphics
import Foundation

/// 与手机 / 平板端交换的曲谱文件，格式见 docs/score-format.md：标准 .mxl，附加信息放在 pianomaster/ 下。
public struct ScorePackage {
    public struct Page {
        public var file: String
        public var width: Int
        public var height: Int
        public var reviewed: Bool
        /// 曲谱在照片上的四个角。
        public var quad: Quad
        /// 已经识别过，曲谱里有它的内容。
        public var recognized: Bool
        public init(file: String, width: Int, height: Int, reviewed: Bool = false, quad: Quad = .full, recognized: Bool = false) {
            self.file = file; self.width = width; self.height = height; self.reviewed = reviewed; self.quad = quad; self.recognized = recognized
        }
    }

    /// 某个音在第几张照片的什么位置。
    public struct Spot: Equatable {
        public var page: Int
        public var point: CGPoint
        public init(page: Int, point: CGPoint) { self.page = page; self.point = point }
    }

    /// 识别时觉得可疑、需要人看一眼的地方。
    public struct Doubt: Equatable {
        public enum Kind: String { case noHead, pitch, missed, finger, rhythm }
        public var kind: Kind
        public var note: String?
        public var spot: Spot?
        public init(kind: Kind, note: String? = nil, spot: Spot? = nil) { self.kind = kind; self.note = note; self.spot = spot }
    }

    public var score: Data?
    public var title = ""
    public var composer = ""
    public var createdAt = Date()
    public var sourceKind = "photo"
    public var sourceName = ""
    public var pages: [Page] = []
    public var positions: [String: Spot] = [:]
    public var doubts: [Doubt] = []
    /// 照片等文件的内容，键为包内路径。
    public var files: [String: Data] = [:]
    /// 读进来但不认识的内容，保存时原样写回。
    var extraManifest: [String: Any] = [:]
    var extraEntries: [Zip.Entry] = []

    public static let generator = "Piano Master Mac"
    static let mimetype = "application/vnd.recordare.musicxml"

    public init() {}

    public init(_ data: Data) throws {
        let entries: [Zip.Entry]
        if data.starts(with: [0x50, 0x4B]) {
            entries = try Zip.read(data)
        } else {
            // 未压缩的 .musicxml
            score = data; sourceKind = "musicxml"
            return
        }
        let byName = Dictionary(entries.map { ($0.name, $0.data) }, uniquingKeysWith: { a, _ in a })
        var main = "score.musicxml"
        if let c = byName["META-INF/container.xml"], let doc = try? XMLDocument(data: c, options: [.nodeLoadExternalEntitiesNever]),
           let path = (try? doc.nodes(forXPath: "//*[local-name()='rootfile']/@full-path"))?.first?.stringValue { main = path }
        score = byName[main]
        var known: Set<String> = ["mimetype", "META-INF/container.xml", main, "pianomaster/manifest.json"]
        guard let raw = byName["pianomaster/manifest.json"], let m = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            if score == nil { throw Zip.Failure.damaged }
            sourceKind = "musicxml"
            extraEntries = entries.filter { !known.contains($0.name) }
            return
        }
        title = m["title"] as? String ?? ""
        composer = m["composer"] as? String ?? ""
        createdAt = (m["createdAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) } ?? Date()
        let source = m["source"] as? [String: Any]
        sourceKind = source?["kind"] as? String ?? "musicxml"
        sourceName = source?["name"] as? String ?? ""
        for p in m["pages"] as? [[String: Any]] ?? [] {
            guard let file = p["file"] as? String, let bytes = byName[file] else { continue }
            let corners = (p["quad"] as? [[Double]]).flatMap { q in q.count == 4 && q.allSatisfy { $0.count == 2 } ? Quad(q.map { CGPoint(x: $0[0], y: $0[1]) }) : nil }
            pages.append(Page(file: file, width: p["width"] as? Int ?? 0, height: p["height"] as? Int ?? 0, reviewed: p["reviewed"] as? Bool ?? false,
                              quad: corners ?? .full, recognized: p["recognized"] as? Bool ?? (score != nil)))
            files[file] = bytes; known.insert(file)
        }
        func spot(_ v: Any?) -> Spot? {
            guard let a = v as? [NSNumber], a.count == 3 else { return nil }
            return Spot(page: a[0].intValue, point: CGPoint(x: a[1].doubleValue, y: a[2].doubleValue))
        }
        for (id, v) in m["positions"] as? [String: Any] ?? [:] { if let s = spot(v) { positions[id] = s } }
        for d in m["doubts"] as? [[String: Any]] ?? [] {
            if let kind = (d["kind"] as? String).flatMap(Doubt.Kind.init) { doubts.append(Doubt(kind: kind, note: d["note"] as? String, spot: spot(d["at"]))) }
        }
        extraManifest = m.filter { !["format", "generator", "title", "composer", "createdAt", "source", "pages", "positions", "doubts"].contains($0.key) }
        extraEntries = entries.filter { !known.contains($0.name) }
    }

    public func data() throws -> Data {
        func at(_ s: Spot) -> [Any] { [s.page, (s.point.x * 10_000).rounded() / 10_000, (s.point.y * 10_000).rounded() / 10_000] }
        var m = extraManifest
        m["format"] = 1
        m["generator"] = Self.generator
        m["title"] = title
        m["composer"] = composer
        m["createdAt"] = ISO8601DateFormatter().string(from: createdAt)
        m["source"] = ["kind": sourceKind, "name": sourceName]
        m["pages"] = pages.map { p -> [String: Any] in
            ["file": p.file, "width": p.width, "height": p.height, "reviewed": p.reviewed, "recognized": p.recognized,
             "quad": p.quad.points.map { [($0.x * 10_000).rounded() / 10_000, ($0.y * 10_000).rounded() / 10_000] }]
        }
        m["positions"] = positions.mapValues(at)
        if !doubts.isEmpty {
            m["doubts"] = doubts.map { d -> [String: Any] in
                var o: [String: Any] = ["kind": d.kind.rawValue]
                if let n = d.note { o["note"] = n }
                if let s = d.spot { o["at"] = at(s) }
                return o
            }
        }
        let container = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<container><rootfiles><rootfile full-path=\"score.musicxml\" media-type=\"application/vnd.recordare.musicxml+xml\"/></rootfiles></container>\n"
        var entries = [
            Zip.Entry(name: "mimetype", data: Data(Self.mimetype.utf8)),
            Zip.Entry(name: "META-INF/container.xml", data: Data(container.utf8)),
            Zip.Entry(name: "score.musicxml", data: score ?? Data(Self.empty.utf8)),
            Zip.Entry(name: "pianomaster/manifest.json", data: try JSONSerialization.data(withJSONObject: m, options: [.sortedKeys, .withoutEscapingSlashes])),
        ]
        for p in pages { if let d = files[p.file] { entries.append(.init(name: p.file, data: d)) } }
        return Zip.write(entries + extraEntries)
    }

    /// 还没识别就保存时用的空曲谱，保证文件始终是合法的 .mxl。
    static let empty = """
        <?xml version="1.0" encoding="UTF-8"?>
        <score-partwise version="4.0"><part-list><score-part id="P1"><part-name>Piano</part-name></score-part></part-list><part id="P1"><measure number="1"><attributes><divisions>24</divisions><key><fifths>0</fifths></key><time><beats>4</beats><beat-type>4</beat-type></time><staves>2</staves><clef number="1"><sign>G</sign><line>2</line></clef><clef number="2"><sign>F</sign><line>4</line></clef></attributes><note><rest measure="yes"/><duration>96</duration><voice>1</voice><staff>1</staff></note><backup><duration>96</duration></backup><note><rest measure="yes"/><duration>96</duration><voice>5</voice><staff>2</staff></note></measure></part></score-partwise>
        """
}
