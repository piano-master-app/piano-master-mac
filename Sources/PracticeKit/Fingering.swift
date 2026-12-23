import Foundation

// 对应安卓端 score/Fingering.kt。改动时两边一起改。

/// 指法推荐。
///
/// 每个时刻把一只手正按着的全部琴键（新按下的和还没松开的）看作一个手型，用动态规划求全曲总代价最小的
/// 手型序列。代价规则取自 Parncutt 等人 1997 年的钢琴指法模型（跨度表与第 1–12 条规则），并扩展到和弦、
/// 保持音和有停顿的换把。左手通过镜像复用右手规则。曲谱已标的指法作为固定条件。
public enum Fingering {
    /// 各条规则的权重。默认值由标准音阶指法和人工标注的曲谱调出，见安卓端的 FingeringTest。
    public struct Weights {
        public let stretch: Double, smallThumb: Double, smallOther: Double
        public let largeThumb: Double, largeOther: Double, beyond: Double
        public let weak: Double, same: Double, sameSize: Double, repeatChange: Double
        public let threeFour: Double, fourBlack: Double, thumbBlack: Double, fiveBlack: Double
        public let passLevel: Double, passUp: Double, moveFull: Double, moveHalf: Double
        public let moveSize: Double, weakRun: Double, chord: Double, outer: Double, ease: Double
        public let scale: Double
        /// 长音按住多久以后，开始算作准备时间；以及折算比例。
        public let prepareAfter: Double, prepareRate: Double
        /// 慢速重复音换指。
        public let repeatSlow: Double, repeatFast: Double
        /// 五度、六度双音不用 1-5 指。
        public let dyad: Double

        public init(_ v: [Double]) {
            precondition(v.count == 29)
            stretch = v[0]; smallThumb = v[1]; smallOther = v[2]; largeThumb = v[3]; largeOther = v[4]; beyond = v[5]
            weak = v[6]; same = v[7]; sameSize = v[8]; repeatChange = v[9]; threeFour = v[10]; fourBlack = v[11]; thumbBlack = v[12]; fiveBlack = v[13]
            passLevel = v[14]; passUp = v[15]; moveFull = v[16]; moveHalf = v[17]; moveSize = v[18]; weakRun = v[19]; chord = v[20]; outer = v[21]; ease = v[22]
            scale = v[23]; prepareAfter = v[24]; prepareRate = v[25]; repeatSlow = v[26]; repeatFast = v[27]; dyad = v[28]
        }
    }

    public static let DEFAULT = Weights([
        0.52, 1.39, 4.33, 0.22, 4.30, 1.23, 1.06, 26.06, 1.28, 1.16, 0.14, 2.93, 13.15, 1.03, 13.41, 35.60, 1.57, 0.84, 0.93, 0.10, 0.57, 0.44, 1.34, 4.10, 1597.52, 0.06, 4.0, 500.0, 6.0,
    ])

    /// 每对手指的跨度（半音）：极限最小、舒适最小、放松最小、放松最大、舒适最大、极限最大。下标为 小号手指 × 6 + 大号手指。
    private static let SPAN: [[Int]] = {
        var t = [[Int]](repeating: [], count: 36)
        func set(_ a: Int, _ b: Int, _ v: Int...) { t[a * 6 + b] = v }
        set(1, 2, -5, -3, 1, 5, 8, 10); set(1, 3, -4, -2, 3, 7, 10, 12); set(1, 4, -3, -1, 5, 9, 12, 14); set(1, 5, -1, 1, 7, 11, 13, 15)
        set(2, 3, 1, 1, 1, 2, 3, 5); set(2, 4, 1, 1, 3, 4, 5, 7); set(2, 5, 2, 2, 5, 6, 8, 10)
        set(3, 4, 1, 1, 1, 2, 2, 4); set(3, 5, 1, 1, 3, 4, 5, 7); set(4, 5, 1, 1, 1, 2, 3, 5)
        return t
    }()

    private static func black(_ midi: Int) -> Bool { [1, 3, 6, 8, 10].contains(floorMod(midi, 12)) }

