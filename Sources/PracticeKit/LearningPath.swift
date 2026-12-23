import Foundation

// 对应安卓端 score/LearningPath.kt。改动时两边一起改。

/// 学一小段或整首时的一个台阶。
public struct Stage: Equatable {
    public let id: String
    public let kind: Kind
    public let mode: PracticeMode
    public let hands: Set<Hand>
    /// 曲谱上的小节范围，含两端。
    public let measures: ClosedRange<Int>
    public let speed: Double
    public let passPercent: Int

    init(_ id: String, _ kind: Kind, _ mode: PracticeMode, _ hands: Set<Hand>, _ measures: ClosedRange<Int>, speed: Double = 1, passPercent: Int = 0) {
        self.id = id; self.kind = kind; self.mode = mode; self.hands = hands; self.measures = measures; self.speed = speed; self.passPercent = passPercent
    }

    public enum Kind: String, CaseIterable {
        case listen = "LISTEN", right = "RIGHT", left = "LEFT", single = "SINGLE", together = "TOGETHER", slow = "SLOW", whole = "WHOLE"
        public var label: String {
            switch self {
            case .listen: "听一遍"
            case .right: "右手"
            case .left: "左手"
            case .single: "弹对音"
            case .together: "双手慢合"
            case .slow: "跟拍"
            case .whole: "整首"
            }
        }
        public var tip: String {
            switch self {
            case .listen: "先听熟旋律，眼睛跟着音符走。"
            case .right, .left: "应用会等你弹对再往下走，另一只手由应用伴奏。"
            case .single: "应用会等你弹对再往下走，不用着急。"
            case .together: "两手同时落下的音要一起按。慢一点没关系，应用会等你。"
            case .slow: "这次节拍不会停下来等你。弹错了也别停，继续往下走。"
            case .whole: "从头到尾连起来弹。"
            }
        }
    }

    public var title: String { kind == .slow || (kind == .whole && mode == .tempo) ? "\(kind.label) \(roundHalfUp(speed * 100))%" : kind.label }
}

public struct Section {
    public let index: Int, measures: ClosedRange<Int>, stages: [Stage]
    /// 与前面第几段完全一样（从 0 起），学过就不用再学。
    public let sameAs: Int?
}

/// 把一首曲子拆成小段，逐段按固定台阶学会，再连成整首。
public final class LearningPath {
    public let sections: [Section], whole: [Stage]
    /// 需要实际去做的台阶，按学习顺序。
    public let stages: [Stage]
    private let sectionOf: [String: Section]

    init(sections: [Section], whole: [Stage]) {
        self.sections = sections; self.whole = whole
        stages = sections.filter { $0.sameAs == nil }.flatMap(\.stages) + whole
        sectionOf = Dictionary(sections.flatMap { sec in sec.stages.map { ($0.id, sec) } }, uniquingKeysWith: { $1 })
    }

    /// 已经会弹这一段的人，跳过的"听一遍"也算过了，不再带他回去听。
    private func settled(_ s: Stage, _ done: Set<String>) -> Bool {
        done.contains(s.id) || (s.kind == .listen && (sectionOf[s.id]?.stages ?? []).contains { done.contains($0.id) })
    }

    public func next(_ done: Set<String>) -> Stage? { stages.first { !settled($0, done) } }
    public func progress(_ done: Set<String>) -> Double { stages.isEmpty ? 0 : Double(stages.filter { settled($0, done) }.count) / Double(stages.count) }

    public static func of(_ score: SheetMusic, _ timeline: Timeline) -> LearningPath {
        guard !score.measures.isEmpty else { return LearningPath(sections: [], whole: []) }
        let hands = Set(timeline.notes.filter { !$0.grace }.map(\.hand))
        let ranges = split(score)
        let prints = ranges.map { fingerprint(score, $0) }
        let sections = ranges.enumerated().map { i, r in
            let same = prints.firstIndex(of: prints[i])!
            let own = handsIn(score, r)
            return Section(index: i, measures: r, stages: steps("s\(i)", r, own.isEmpty ? hands : own), sameAs: same < i ? same : nil)
        }
        let all = 0...(score.measures.count - 1)
        // 只有一段的短曲，分段练完再从头弹到位即可
        let speeds = sections.count == 1 ? [0.8, 1.0] : [0.7, 0.85, 1.0]
        let whole = (sections.count > 1 ? [Stage("w-wait", .whole, .wait, hands, all, passPercent: 80)] : []) +
            speeds.map { Stage("w-\(roundHalfUp($0 * 100))", .whole, .tempo, hands, all, speed: $0, passPercent: 80) }
        return LearningPath(sections: sections, whole: whole)
    }

    private static func steps(_ id: String, _ r: ClosedRange<Int>, _ hands: Set<Hand>) -> [Stage] {
        var out = [Stage("\(id)-listen", .listen, .listen, hands, r)]
        if hands.count == 2 {
            out.append(Stage("\(id)-right", .right, .wait, [.right], r, passPercent: 85))
            out.append(Stage("\(id)-left", .left, .wait, [.left], r, passPercent: 85))
            out.append(Stage("\(id)-both", .together, .wait, hands, r, passPercent: 80))
        } else { out.append(Stage("\(id)-one", .single, .wait, hands, r, passPercent: 85)) }
        out.append(Stage("\(id)-slow", .slow, .tempo, hands, r, speed: 0.6, passPercent: 75))
        return out
    }

