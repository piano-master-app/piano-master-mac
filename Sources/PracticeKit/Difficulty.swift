import Foundation

// 对应安卓端 score/Difficulty.kt。改动时两边一起改。

/// 粗略估计难度，1（入门）到 10（高级）。只用来排序和筛选。
public enum Difficulty {
    public static func of(_ score: SheetMusic, _ timeline: Timeline) -> Int {
        if timeline.steps.isEmpty { return 1 }
        let seconds = max(timeline.durationMs / 1000, 1)
        let notes = timeline.notes.filter { !$0.grace }
        let steps = Double(timeline.steps.count)
        let density = Double(notes.count) / seconds
        let bothHands = Double(timeline.steps.filter { s in Set(s.notes.map(\.hand)).count == 2 }.count) / steps
        let chord = Double(notes.count) / steps
        let spans = timeline.steps.map { s in
            Hand.allCases.map { h -> Int in
                let n = s.notes.filter { $0.hand == h }
                return n.isEmpty ? 0 : n.last!.midi - n.first!.midi
            }.max()!
        }.sorted()
        let span = spans[min(Int(Double(spans.count) * 0.9), spans.count - 1)]
        let black = Double(notes.filter { [1, 3, 6, 8, 10].contains($0.midi % 12) }.count) / Double(notes.count)
        let leaps = Hand.allCases.map { h -> Double in
            let tops = notes.filter { $0.hand == h }.map(\.midi)
            return tops.count < 2 ? 0 : average(zip(tops, tops.dropFirst()).map { abs($0 - $1) })
        }.max()!
        let raw = 1.9 * log(1 + density) + 1.6 * bothHands + 0.8 * (chord - 1) + Double(span) / 8 + 2 * black + leaps / 5 - 0.8
        return truncated(raw).clamped(1, 10)
    }
}
