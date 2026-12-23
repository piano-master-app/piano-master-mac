import Compression
import Foundation

/// 只读的 zip 解压，只支持曲谱文件用得到的部分：不压缩和 deflate，不支持加密与 zip64。
struct Unzip {
    struct Entry { let name: String; fileprivate let method: Int, crc: UInt32, packed: Int, size: Int, local: Int }

    private let d: [UInt8]
    /// 按在文件里的先后排列。
    let entries: [Entry]
    private static let damaged = ScoreFormatError("曲谱文件已损坏")

    init(_ data: Data) throws {
        d = [UInt8](data)
        guard d.count >= 22 else { throw Self.damaged }
        // 目录的位置写在文件末尾，后面最多还有 64 KB 注释
        var end = d.count - 22
        let stop = max(0, end - 65_536)
        while end >= stop, Self.u32(d, end) != 0x0605_4b50 { end -= 1 }
        guard end >= stop else { throw Self.damaged }
        var at = Int(Self.u32(d, end + 16))
        var out: [Entry] = []
        for _ in 0..<Int(Self.u16(d, end + 10)) {
            guard at + 46 <= d.count, Self.u32(d, at) == 0x0201_4b50 else { throw Self.damaged }
            let nameLength = Int(Self.u16(d, at + 28)), skip = Int(Self.u16(d, at + 30)) + Int(Self.u16(d, at + 32))
            guard at + 46 + nameLength <= d.count else { throw Self.damaged }
            out.append(Entry(name: String(decoding: d[(at + 46)..<(at + 46 + nameLength)], as: UTF8.self), method: Int(Self.u16(d, at + 10)), crc: Self.u32(d, at + 16),
                             packed: Int(Self.u32(d, at + 20)), size: Int(Self.u32(d, at + 24)), local: Int(Self.u32(d, at + 42))))
            at += 46 + nameLength + skip
        }
        entries = out.stableSorted { $0.local < $1.local }
    }

    /// 解开几个文件，总大小不许超过 limit，防止恶意压缩包占满内存。
    func read(_ wanted: [Entry], limit: Int) throws -> [(name: String, data: Data)] {
        guard wanted.reduce(0, { $0 + $1.size }) <= limit else { throw ScoreFormatError("压缩包解压后过大") }
        return try wanted.map { ($0.name, try content($0)) }
    }

    private func content(_ e: Entry) throws -> Data {
        guard e.local + 30 <= d.count else { throw Self.damaged }
        let start = e.local + 30 + Int(Self.u16(d, e.local + 26)) + Int(Self.u16(d, e.local + 28))
        guard start + e.packed <= d.count else { throw Self.damaged }
        let out: Data
        switch e.method {
        case 0: out = Data(d[start..<(start + e.packed)])
        case 8:
            if e.size == 0 { out = Data(); break }
            var buffer = Data(count: e.size)
            let n = buffer.withUnsafeMutableBytes { o in
                d[start..<(start + e.packed)].withUnsafeBufferPointer { i in
                    compression_decode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, e.size, i.baseAddress!, i.count, nil, COMPRESSION_ZLIB)
                }
            }
            guard n == e.size else { throw Self.damaged }
            out = buffer
        default: throw Self.damaged
        }
        guard out.count == e.size, Self.crc32(out) == e.crc else { throw Self.damaged }
        return out
    }

    private static func u16(_ d: [UInt8], _ i: Int) -> UInt16 { UInt16(d[i]) | UInt16(d[i + 1]) << 8 }
    private static func u32(_ d: [UInt8], _ i: Int) -> UInt32 { UInt32(u16(d, i)) | UInt32(u16(d, i + 2)) << 16 }

    private static let table: [UInt32] = (0..<256).map { n in
        (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    }

    private static func crc32(_ data: Data) -> UInt32 {
        table.withUnsafeBufferPointer { t in data.reduce(0xFFFF_FFFF) { t[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) } } ^ 0xFFFF_FFFF
    }
}
