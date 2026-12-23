import Foundation
import simd

// 对应安卓端 score/hand/HandShape.kt。

/// 一个要弹的音。时间单位是秒。
public struct HandNote: Equatable {
    public var pitch: Int, time: Double, release: Double, velocity: Double, right: Bool, finger: Int
    public init(pitch: Int, time: Double, release: Double, velocity: Double, right: Bool, finger: Int) { self.pitch = pitch; self.time = time; self.release = release; self.velocity = velocity; self.right = right; self.finger = finger }
}

/// 手和琴键的尺寸，来自 Resources/hand/shape.json，两端用同一份。
public final class HandShape {
    struct Key { let black: Bool, x: Double, limits: (Double, Double), stem: (Double, Double) }
    struct Digit { let joints: [V3], dirs: [V3], length: [Double], reach: Double, radius: Double }
    let keys: [Key], digits: [Digit], pads: [[V3]]

    private struct File: Decodable { let keys: [[Double]], rig: [[[Double]]], pads: [[Double]] }
    public init(_ json: Data) throws {
        let f = try JSONDecoder().decode(File.self, from: json)
        keys = f.keys.map { Key(black: $0[0] == 1, x: $0[1], limits: ($0[2], $0[3]), stem: ($0[4], $0[5])) }
        digits = f.rig.enumerated().map { i, points in
            let j = points.map { V3($0[0], $0[1], $0[2]) }, d = (0..<3).map { j[$0 + 1] - j[$0] }, l = d.map { simd_length($0) }
            return Digit(joints: j, dirs: zip(d, l).map { $0 / $1 }, length: l, reach: l[0] + l[1] + l[2], radius: [9.22, 7.28, 7.63, 7.42, 6.35][i])
        }
        pads = f.pads.map { p in stride(from: 0, to: p.count, by: 3).map { V3(p[$0], p[$0 + 1], p[$0 + 2]) } }
    }
    /// 键中心的横坐标。
    public func x(_ pitch: Int) -> Double { keys[min(max(pitch, 21), 108) - 21].x }

    /// 由时间轴和推荐指法得到要弹的音。没标手指的倚音略去，颤音、波音按实际弹的每一下来。
    public func notes(_ t: Timeline) -> [HandNote] {
        let f = Fingering.recommend(t)
        func finger(_ n: PerfNote) -> Int? { n.finger.flatMap { $0.first?.wholeNumberValue }.flatMap { (1...5).contains($0) ? $0 : nil } }
        return articulate(t.notes.filter { (!$0.grace || finger($0) != nil) && (21...108).contains($0.midi) }.flatMap { n -> [HandNote] in
            let main = finger(n) ?? f[n.index] ?? 3, right = n.hand == .right
            func note(_ p: PerfNote, _ finger: Int) -> HandNote { HandNote(pitch: p.midi, time: p.startMs / 1000, release: p.endMs / 1000, velocity: Double(p.velocity) / 127, right: right, finger: finger) }
            // 颤音、波音：没标手指时，邻音用旁边的手指；到了手的边上就一起往里挪一根
            let sides = n.strokes.filter { $0.midi != n.midi }.map { ($0.midi > n.midi) == right }
            let base = main.clamped(sides.contains(false) ? 2 : 1, sides.contains(true) ? 4 : 5)
            let all = n.strokes.filter { (21...108).contains($0.midi) }.map { s in note(s, finger(s) ?? (s.midi == n.midi ? base : (s.midi > n.midi) == right ? base + 1 : base - 1)) }
            return all.isEmpty ? [note(n, main)] : all
        })
    }

    /// 曲谱上的时值是连着的；手指要换键就得提前松开，离得越远松得越早。
    func articulate(_ notes: [HandNote]) -> [HandNote] {
        var out = notes.enumerated().sorted { ($0.element.time, $0.element.pitch, $0.offset) < ($1.element.time, $1.element.pitch, $1.offset) }.map(\.element)
        for i in out.indices {
            let n = out[i], long = n.release - n.time
            func cut(_ gap: Double, _ next: HandNote?) { if let next, next.time < out[i].release + gap { out[i].release = max(n.time + long * 0.55, next.time - min(gap, long * 0.42)) } }
            out[i].release = n.release - min(0.04, long * 0.12)
            // 只看之后几秒，长曲子也不慢
            let later = out[(i + 1)...].prefix { $0.time < n.release + 1 }.filter { $0.time > n.time + 0.01 }
            if let next = later.first(where: { $0.right == n.right && $0.finger == n.finger }), next.pitch != n.pitch { cut(0.13 + min(0.22, abs(x(next.pitch) - x(n.pitch)) * 0.0018), next) }
            cut(0.13, later.first { $0.pitch == n.pitch })
            // 换手位：后面的音用的手指要到另一边去（拇指可以从下面过，不算），先松开才过得去
            cut(0.2, later.first { m in m.right == n.right && m.finger != n.finger && m.finger > 1 && n.finger > 1 && (x(m.pitch) - x(n.pitch)) * Double(m.finger - n.finger) * (n.right ? 1 : -1) < 0 })
        }
        return out
    }
}