    /// 某时刻的手型。keys 为镜像后的音高，升序；isNew 标记哪些是新按下的。
    private struct Shape {
        let notes: [PerfNote], keys: [Int], dark: [Bool], isNew: [Bool]
        /// 从上一个手型移过来的余地：前面的空隙，长音按住期间也算一部分。
        let gapMs: Double
        let states: [[Int]]
        /// 处在音阶跑动里时，教材惯用的手指；否则为 0。
        let scaleFinger: Int
    }

    /// 返回 Timeline.notes 下标 → 手指（1–5）。放不下的音（如六个音的和弦）没有推荐。
    public static func recommend(_ timeline: Timeline, useMarked: Bool = true, weights: Weights = DEFAULT) -> [Int: Int] {
        var out: [Int: Int] = [:]
        for hand in Hand.allCases {
            let notes = timeline.notes.filter { $0.hand == hand }
            if notes.isEmpty { continue }
            let scale = scaleFingers(notes, hand) { timeline.measures[$0.measure].written.fifths }
            Solver(w: weights).solve(notes, mirror: hand == .left, useMarked: useMarked, scale: scale, &out)
        }
        return out
    }

    private static let COMBOS: [[[Int]]] = (0...5).map { k in
        (0..<32).filter { $0.nonzeroBitCount == k }.map { m in (1...5).filter { m >> ($0 - 1) & 1 == 1 } }
    }

    /// 值得标出来的音：每段开头、换把位和拇指穿越处。其余的顺着手型弹即可。
    public static func keyPoints(_ timeline: Timeline, _ fingers: [Int: Int]) -> Set<Int> {
        var out = Set<Int>()
        for hand in Hand.allCases {
            var anchor: Int?
            var lastEnd = 0.0
            for (_, step) in timeline.notes.filter({ $0.hand == hand }).groupedSorted(by: { $0.tick }) {
                let known = step.filter { fingers[$0.index] != nil }
                if known.isEmpty { continue }
                // 手的位置：由音高和手指反推拇指下面是哪个白键
                let now = roundHalfUp(average(known.map { n in
                    let f = fingers[n.index]! - 1
                    return whiteIndex(n.midi) + (hand == .right ? -f : f)
                }))
                let moved = anchor == nil || abs(now - anchor!) >= 2 || step[0].startMs - lastEnd > 1000
                if moved { out.formUnion(known.map(\.index)); anchor = now }
                lastEnd = step.map(\.endMs).max()!
            }
        }
        return out
    }

    private static func whiteIndex(_ midi: Int) -> Int { midi / 12 * 7 + [0, 0, 1, 1, 2, 3, 3, 4, 4, 5, 5, 6][midi % 12] }

    /// 十二个大调的惯用指法，从 C 起按半音排列，0 表示不在该调内。同一个音在音阶中途总用同一个手指。
    private static let SCALE_RIGHT = scaleTable([
        (0, "1231234"), (7, "1231234"), (2, "1231234"), (9, "1231234"), (4, "1231234"), (11, "1231234"),
        (6, "2341231"), (1, "2312341"), (8, "3412312"), (3, "3123412"), (10, "4123123"), (5, "1234123"),
    ])
    private static let SCALE_LEFT = scaleTable([
        (0, "1432132"), (7, "1432132"), (2, "1432132"), (9, "1432132"), (4, "1432132"), (11, "1321432"),
        (6, "4321321"), (1, "3214321"), (8, "3214321"), (3, "3214321"), (10, "3214321"), (5, "1432132"),
    ])

    /// 保留书写次序：两个调一样近时取写在前面的。
    private static func scaleTable(_ rows: [(Int, String)]) -> [(key: Int, fingers: [Int])] {
        rows.map { tonic, fingers in
            var t = [Int](repeating: 0, count: 12)
            for (st, f) in zip([0, 2, 4, 5, 7, 9, 11], fingers) { t[(tonic + st) % 12] = f.wholeNumberValue! }
            return (tonic, t)
        }
    }

