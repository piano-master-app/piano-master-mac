import Foundation

// 对应安卓端 score/Lang.kt。改动时两边一起改。

/// 界面文字的翻译。代码和数据里一律是中文原文，显示时用 `loc` / `tr` 查表换成别的语言，没有译文就显示原文。
/// 译文在 Resources/lang/：`content.<语言>.json` 是课程、曲目和练习逻辑里的文字，由安卓工程导出，不要手改；`app.<语言>.json` 是 Mac 界面的。
/// 同一个词有两种意思时，在后面加“‖说明”分开，如 `关闭‖选项`；中文里不显示说明。
/// 存盘和同步的数据（每日计划等）不要存译文，否则换了语言、换了设备就对不上。
public enum Lang {
    public static let source = "zh"
    /// 能选的语言，和它们自己的叫法。加语言：在这里加一项，再加两个译文文件，还有 Info.plist 里的 CFBundleLocalizations。
    public static let all: [(code: String, name: String)] = [(source, "中文"), ("en", "English")]

    public private(set) static var code = source
    private static var table: [String: String] = [:]
    private static var patterns: [Pattern] = []
    /// 课包自带的译文，按课包编号。
    private static var packs: [String: [String: [String: String]]] = [:]
    private static var guessed: [String: String] = [:]
    /// 界面线程和后台线程都会查。
    private static let lock = NSRecursiveLock()

    /// `preferred` 是系统语言，按先后；都不支持时用英文。
    public static func pick(_ preferred: [String]) -> String {
        preferred.lazy.map { String($0.lowercased().prefix { $0 != "-" && $0 != "_" }) }.first { c in all.contains { $0.code == c } } ?? "en"
    }

    /// `directory` 是放译文文件的文件夹。
    public static func use(_ language: String, directory: URL?) {
        lock.lock(); defer { lock.unlock() }
        let next = all.contains { $0.code == language } ? language : source
        table = next == source ? [:] : read("content", next, directory).merging(read("app", next, directory)) { $1 }
        patterns = table.filter { $0.key.contains("{0}") }.map { Pattern(source: $0.key, target: $0.value) }.sorted { ($0.weight, $0.source) > ($1.weight, $1.source) }
        guessed = [:]; code = next
    }

    public static func read(_ name: String, _ language: String, _ directory: URL?) -> [String: String] {
        guard let f = directory?.appendingPathComponent("\(name).\(language).json"), let d = try? Data(contentsOf: f) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: d)) ?? [:]
    }

    /// 登记一个课包的译文：语言 → 原文 → 译文。换成空表就是去掉。
    public static func learn(pack: String, _ translations: [String: [String: String]]) {
        lock.lock(); defer { lock.unlock() }
        packs[pack] = translations.isEmpty ? nil : translations; guessed = [:]
    }

    static func find(_ text: String) -> String? { table[text] ?? packs.values.lazy.compactMap { $0[code]?[text] }.first }

    static func translate(_ text: String, _ args: [String]) -> String {
        lock.lock(); defer { lock.unlock() }
        let plain = String(text.prefix { $0 != "‖" })
        if code == source { return args.isEmpty ? find(text) ?? plain : fill(plain, args) }
        if let found = find(text) { return fill(found, args) }
        return args.isEmpty && hasHan(text) ? guess(plain) : fill(plain, args)
    }

    /// 已经填好数字和名字的整句（存盘的计划、模块抛出的错误），反过来对上带 {0} 的原文再翻译；填进去的部分也翻译。
    private static func guess(_ text: String) -> String {
        if let g = guessed[text] { return g }
        if guessed.count > 2000 { guessed = [:] }
        let g = patterns.lazy.compactMap { $0.translate(text) }.first ?? text
        guessed[text] = g; return g
    }

    private struct Pattern {
        let source: String, target: String
        /// 固定的字越多越先试，免得“{0}：{1}”抢在前面。
        let weight: Int
        private let slots: [Int], regex: NSRegularExpression
        init(source: String, target: String) {
            self.source = source; self.target = target
            var parts: [String] = [], found: [Int] = [], last = source.startIndex
            for m in Lang.slot.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                let r = Range(m.range, in: source)!
                parts.append(String(source[last..<r.lowerBound])); found.append(Int(source[Range(m.range(at: 1), in: source)!])!); last = r.upperBound
            }
            parts.append(String(source[last...]))
            weight = parts.reduce(0) { $0 + $1.count }; slots = found
            regex = try! NSRegularExpression(pattern: "^" + parts.map(NSRegularExpression.escapedPattern).joined(separator: "(.+?)") + "$", options: .dotMatchesLineSeparators)
        }
        func translate(_ text: String) -> String? {
            guard let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            var args = [String](repeating: "", count: (slots.max() ?? 0) + 1)
            for (i, s) in slots.enumerated() { args[s] = Lang.translate(String(text[Range(m.range(at: i + 1), in: text)!]), []) }
            return Lang.fill(target, args)
        }
    }

    static let slot = try! NSRegularExpression(pattern: #"\{(\d)\}"#)
    /// {0} 或 {0|bar|bars}
    private static let any = try! NSRegularExpression(pattern: #"\{(\d)(?:\|([^|}]*)\|([^}]*))?\}"#)
    private static let han = CharacterSet(charactersIn: "\u{4e00}"..."\u{9fff}").union(CharacterSet(charactersIn: "、，。：；？！（）《》“”"))
    public static func hasHan(_ s: String) -> Bool { s.unicodeScalars.contains { han.contains($0) } }

    /// {0} 换成参数；{0|bar|bars} 按参数是不是 1 选一个。参数里碰巧有花括号也不会再替换。
    static func fill(_ text: String, _ args: [String]) -> String {
        if args.isEmpty { return text }
        var out = "", last = text.startIndex
        for m in any.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let r = Range(m.range, in: text)!, i = Int(text[Range(m.range(at: 1), in: text)!])!, arg = i < args.count ? args[i] : ""
            out += text[last..<r.lowerBound]; last = r.upperBound
            if let one = Range(m.range(at: 2), in: text), let many = Range(m.range(at: 3), in: text) { out += arg == "1" ? text[one] : text[many] } else { out += arg }
        }
        return out + text[last...]
    }
}

/// 带插值的中文原文：`"已导入 \(n) 首曲谱"` 记成“已导入 {0} 首曲谱”和参数。
public struct Phrase: ExpressibleByStringInterpolation {
    let key: String, args: [String]
    public init(stringLiteral value: String) { key = value; args = [] }
    public init(stringInterpolation s: StringInterpolation) { key = s.key; args = s.args }
    public struct StringInterpolation: StringInterpolationProtocol {
        var key = "", args: [String] = []
        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ literal: String) { key += literal }
        public mutating func appendInterpolation<T>(_ value: T) { key += "{\(args.count)}"; args.append("\(value)") }
    }
}

/// 把写在代码里的中文原文换成当前语言。
public func loc(_ phrase: Phrase) -> String { Lang.translate(phrase.key, phrase.args) }
/// 把数据里的中文原文（课程、曲名、计划、报错）换成当前语言。
public func tr(_ text: String) -> String { Lang.translate(text, []) }