    private static func handsIn(_ score: SheetMusic, _ r: ClosedRange<Int>) -> Set<Hand> {
        Set(r.flatMap { score.measures[$0].events }.filter { !$0.isRest }.map { $0.staff == 0 ? Hand.right : .left })
    }

    /// 每段约四小节，优先在反复记号、双小节线、长音或休止处断开。
    static func split(_ score: SheetMusic) -> [ClosedRange<Int>] {
        let n = score.measures.count
        var out: [ClosedRange<Int>] = []
        var a = 0
        while a < n {
            let left = n - a
            if left <= 5 { out.append(a...(n - 1)); break }
            let best = (3...5).maxBy { len -> Double in
                closing(score, a + len - 1) + (len == 4 ? 1.5 : 0) - ((1...2).contains(left - len) ? 3 : 0)
            }!
            out.append(a...(a + best - 1))
            a += best
        }
        return out
    }

    /// 第 i 小节作为乐句结尾有多合适。
    private static func closing(_ score: SheetMusic, _ i: Int) -> Double {
        let m = score.measures[i]
        guard let next = score.measures[safe: i + 1] else { return 5 }
        var s = 0.0
        if m.endRepeat > 0 || next.startRepeat || m.doubleBar { s += 3 }
        if next.fifths != m.fifths || next.beats != m.beats { s += 2 }
        if let melody = m.events.filter({ $0.staff == 0 && $0.grace == nil }).maxBy({ $0.tick }), melody.isRest || melody.dur * 2 >= m.length { s += 1.5 }
        // 延音线或连线跨过去说明乐句没断
        if m.events.contains(where: { e in e.notes.contains { $0.tieStart } && e.tick + e.dur >= m.length }) { s -= 3 }
        return s
    }

    private static func fingerprint(_ score: SheetMusic, _ r: ClosedRange<Int>) -> String {
        r.map { i -> String in
            let events = score.measures[i].events.filter { !$0.isRest }.stableSorted { ($0.staff, $0.tick) < ($1.staff, $1.tick) }
            return events.map { e -> String in
                "\(e.staff):\(e.tick):\(e.dur):" + e.notes.map { String($0.midi) }.joined(separator: "+")
            }.joined(separator: ",")
        }.joined(separator: "|")
    }
}

/// 弹完一遍之后，对学习者最有用的下一步。每种情况都带着给学习者看的说明，用 advice 取。
public enum NextStep: Equatable {
    case slowDown(speed: Double, advice: String)
    case speedUp(speed: Double, advice: String)
    case fixMeasures(written: ClosedRange<Int>, advice: String)
    case tryTempo(speed: Double, advice: String)
    /// 跟拍还太早，先回到不计时间的方式。
    case backToWait(advice: String)
    /// 一个音都没收到，多半是没连上琴或没赶上开头。
    case nothingHeard(advice: String)
    case done(advice: String)

    public var advice: String {
        switch self {
        case .slowDown(_, let a), .speedUp(_, let a), .fixMeasures(_, let a), .tryTempo(_, let a), .backToWait(let a), .nothingHeard(let a), .done(let a): a
        }
    }

    /// numberOf：小节序号（从 0 起）→ 显示用的小节号。
    public static func after(_ r: RunResult, _ mode: PracticeMode, numberOf: (Int) -> Int) -> NextStep {
        let pct = roundHalfUp(r.speed * 100)
        func fix() -> NextStep? {
            guard let w = r.weakest() else { return nil }
            let last = r.measures.map(\.written).max()!
            let range = w.lowerBound...min(w.upperBound, last)
            let names = range.count == 1 ? "第 \(numberOf(range.lowerBound)) 小节" : "第 \(numberOf(range.lowerBound))–\(numberOf(range.upperBound)) 小节"
            return .fixMeasures(written: range, advice: "\(names)错得最多，单独练几遍最见效。")
        }
        if mode == .wait {
            if r.percent < 90, let f = fix() { return f }
            return .tryTempo(speed: 0.6, advice: "音都弹对了。接下来放慢到 60%，跟着节拍弹。")
        }
        let slower = Double(roundHalfUp((r.speed - 0.2) * 20)) / 20
        if r.hit == 0 && r.wrong == 0 { return .nothingHeard(advice: "没有收到你弹的音。看看右上角琴有没有连上，听完预备拍就可以弹了。") }
        if r.percent < 60 && slower >= 0.4 { return .slowDown(speed: slower, advice: "速度有点快。放慢到 \(roundHalfUp(slower * 100))%，先求弹稳。") }
        if r.percent < 60 { return .backToWait(advice: "跟节拍还有点早。先回到不计时间的方式，把音弹熟。") }
        if r.percent < 85 { return fix() ?? .slowDown(speed: max(slower, 0.4), advice: "再放慢一点，把节奏弹稳。") }
        if r.early > r.late * 2 && r.early > r.expected / 5 { return .slowDown(speed: r.speed, advice: "音很准，只是整体偏早。打开节拍器，等拍点到了再落键。") }
        if r.late > r.early * 2 && r.late > r.expected / 5 { return .slowDown(speed: r.speed, advice: "音很准，只是整体偏晚。眼睛比手多看一拍，提前准备。") }
        if r.speed < 0.995 {
            let faster = min(1, Double(roundHalfUp((r.speed + 0.1) * 20)) / 20)
            return .speedUp(speed: faster, advice: "\(pct)% 已经弹稳了，试试 \(roundHalfUp(faster * 100))%。")
        }
        return .done(advice: "原速弹下来了，可以学下一首了。")
    }
}