    /// 找出六个音以上、方向不变的级进跑动，给出惯用手指。首尾两个音常要换指，不作要求。
    private static func scaleFingers(_ notes: [PerfNote], _ hand: Hand, _ fifths: (PerfNote) -> Int) -> [Int: Int] {
        let table = hand == .right ? SCALE_RIGHT : SCALE_LEFT
        let line = notes.filter { !$0.grace }.groupedSorted(by: { $0.tick }).map { $0.items.count == 1 ? $0.items[0] : nil }
        var out: [Int: Int] = [:]
        var from = 0
        while from < line.count - 1 {
            var dir = 0
            if let a = line[from], let b = line[from + 1] { dir = (b.midi - a.midi).signum() }
            var to = from
            while dir != 0 && to + 1 < line.count {
                guard let x = line[to], let y = line[to + 1], (1...2).contains((y.midi - x.midi) * dir), y.startMs - x.startMs <= 700 else { break }
                to += 1
            }
            if to - from >= 5 {
                let run = line[from...to].compactMap { $0 }
                let home = floorMod(fifths(run[0]) * 7, 12)
                let key = table.filter { row in run.allSatisfy { row.fingers[$0.midi % 12] != 0 } }
                    .minBy { row -> Int in let d = floorMod((row.key - home) * 7, 12); return min(d, 12 - d) }
                if let key { for n in run[1..<(run.count - 1)] { out[n.index] = key.fingers[n.midi % 12] } }
            }
            from = max(to, from + 1)
        }
        return out
    }

    private static let CROSSING = 30.0

    private struct Solver {
        let w: Weights

        func solve(_ notes: [PerfNote], mirror: Bool, useMarked: Bool, scale: [Int: Int], _ out: inout [Int: Int]) {
            let shapes = shapes(notes, mirror, useMarked, scale)
            // 隔了一秒以上的停顿，手可以从容放到任何位置，前后分开求解
            var from = 0
            for i in stride(from: 1, through: shapes.count, by: 1) where i == shapes.count || shapes[i].gapMs > 1000 {
                viterbi(Array(shapes[from..<i]), &out)
                from = i
            }
        }

        private func shapes(_ notes: [PerfNote], _ mirror: Bool, _ useMarked: Bool, _ scale: [Int: Int]) -> [Shape] {
            var out: [Shape] = []
            var held: [PerfNote] = []
            var lastEnd = 0.0
            var lastStart = 0.0
            for (_, g) in notes.groupedSorted(by: { roundHalfUp($0.startMs * 4) }) {
                let now = g[0].startMs
                let fresh = g.distinct { $0.midi }.stableSorted(on: { mirror ? -$0.midi : $0.midi })
                let still = held.filter { h in h.endMs > now + 30 && fresh.allSatisfy { $0.midi != h.midi } }
                var all = (fresh + still).stableSorted(on: { mirror ? -$0.midi : $0.midi })
                // 按不住的长音由踏板保持，不占手指
                if all.count > 5 || all.map(\.midi).max()! - all.map(\.midi).min()! > 15 { all = fresh }
                let usable = all.count > 5 ? Array(all.suffix(5)) : all
                let marks = usable.map { useMarked ? $0.finger?.int32 : nil }
                let combos = COMBOS[usable.count]
                let fits = combos.filter { c in marks.indices.allSatisfy { marks[$0] == nil || marks[$0] == c[$0] } }
                out.append(Shape(
                    notes: usable, keys: usable.map { mirror ? -$0.midi : $0.midi }, dark: usable.map { black($0.midi) },
                    isNew: usable.map { n in fresh.contains { $0 === n } },
                    gapMs: out.isEmpty ? 0 : max(now - lastEnd, (now - lastStart - w.prepareAfter) * w.prepareRate),
                    states: fits.isEmpty ? combos : fits,
                    scaleFinger: usable.count == 1 ? scale[usable[0].index] ?? 0 : 0))
                held = all
                lastStart = now
                lastEnd = all.map(\.endMs).max()!
            }
            return out
        }

        // ---- 动态规划：状态是相邻两个手型，便于使用涉及三个音的规则 ----

