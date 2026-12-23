import Compression
import Foundation

/// 读写 zip。只支持 .mxl 用得到的部分：不压缩和 deflate，不支持加密与 zip64。
public enum Zip {
    public struct Entry: Equatable {
        public var name: String
        public var data: Data
        public init(name: String, data: Data) { self.name = name; self.data = data }
    }

    public enum Failure: LocalizedError {
        case notZip, damaged, tooLarge
        public var errorDescription: String? {
            switch self {
            case .notZip: "这不是压缩的曲谱文件"
            case .damaged: "曲谱文件已损坏"
            case .tooLarge: "曲谱文件解开后太大"
            }
        }
    }

    /// 解开后的总大小上限，防止恶意文件占满内存。
    static let limit = 400 << 20

    public static func read(_ data: Data) throws -> [Entry] {
        let d = [UInt8](data)
        guard d.count >= 22 else { throw Failure.notZip }
        // 中央目录的位置写在文件末尾，后面最多还有 64 KB 注释
        var end = d.count - 22
        let stop = max(0, end - 65_536)
        while end >= stop, u32(d, end) != 0x0605_4b50 { end -= 1 }
        guard end >= stop else { throw Failure.notZip }
        let count = Int(u16(d, end + 10))
        var at = Int(u32(d, end + 16)), total = 0
        var out: [Entry] = []
        for _ in 0..<count {
            guard at + 46 <= d.count, u32(d, at) == 0x0201_4b50 else { throw Failure.damaged }
            let method = u16(d, at + 10), crc = u32(d, at + 16)
            let packed = Int(u32(d, at + 20)), size = Int(u32(d, at + 24))
            let nameLength = Int(u16(d, at + 28)), skip = Int(u16(d, at + 30)) + Int(u16(d, at + 32))
            let local = Int(u32(d, at + 42))
            guard at + 46 + nameLength <= d.count, local + 30 <= d.count else { throw Failure.damaged }
            let name = String(decoding: d[(at + 46)..<(at + 46 + nameLength)], as: UTF8.self)
            let start = local + 30 + Int(u16(d, local + 26)) + Int(u16(d, local + 28))
            guard start + packed <= d.count else { throw Failure.damaged }
            total += size
            guard total <= limit else { throw Failure.tooLarge }
            at += 46 + nameLength + skip
            if name.hasSuffix("/") { continue }
            let raw = Data(d[start..<(start + packed)])
            let content: Data
            switch method {
            case 0: content = raw
            case 8: content = try inflate(raw, size: size)
            default: throw Failure.damaged
            }
            guard content.count == size, crc32(content) == crc else { throw Failure.damaged }
            out.append(Entry(name: name, data: content))
        }
        return out
    }

    /// 第一项不压缩（.mxl 要求 mimetype 这样放），已经压缩过的图片也不再压缩。
    public static func write(_ entries: [Entry]) -> Data {
        var body = Data(), directory = Data()
        for (index, e) in entries.enumerated() {
            let picture = ["jpg", "jpeg", "png", "heic"].contains((e.name as NSString).pathExtension.lowercased())
            let packed = index == 0 || picture ? nil : deflate(e.data)
            let useful = packed.map { $0.count < e.data.count } ?? false
            let content = useful ? packed! : e.data
            let name = Data(e.name.utf8), offset = UInt32(body.count)
            var common = Data()
            common.add16(20); common.add16(0x0800); common.add16(useful ? 8 : 0)
            common.add16(0); common.add16(0x21) // 固定时间，内容相同时文件也相同
            common.add32(crc32(e.data)); common.add32(UInt32(content.count)); common.add32(UInt32(e.data.count))
            common.add16(UInt16(name.count)); common.add16(0)
            body.add32(0x0403_4b50); body.append(common); body.append(name); body.append(content)
            directory.add32(0x0201_4b50); directory.add16(20); directory.append(common)
            directory.add16(0); directory.add16(0); directory.add16(0); directory.add32(0); directory.add32(offset)
            directory.append(name)
        }
        let start = UInt32(body.count)
        body.append(directory)
        body.add32(0x0605_4b50); body.add16(0); body.add16(0)
        body.add16(UInt16(entries.count)); body.add16(UInt16(entries.count))
        body.add32(UInt32(directory.count)); body.add32(start); body.add16(0)
        return body
    }

    private static func u16(_ d: [UInt8], _ i: Int) -> UInt16 { UInt16(d[i]) | UInt16(d[i + 1]) << 8 }
    private static func u32(_ d: [UInt8], _ i: Int) -> UInt32 { UInt32(u16(d, i)) | UInt32(u16(d, i + 2)) << 16 }

    private static func inflate(_ data: Data, size: Int) throws -> Data {
        guard size > 0 else { return Data() }
        guard size <= limit else { throw Failure.tooLarge }
        var out = Data(count: size)
        let n = out.withUnsafeMutableBytes { o in
            data.withUnsafeBytes { i in
                compression_decode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, size,
                                          i.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard n == size else { throw Failure.damaged }
        return out
    }

    private static func deflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let room = data.count + 1024
        var out = Data(count: room)
        let n = out.withUnsafeMutableBytes { o in
            data.withUnsafeBytes { i in
                compression_encode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, room,
                                          i.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        return n > 0 ? out.prefix(n) : nil
    }

    private static let table: [UInt32] = (0..<256).map { n in
        (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    }

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in data { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}

private extension Data {
    mutating func add16(_ v: UInt16) { append(UInt8(v & 0xFF)); append(UInt8(v >> 8)) }
    mutating func add32(_ v: UInt32) { add16(UInt16(v & 0xFFFF)); add16(UInt16(v >> 16)) }
}
