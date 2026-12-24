import Foundation

/// 核对清单里的一条。
public struct Issue: Equatable, Identifiable {
    public enum Kind: Equatable { case length, noHead, pitch, missed, finger, rhythm, sameFinger, stretch }
    public var kind: Kind
    public var measure: Int?
    public var note: String?
    public var spot: ScorePackage.Spot?
    public var text: String
    public var id: String { "\(kind)-\(measure ?? -1)-\(note ?? "")-\(spot?.point.x ?? 0)-\(spot?.point.y ?? 0)" }
}

extension Score {
    /// 找出需要人看一眼的地方。小节长度不对几乎一定是认错了，排在最前。
    public func issues(doubts: [ScorePackage.Doubt]) -> [Issue] {
        var out: [Issue] = []
        for (i, m) in measures.enumerated() {
            for (staff, actual) in m.actual.sorted(by: { $0.key < $1.key }) where abs(actual - m.expected) > 0.01 {
                // 弱起小节短一些是正常的；和它配对的末小节也一样
                let first = measures.first.map { ($0.actual.values.max() ?? 0) < $0.expected - 0.01 } ?? false
                if i == 0, actual < m.expected, Set(m.actual.values.map { ($0 * 96).rounded() }).count == 1, measures.count > 1 { continue }
                if i == measures.count - 1, first, abs(actual + (measures[0].actual[staff] ?? 0) - m.expected) < 0.01 { continue }
                let hand = staff == 1 ? "右手" : "左手", diff = actual - m.expected, beats = Self.beatsText(abs(diff) * Double(m.beatType) / 4)
                out.append(Issue(kind: .length, measure: i, note: notes.first { $0.measure == i && $0.staff == staff }?.id,
                                 text: diff > 0 ? "第 \(m.number) 小节\(hand)多了 \(beats) 拍" : "第 \(m.number) 小节\(hand)少了 \(beats) 拍"))
            }
        }
        for d in doubts {
            if let id = d.note {
                guard let n = note(id), n.pitch != nil || d.kind == .missed || d.kind == .rhythm else { continue }
                let place = "第 \(measures[n.measure].number) 小节\(n.staff == 1 ? "右手" : "左手") \(n.pitch?.name ?? "")"
                switch d.kind {
                case .noHead: out.append(Issue(kind: .noHead, measure: n.measure, note: id, spot: d.spot, text: "\(place)：照片上没找到对应的符头"))
                case .pitch: out.append(Issue(kind: .pitch, measure: n.measure, note: id, spot: d.spot, text: "\(place)：音高和照片上的位置不一致"))
                case .finger: out.append(Issue(kind: .finger, measure: n.measure, note: id, spot: d.spot, text: "\(place)：指法数字看不太清"))
                case .rhythm: out.append(Issue(kind: .rhythm, measure: n.measure, note: id, spot: d.spot, text: "第 \(measures[n.measure].number) 小节：原谱上的节奏有歧义，请对照看一眼"))
                case .missed: break
                }
            } else if d.kind == .missed, let s = d.spot {
                out.append(Issue(kind: .missed, spot: s, text: "照片上这里像有一个音，曲谱里没有"))
            }
        }
        for i in measures.indices {
            for staff in [1, 2] {
                let here = Dictionary(grouping: notes.filter { $0.measure == i && $0.staff == staff && $0.finger != nil && !$0.isGrace }, by: { ($0.onset * 96).rounded() })
                for (_, g) in here.sorted(by: { $0.key < $1.key }) where Set(g.map(\.finger)).count < g.count {
                    out.append(Issue(kind: .sameFinger, measure: i, note: g.first?.id, text: "第 \(measures[i].number) 小节\(staff == 1 ? "右手" : "左手")：同一个和弦里有两个 \(g.first!.finger!) 指"))
                }
            }
        }
        return out
    }

    static func beatsText(_ v: Double) -> String {
        for (d, name) in [(1.0, ""), (2.0, "/2"), (3.0, "/3"), (4.0, "/4"), (8.0, "/8")] where abs(v * d - (v * d).rounded()) < 0.01 {
            let n = Int((v * d).rounded()), whole = n / Int(d), rest = n % Int(d)
            if d == 1 { return "\(n)" }
            return whole > 0 ? "\(whole) 又 \(rest)\(name)" : "\(rest)\(name)"
        }
        return String(format: "%.2f", v)
    }
}

/// 试听用的声音事件，时间以四分音符为单位，从第一小节起累计，不展开反复。
public struct Sound: Equatable {
    public var id: String
    public var midi: Int
    public var start: Double
    public var length: Double
    public var staff: Int
}

extension Score {
    public func sounds() -> [Sound] {
        var starts: [Double] = [], at = 0.0
        for m in measures { starts.append(at); at += max(m.actual.values.max() ?? 0, 0.25) }
        var out: [Sound] = [], open: [Int: Int] = [:]
        for n in notes {
            guard let p = n.pitch, !n.isGrace, starts.indices.contains(n.measure) else { continue }
            let key = n.staff * 1000 + p.midi, start = starts[n.measure] + n.onset
            if n.tiedFromPrevious, let i = open[key] {
                out[i].length = start + n.beats - out[i].start
            } else {
                open[key] = out.count
                out.append(Sound(id: n.id, midi: p.midi, start: start, length: n.beats, staff: n.staff))
            }
            if !n.tiedToNext { open[key] = nil }
        }
        return out.sorted { ($0.start, $0.midi) < ($1.start, $1.midi) }
    }

    /// 某小节开始的时间。
    public func start(of measure: Int) -> Double { measures.prefix(measure).reduce(0) { $0 + max($1.actual.values.max() ?? 0, 0.25) } }
}