        private func viterbi(_ s: [Shape], _ out: inout [Int: Int]) {
            let n = s.count
            let own = s.map { sh in sh.states.map { vertical(sh, $0) } }
            if n == 1 { assign(s[0], s[0].states[own[0].indices.minBy { own[0][$0] }!], &out); return }
            let move = (1..<n).map { i in
                s[i - 1].states.map { a in s[i].states.map { b in horizontal(s[i - 1], a, s[i], b) } }
            }
            var cost = s[0].states.indices.map { a in s[1].states.indices.map { b in own[0][a] + own[1][b] + move[0][a][b] } }
            var back: [[[Int]]] = []
            for i in stride(from: 2, to: n, by: 1) {
                let prev = s[i - 2], mid = s[i - 1], cur = s[i]
                // 涉及三个音的规则只管单音，有和弦时不必逐个去算
                let single = prev.keys.count == 1 && mid.keys.count == 1 && cur.keys.count == 1
                var next = [[Double]](repeating: [Double](repeating: .greatestFiniteMagnitude, count: cur.states.count), count: mid.states.count)
                var from = [[Int]](repeating: [Int](repeating: 0, count: cur.states.count), count: mid.states.count)
                for b in mid.states.indices {
                    let column = prev.states.indices.map { cost[$0][b] }
                    for c in cur.states.indices {
                        let step = own[i][c] + move[i - 1][b][c]
                        var best = Double.greatestFiniteMagnitude, bestA = 0
                        for a in column.indices {
                            var v = column[a] + step
                            if single { v += triple(prev, prev.states[a][0], mid, mid.states[b][0], cur, cur.states[c][0]) }
                            if v < best { best = v; bestA = a }
                        }
                        next[b][c] = best; from[b][c] = bestA
                    }
                }
                back.append(from)
                cost = next
            }
            var bestA = 0, bestB = 0
            for a in cost.indices { for b in cost[a].indices where cost[a][b] < cost[bestA][bestB] { bestA = a; bestB = b } }
            var path = [Int](repeating: 0, count: n)
            path[n - 1] = bestB; path[n - 2] = bestA
            for i in stride(from: n - 1, through: 2, by: -1) { path[i - 2] = back[i - 2][path[i - 1]][path[i]] }
            for i in 0..<n { assign(s[i], s[i].states[path[i]], &out) }
        }

        private func assign(_ s: Shape, _ fingers: [Int], _ out: inout [Int: Int]) {
            for i in s.notes.indices where s.isNew[i] { out[s.notes[i].index] = fingers[i] }
        }

        // ---- 代价 ----

        /// 从手指 f 到 g、音程 d 的跨度代价（规则 1–3）。同指换键单独处理。
        private func span(_ f: Int, _ g: Int, _ d: Int) -> Double {
            let up = f < g
            let t = up ? SPAN[f * 6 + g] : SPAN[g * 6 + f]
            let x = up ? d : -d
            let thumb = f == 1 || g == 1
            // 不经过拇指的手指交叉（如上行时 4 指后接 3 指）基本弹不了，不交给权重去权衡
            var c = !thumb && x <= 0 ? CROSSING : 0
            if x > t[4] { c += w.stretch * Double(x - t[4]) }
            if x < t[1] { c += w.stretch * Double(t[1] - x) }
            if x < t[2] { c += (thumb ? w.smallThumb : w.smallOther) * Double(t[2] - x) }
            if x > t[3] { c += (thumb ? w.largeThumb : w.largeOther) * Double(x - t[3]) }
            if x > t[5] { c += w.beyond * Double(x - t[5]) }
            if x < t[0] { c += w.beyond * Double(t[0] - x) }
            return c
        }

        private func vertical(_ s: Shape, _ f: [Int]) -> Double {
            var c = 0.0
            if s.scaleFinger != 0 && f[0] != s.scaleFinger { c += w.scale }
            for i in f.indices {
                if s.isNew[i] && f.count == 1 && f[i] >= 4 { c += w.weak }
                if f.count > 1 && f[i] == 1 && s.dark[i] { c += 1 }
            }
            for i in 0..<(f.count - 1) { c += span(f[i], f[i + 1], s.keys[i + 1] - s.keys[i]) }
            // 双音达到五度，惯用拇指和小指，手保持自然张开
            if f.count == 2 && s.isNew[0] && s.isNew[1] && (7...9).contains(s.keys[1] - s.keys[0]) && !(f[0] == 1 && f[1] == 5) { c += w.dyad }
            // 原位和第二转位三和弦惯用 1-3-5，外侧是四度的转位用 1-2-5
            if f.count == 3 && (6...9).contains(s.keys[2] - s.keys[0]) {
                if f[0] != 1 || f[2] != 5 || f[1] != (s.keys[2] - s.keys[1] == 5 ? 2 : 3) { c += 4 }
            }
            if f.count > 2 { c += w.outer * span(f[0], f[f.count - 1], s.keys[f.count - 1] - s.keys[0]) }
            return c
        }

