import Foundation

// 对应安卓端 score/MidiFile.kt。改动时两边一起改。

/// 读取标准 MIDI 文件，量化后生成两行谱表的曲谱。
public enum MidiFile {
    private struct Raw { let midi: Int, track: Int, start: Double, end: Double }
    private typealias Piece = (len: Int, type: NoteType, dots: Int)

    public static func parse(_ data: Data, title: String) throws -> SheetMusic {
        let b = [UInt8](data)
        let broken = ScoreFormatError("MIDI 文件不完整")
        var p = 0
        func u8() throws -> Int {
            guard b.indices.contains(p) else { throw broken }
            defer { p += 1 }
            return Int(b[p])
        }
        func u16() throws -> Int { let a = try u8(); return try a << 8 | u8() }
        func u32() throws -> Int { let a = try u16(); return try a << 16 | u16() }
        func varLen() throws -> Int {
            var v = 0
            while true {
                let c = try u8()
                v = wrap32(v << 7 | (c & 0x7F))
                if c < 0x80 { break }
            }
            guard v >= 0 else { throw broken }
            return v
        }

        guard b.count >= 14, b.starts(with: Array("MThd".utf8)) else { throw ScoreFormatError("不是 MIDI 文件") }
        p = 4
        let header = try u32()
        _ = try u16()
        let tracks = try u16()
        let div = try u16()
        if div & 0x8000 != 0 { throw ScoreFormatError("暂不支持按时间码计时的 MIDI 文件") }
        guard div > 0 else { throw broken }
        p = 8 + header

        var raws: [Raw] = []
        var tempos: [(tick: Int, qpm: Double)] = []
        var times: [(tick: Int, beats: Int, beatType: Int)] = []
        var fifths = 0
        for t in 0..<tracks {
            if p + 8 > b.count { break }
            let id = Array(b[p..<(p + 4)]); p += 4
            let len = try u32()
            let end = min(p + len, b.count)
            if id != Array("MTrk".utf8) { p = end; continue }
            var tick = 0
            var status = 0
            var on: [Int: Int] = [:]
            while p < end {
                tick += try varLen()
                let c = try u8()
                if c >= 0x80 { status = c } else { p -= 1 }
                if status == 0xFF {
                    let type = try u8(), n = try varLen(), at = p
                    switch type {
                    case 0x51:
                        let us = try u8() << 16 | u8() << 8 | u8()
                        if us > 0 { tempos.append((ticksOf(tick, div), 60_000_000.0 / Double(us))) }
                    case 0x58:
                        let num = try u8(), den = wrap32(1 << (try u8() & 31))
                        if num > 0 { try checkTime(num, den); times.append((ticksOf(tick, div), num, den)) }
                    case 0x59: fifths = Int(Int8(truncatingIfNeeded: try u8())).clamped(-7, 7)
                    default: break
                    }
                    p = at + n
                } else if status == 0xF0 || status == 0xF7 {
                    let n = try varLen()
                    p += n
                } else if status & 0xF0 == 0xC0 || status & 0xF0 == 0xD0 {
                    _ = try u8()
                } else {
                    let d1 = try u8(), d2 = try u8()
                    let cmd = status & 0xF0
                    let drum = status & 0x0F == 9
                    if cmd == 0x90 && d2 > 0 && !drum { on[d1] = tick }
                    else if (cmd == 0x80 || cmd == 0x90) && !drum, let s = on.removeValue(forKey: d1) {
                        raws.append(Raw(midi: d1, track: t, start: Double(s) * Double(TPQ) / Double(div), end: Double(tick) * Double(TPQ) / Double(div)))
                    }
                }
            }
            p = end
        }
        if raws.isEmpty { throw ScoreFormatError("这个 MIDI 文件里没有音符") }
        return try build(raws, tempos, times, fifths, title)
    }

    private static func ticksOf(_ t: Int, _ div: Int) -> Int { wrap32(t * TPQ / div) }

