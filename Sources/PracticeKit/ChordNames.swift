import Foundation

// 对应安卓端 score/ChordNames.kt。改动时两边一起改。

/// 由按下的键推断和弦名，自由弹奏时显示。
public enum ChordNames {
    private static let SHAPES: [(Set<Int>, String)] = [
        ([0, 4, 7], ""), ([0, 3, 7], "m"), ([0, 3, 6], "dim"), ([0, 4, 8], "aug"),
        ([0, 2, 7], "sus2"), ([0, 5, 7], "sus4"),
        ([0, 4, 7, 10], "7"), ([0, 4, 7, 11], "maj7"), ([0, 3, 7, 10], "m7"), ([0, 3, 7, 11], "m(maj7)"),
        ([0, 3, 6, 10], "m7♭5"), ([0, 3, 6, 9], "dim7"), ([0, 4, 7, 9], "6"), ([0, 3, 7, 9], "m6"),
        ([0, 2, 4, 7], "add9"), ([0, 2, 4, 7, 10], "9"), ([0, 2, 4, 7, 11], "maj9"), ([0, 2, 3, 7, 10], "m9"),
        ([0, 4, 10], "7"), ([0, 4, 11], "maj7"), ([0, 3, 10], "m7"),
    ]
    private static let NAMES = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]

    public static func pitchName(_ midi: Int) -> String { NAMES[floorMod(midi, 12)] }

    public static func of<S: Collection>(_ keys: S) -> String? where S.Element == Int {
        guard keys.count >= 3 else { return nil }
        let bass = floorMod(keys.min()!, 12)
        let classes = Set(keys.map { floorMod($0, 12) })
        // 优先把最低音当根音，其次再考虑转位
        for root in [bass] + classes.subtracting([bass]).sorted() {
            let shape = Set(classes.map { floorMod($0 - root, 12) })
            guard let suffix = SHAPES.first(where: { $0.0 == shape })?.1 else { continue }
            return NAMES[root] + suffix + (root != bass ? "/" + NAMES[bass] : "")
        }
        return nil
    }
}