        private func horizontal(_ p: Shape, _ pf: [Int], _ q: Shape, _ qf: [Int]) -> Double {
            // 前后有空隙时手能抬起来移动，跨度就不那么要紧
            let ease = 1.0 / (1.0 + max(q.gapMs - 60, 0) / w.ease)
            var c = 0.0
            var pairs = 0
            for j in qf.indices { for i in pf.indices {
                let d = q.keys[j] - p.keys[i]
                if !q.isNew[j] {
                    // 保持音不能换指
                    if d == 0 && qf[j] != pf[i] { c += 40 }
                    continue
                }
                pairs += 1
                if pf[i] == qf[j] {
                    if d != 0 { c += (w.same + Double(abs(d)) * w.sameSize) * ease }
                } else if d == 0 {
                    // 快速重复音换指更轻松；慢的时候换指只会添乱
                    c += q.notes[j].startMs - p.notes[i].startMs < w.repeatFast ? w.repeatChange : w.repeatSlow
                } else {
                    c += span(pf[i], qf[j], d) * ease
                }
            } }
            if pairs > 1 { c = p.keys.count > 1 && q.keys.count > 1 ? c / Double(pairs) * w.chord : c / Double(pairs) }
            if pf.count == 1 && qf.count == 1 { c += single(pf[0], p.dark[0], qf[0], q.dark[0], q.keys[0] - p.keys[0]) }
            return c
        }

        /// 规则 8–12：两个单音之间与黑白键、拇指穿越有关的部分。
        private func single(_ f: Int, _ fDark: Bool, _ g: Int, _ gDark: Bool, _ d: Int) -> Double {
            var c = 0.0
            if f == 3 && g == 4 { c += w.threeFour }
            if (f == 3 && !fDark && g == 4 && gDark) || (f == 4 && fDark && g == 3 && !gDark) { c += w.fourBlack }
            if f == 1 && fDark { c += w.thumbBlack * (gDark ? 0.2 : 1) }
            if g == 1 && gDark { c += w.thumbBlack * (fDark ? 0.2 : 1) }
            if f == 5 && fDark && !gDark { c += w.fiveBlack }
            if g == 5 && gDark && !fDark { c += w.fiveBlack }
            let pass = (g == 1 && f != 1 && d > 0) || (f == 1 && g != 1 && d < 0)
            if pass {
                let thumbDark = g == 1 ? gDark : fDark
                let otherDark = g == 1 ? fDark : gDark
                c += thumbDark && !otherDark ? w.passUp : thumbDark == otherDark ? w.passLevel : 0
            }
            return c
        }

        /// 规则 4、5、7：三个连续单音的换把与弱指连用。三个手型都是单音时才调用。
        private func triple(_ p: Shape, _ f: Int, _ q: Shape, _ g: Int, _ r: Shape, _ h: Int) -> Double {
            var v = 0.0
            if f >= 3 && g >= 3 && h >= 3 && f != g && g != h && f != h { v += w.weakRun }
            if r.gapMs > 200 || q.gapMs > 200 { return v }
            let d = r.keys[0] - p.keys[0]
            if f == h {
                let through = g == 1 && (q.keys[0] - p.keys[0]) * (r.keys[0] - q.keys[0]) > 0
                // 拇指穿过去之后又用回原来的手指，整只手已经挪了位置
                if d != 0 { v += through ? w.moveFull + Double(abs(d)) * w.moveSize : w.moveHalf + Double(abs(d)) * w.moveSize * 0.5 }
            } else {
                let t = f < h ? SPAN[f * 6 + h] : SPAN[h * 6 + f]
                let x = f < h ? d : -d
                let over = max(x - t[4], t[1] - x)
                if over > 0 {
                    let middle = (q.keys[0] - p.keys[0]) * (r.keys[0] - q.keys[0]) > 0
                    let full = g == 1 && middle && (x > t[5] || x < t[0])
                    v += (full ? w.moveFull : w.moveHalf) + Double(over) * w.moveSize
                }
            }
            return v
        }
    }
}
