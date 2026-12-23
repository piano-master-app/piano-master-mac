import CoreGraphics
import Foundation

/// 识谱引擎对一页给出的结果，格式见 engine/pm_engine/recognize.py。坐标是占拉正后那张图的比例。
public struct Recognition: Decodable {
    public struct Item: Decodable {
        public var id: String
        public var at: [Double]?
        public var finger: Int?
        public var sure: Double?
    }
    public struct Mark: Decodable {
        public var kind: String
        public var note: Int?
        public var x: Double?
        public var y: Double?
    }
    public struct StaffBox: Decodable {
        public var system: Int
        public var upper: Bool
        public var left: Double
        public var right: Double
        public var top: Double
        public var bottom: Double
    }
    public var xml: String
    public var notes: [Item]
    public var doubts: [Mark]
    public var staffs: [StaffBox]
}

/// 直接读一份 PDF 的结果。没有谱的页（封面、说明）是 nil。
public struct PDFReading: Decodable {
    public var title: String
    public var composer: String
    public var pages: [Recognition?]
}

/// 从照片上读到的一段文字，坐标同上。
public struct ReadText {
    public var text: String
    public var box: CGRect
    public init(text: String, box: CGRect) { self.text = text; self.box = box }
}

/// 一页识别完、可以并入曲谱的内容。
public struct RecognizedPage {
    public var score: Score
    public var positions: [String: CGPoint]  // 照片上的比例坐标
    public var doubts: [ScorePackage.Doubt]  // page 由调用方填
    public var title: String?

    /// - texts: 系统文字识别读出的内容，用来补上曲名、速度和表情文字
    public init(_ r: Recognition, texts: [ReadText], quad: Quad, page: Int) throws {
        score = try Score(xml: Data(r.xml.utf8))
        // 单件乐器的谱子不必在第一行前面写乐器名
        for p in try score.document.nodes(forXPath: "//part-name") { (p as? XMLElement)?.set("print-object", "no") }
        positions = [:]; doubts = []
        var flat: [String: CGPoint] = [:]
        for n in r.notes {
            if let a = n.at, a.count == 2 { flat[n.id] = CGPoint(x: a[0], y: a[1]); positions[n.id] = quad.toPhoto(flat[n.id]!) }
            if let f = n.finger { score.setFinger(n.id, f) }
            if n.finger != nil, let s = n.sure, s < 0.6 { doubts.append(.init(kind: .finger, note: n.id)) }
        }
        for d in r.doubts {
            guard let kind = ScorePackage.Doubt.Kind(rawValue: d.kind) else { continue }
            let id = d.note.flatMap { r.notes.indices.contains($0) ? r.notes[$0].id : nil }
            let spot = d.x.flatMap { x in d.y.map { ScorePackage.Spot(page: page, point: quad.toPhoto(CGPoint(x: x, y: $0))) } }
            doubts.append(.init(kind: kind, note: id, spot: spot))
        }
        title = Self.place(texts, in: score, notes: flat, staffs: r.staffs)
    }

    /// 速度词 → 每分钟四分音符数，取常用范围的中间值。
    static let tempos: [(String, Int)] = [
        ("allegro moderato", 112), ("allegro vivace", 144), ("allegro assai", 140), ("allegro non troppo", 116), ("moderato", 100), ("allegretto", 108), ("allegro", 126), ("andantino", 84),
        ("andante", 76), ("adagio", 66), ("larghetto", 60), ("largo", 50), ("lento", 54), ("presto", 176), ("vivace", 152), ("vivo", 150), ("grave", 42),
        ("tempo di valse", 150), ("tempo di marcia", 116), ("tempo di minuetto", 112), ("快板", 126), ("小快板", 108), ("中板", 100), ("行板", 76), ("慢板", 60), ("急板", 176),
    ]
    static let words: Set<String> = [
        "dolce", "legato", "cantabile", "leggiero", "leggero", "staccato", "espressivo", "espress.", "cresc.", "crescendo", "dim.", "dimin.", "diminuendo", "decresc.", "rit.", "ritard.", "ritardando",
        "rall.", "rallentando", "a tempo", "sempre legato", "simile", "marcato", "sostenuto", "tranquillo", "grazioso", "con espressione", "scherzando", "semplice", "tenuto", "poco rit.", "sempre staccato", "fine", "d.c. al fine",
    ]

    private static func place(_ texts: [ReadText], in score: Score, notes: [String: CGPoint], staffs: [Recognition.StaffBox]) -> String? {
        guard let first = staffs.map(\.top).min() else { return nil }
        var title: (text: String, height: CGFloat)?
        for t in texts {
            var text = t.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = text.lowercased()
            if t.box.midY < first, let tempo = tempos.first(where: { lower.hasPrefix($0.0) || ($0.0.first!.isLetter && !$0.0.first!.isASCII && lower.contains($0.0)) }) {
                if score.tempo.bpm == nil { score.tempo = (text, tempo.1) }
                continue
            }
            // “p dolce”连读成一段时，力度记号另有识别，去掉
            for mark in ["pp ", "mp ", "mf ", "ff ", "p ", "f "] where lower.hasPrefix(mark) { text = String(text.dropFirst(mark.count)); break }
            if words.contains(text.lowercased()) {
                // 放到横向最近的音前面；上下取离得近的那行谱表
                let near = notes.min { a, b in cost(a.value, t.box) < cost(b.value, t.box) }
                if let id = near?.key, let at = near?.value { score.addWords(text, before: id, below: t.box.midY > at.y) }
            } else if t.box.maxY < first, text.count >= 2, text.rangeOfCharacter(from: .letters) != nil, t.box.height > (title?.height ?? 0) {
                title = (text, t.box.height)
            }
        }
        return title?.text
    }

    private static func cost(_ p: CGPoint, _ box: CGRect) -> CGFloat { abs(p.x - box.minX) + 1.5 * abs(p.y - box.midY) }
}