    private static func build(_ raws: [Raw], _ tempos: [(tick: Int, qpm: Double)], _ times: [(tick: Int, beats: Int, beatType: Int)], _ fifths: Int, _ title: String) throws -> SheetMusic {
        let byTrack = raws.grouped { $0.track }
        let upper = byTrack.count == 2 ? byTrack.maxBy { Double($0.items.reduce(0) { $0 + $1.midi }) / Double($0.items.count) }!.key : -1
        func hand(_ r: Raw) -> Int { byTrack.count == 2 ? (r.track == upper ? 0 : 1) : (r.midi >= 60 ? 0 : 1) }

        // 逐拍判断用十六分还是三连音网格
        var triplet: [Int: Bool] = [:]
        func beatOf(_ x: Double) -> Int { truncated((x + Double(TPQ) / 16) / Double(TPQ)) }
        for (beat, group) in raws.grouped(by: { beatOf($0.start) }) {
            func error(_ grid: Int) -> Double { group.reduce(0) { s, r in let x = r.start / Double(grid); return s + abs(x - Double(roundHalfUp(x))) * Double(grid) } }
            triplet[beat] = error(TPQ / 3) < error(TPQ / 4) * 0.6
        }
        func quantize(_ x: Double) -> Int {
            let grid = triplet[beatOf(x)] == true ? TPQ / 3 : TPQ / 4
            return roundHalfUp(x / Double(grid)) * grid
        }

        let total = roundHalfUp(raws.map(\.end).max()!)
        var measures: [Measure] = []
        var start = 0
        while start < total {
            let (_, n, d) = times.last { $0.tick <= start } ?? (0, 4, 4)
            measures.append(Measure(index: measures.count, start: start, length: n * TPQ * 4 / d, beats: n, beatType: d, fifths: fifths))
            start = measures.last!.end
            if measures.count > 20_000 { throw ScoreFormatError("MIDI 文件太长") }
        }
        guard !measures.isEmpty else { throw ScoreFormatError("这个 MIDI 文件里没有音符") }
        numberMeasures(measures)
        for (t, q) in tempos { if let m = measures.last(where: { $0.start <= t }) { m.tempos.append(TempoMark(tick: (t - m.start).clamped(0, m.length), qpm: q)) } }

        var noteId = 0
        var eventId = 0
        var beatTuplets: [Int: Tuplet] = [:]
        for staff in 0...1 {
            let onsets = raws.filter { hand($0) == staff }.groupedSorted { quantize($0.start) }
            var cursor = 0
            func emit(_ from: Int, _ to: Int, _ chord: [Raw]?) {
                var pos = from
                while pos < to {
                    guard let m = measures.last(where: { $0.start <= pos }), pos < m.end else { return }
                    let beat = pos / TPQ
                    let tri = triplet[beat] == true
                    let limit = min(to, m.end)
                    let piece: Piece
                    var tup: Tuplet?
                    if tri && (pos % TPQ != 0 || limit < (beat + 1) * TPQ) {
                        let len = min(limit, (beat + 1) * TPQ) - pos
                        let key = beat * 2 + staff
                        tup = beatTuplets[key] ?? Tuplet(3, 2)
                        beatTuplets[key] = tup
                        piece = len >= TPQ * 2 / 3 ? (TPQ * 2 / 3, .quarter, 0) : (TPQ / 3, .eighth, 0)
                    } else {
                        // 不跨进下一个三连音拍的中间
                        let nextTri = stride(from: beat + 1, through: (limit - 1) / TPQ, by: 1).first { triplet[$0] == true && limit < ($0 + 1) * TPQ }
                        let cap = max(nextTri.map { $0 * TPQ } ?? limit, pos + 1)
                        piece = largestPiece(pos - m.start, cap - pos)
                    }
                    let end = pos + piece.len
                    var e = ScoreEvent(id: "e\(eventId)", staff: staff, voice: 0, measure: m.index, tick: pos - m.start, dur: piece.len, type: piece.type)
                    eventId += 1
                    e.dots = piece.dots
                    e.notes = (chord ?? []).distinct { $0.midi }.stableSorted { $0.midi < $1.midi }.map { r in
                        defer { noteId += 1 }
                        return ScoreNote(id: "n\(noteId)", midi: r.midi, tpc: guessTpc(r.midi, fifths), tieStart: end < to, tieStop: pos > from)
                    }
                    e.tuplets = tup.map { [$0] } ?? []
                    m.events.append(e)
                    pos = end
                }
            }
            for (i, onset) in onsets.enumerated() {
                let at = onset.key
                if at > cursor { emit(cursor, at, nil) }
                let next = onsets[safe: i + 1]?.key ?? Int(Int32.max)
                let grid = triplet[at / TPQ] == true ? TPQ / 3 : TPQ / 4
                let wanted = max(quantize(onset.items.map(\.end).max()!), at + grid)
                // 不足一拍的小空隙直接连上，避免满谱都是休止符
                let end = next != Int(Int32.max) && next - wanted < TPQ ? next : min(wanted, next, measures.last!.end)
                emit(at, end, onset.items)
                cursor = max(end, at)
            }
            if cursor < measures.last!.end { emit(cursor, measures.last!.end, nil) }
        }
        return SheetMusic(title: title, composer: "", staffCount: 2, initialClefs: [.g, .f], measures: measures, partNames: ["Piano"])
    }

    private static let PIECES: [Piece] = [
        (TPQ * 4, .whole, 0), (TPQ * 3, .half, 1), (TPQ * 2, .half, 0),
        (TPQ * 3 / 2, .quarter, 1), (TPQ, .quarter, 0),
        (TPQ * 3 / 4, .eighth, 1), (TPQ / 2, .eighth, 0), (TPQ / 4, .n16, 0),
    ]

    private static func largestPiece(_ pos: Int, _ room: Int) -> Piece {
        PIECES.first { $0.len <= room && pos % ($0.len >= TPQ ? TPQ : $0.type.ticks) == 0 } ?? (room, .n16, 0)
    }
}
