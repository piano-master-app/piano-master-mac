import Foundation

// 对应安卓端 score/ScoreImporter.kt。改动时两边一起改。

/// 按内容（而不是扩展名）识别格式并导入。
public enum ScoreImporter {
    public static let MAX_BYTES = 40 * 1024 * 1024

    public static func load(_ data: Data, fileName: String, partIndex: Int? = nil) throws -> SheetMusic {
        let title = titleOf(fileName)
        if data.count > MAX_BYTES { throw ScoreFormatError("文件太大") }
        if data.starts(with: Data("MThd".utf8)) { return try MidiFile.parse(data, title: title) }
        guard data.starts(with: Data("PK".utf8)) else { return try parseXml(data, title, partIndex) }
        let (xml, manifest) = try unzip(data)
        let score = try parseXml(xml, title, partIndex)
        // 本应用的交换文件另有曲名和作者
        guard let info = manifest.flatMap({ try? JSONDecoder().decode(Info.self, from: $0) }), let own = info.title, !own.isBlank else { return score }
        return score.withInfo(title: own, composer: info.composer ?? "")
    }

    private struct Info: Decodable { let title: String?, composer: String? }

    /// 取文件名最后一段，去掉扩展名，下划线换成空格。
    private static func titleOf(_ fileName: String) -> String {
        var u = Array(fileName.precomposedStringWithCanonicalMapping.unicodeScalars)
        if let i = u.lastIndex(of: "/") { u.removeSubrange(...i) }
        if let i = u.lastIndex(of: ".") { u.removeSubrange(i...) }
        var s = String.UnicodeScalarView()
        for c in u { s.append(c == "_" ? " " : c) }
        let t = String(s).trimmed
        return t.isEmpty ? "未命名曲谱" : t
    }

    private static func parseXml(_ data: Data, _ title: String, _ partIndex: Int?) throws -> SheetMusic {
        let head = decodeHead(data)
        if head.contains("<museScore") { return try MuseScoreParser(title).parse(data, partIndex: partIndex) }
        if head.contains("<score-partwise") || head.contains("<score-timewise") { return try MusicXMLParser(title).parse(data, partIndex: partIndex) }
        throw ScoreFormatError("无法识别的文件。支持 MuseScore（mscz、mscx）、MusicXML（mxl、musicxml）和 MIDI（mid）")
    }

    private static func decodeHead(_ data: Data) -> String {
        let b = [UInt8](data.prefix(8192))
        if b.starts(with: [0xFE, 0xFF]) || b.starts(with: [0xFF, 0xFE]) {
            let big = b[0] == 0xFE
            let units = stride(from: 2, to: b.count - 1, by: 2).map { i in big ? UInt16(b[i]) << 8 | UInt16(b[i + 1]) : UInt16(b[i + 1]) << 8 | UInt16(b[i]) }
            return String(decoding: units, as: UTF16.self)
        }
        return String(decoding: b, as: UTF8.self)
    }

    /// 返回主曲谱和附加信息（没有则为空）。
    private static func unzip(_ data: Data) throws -> (Data, Data?) {
        let zip = try Unzip(data)
        let manifest = "pianomaster/manifest.json"
        let wanted = zip.entries.filter { e in [".mscx", ".xml", ".musicxml"].contains { e.name.hasSuffix($0) } || e.name == manifest }
        let entries = try zip.read(wanted, limit: MAX_BYTES * 2)
        let info = entries.first { $0.name == manifest }?.data
        let scores = entries.filter { $0.name != manifest }
        // mscz：主曲谱在根目录，Excerpts/ 下的是分谱
        if let e = scores.first(where: { $0.name.hasSuffix(".mscx") && !$0.name.contains("/") }) ?? scores.first(where: { $0.name.hasSuffix(".mscx") }) { return (e.data, info) }
        // mxl：container.xml 指明主文件
        let root = scores.first { $0.name == "META-INF/container.xml" }.flatMap { c -> String? in
            let s = String(decoding: c.data, as: UTF8.self)
            guard let a = s.range(of: "full-path=\""), let b = s[a.upperBound...].firstIndex(of: "\""), b > a.upperBound else { return nil }
            return String(s[a.upperBound..<b])
        }
        if let root, let e = scores.first(where: { $0.name == root }) { return (e.data, info) }
        guard let e = scores.first(where: { !$0.name.hasPrefix("META-INF") }) else { throw ScoreFormatError("压缩包里没有找到曲谱") }
        return (e.data, info)
    }
}
