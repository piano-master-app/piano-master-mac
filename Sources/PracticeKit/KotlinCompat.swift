import Foundation

// 与安卓端结果逐项一致所需要的小工具：稳定排序、按出现次序分组、取整和去空白的规则都照 Kotlin 的来。

extension Sequence {
    /// 稳定排序。Swift 标准库不保证相等的元素保持原来的次序。
    func stableSorted(by less: (Element, Element) -> Bool) -> [Element] {
        enumerated().sorted { a, b in
            if less(a.element, b.element) { return true }
            if less(b.element, a.element) { return false }
            return a.offset < b.offset
        }.map(\.element)
    }

    func stableSorted<K: Comparable>(on key: (Element) -> K) -> [Element] {
        map { (key($0), $0) }.stableSorted { $0.0 < $1.0 }.map(\.1)
    }

    /// 分组，组的次序按第一次出现的先后。
    func grouped<K: Hashable>(by key: (Element) -> K) -> [(key: K, items: [Element])] {
        var at: [K: Int] = [:]
        var out: [(key: K, items: [Element])] = []
        for e in self {
            let k = key(e)
            if let i = at[k] { out[i].items.append(e) } else { at[k] = out.count; out.append((k, [e])) }
        }
        return out
    }

    /// 分组后按键从小到大排列。
    func groupedSorted<K: Hashable & Comparable>(by key: (Element) -> K) -> [(key: K, items: [Element])] {
        grouped(by: key).sorted { $0.key < $1.key }
    }

    /// 键最小的元素；有几个一样小时取最前面的。
    func minBy<K: Comparable>(_ key: (Element) -> K) -> Element? {
        var best: (K, Element)?
        for e in self { let k = key(e); if best == nil || k < best!.0 { best = (k, e) } }
        return best?.1
    }

    /// 键最大的元素；有几个一样大时取最前面的。
    func maxBy<K: Comparable>(_ key: (Element) -> K) -> Element? {
        var best: (K, Element)?
        for e in self { let k = key(e); if best == nil || k > best!.0 { best = (k, e) } }
        return best?.1
    }

    func distinct<K: Hashable>(by key: (Element) -> K) -> [Element] {
        var seen = Set<K>()
        return filter { seen.insert(key($0)).inserted }
    }

    func firstMap<T>(_ f: (Element) -> T?) -> T? {
        for e in self { if let r = f(e) { return r } }
        return nil
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

extension Comparable {
    func clamped(_ low: Self, _ high: Self) -> Self { self < low ? low : (self > high ? high : self) }
}

/// Math.round：四舍五入，正好一半时向正无穷取整。
func roundHalfUp(_ x: Double) -> Int {
    guard x.isFinite else { return x.isNaN ? 0 : (x > 0 ? Int(Int32.max) : Int(Int32.min)) }
    let f = x.rounded(.down)
    return Int((x - f >= 0.5 ? f + 1 : f).clamped(-9e15, 9e15))
}

/// Double.toInt()：去掉小数部分，超出 32 位的取边界值，非数字为 0。
func truncated(_ x: Double) -> Int {
    x.isNaN ? 0 : Int(x.clamped(Double(Int32.min), Double(Int32.max)))
}

/// 乘除中间结果按 32 位截断，与 Kotlin 的 Int 一致，坏文件里的离谱数字也不会让程序崩溃。
func wrap32(_ x: Int) -> Int { Int(Int32(truncatingIfNeeded: x)) }

func average(_ a: [Int]) -> Double { a.isEmpty ? .nan : a.reduce(0.0) { $0 + Double($1) } / Double(a.count) }

extension Unicode.Scalar {
    /// Kotlin 的 Char.isWhitespace。
    var isKotlinSpace: Bool {
        switch value {
        case 9...13, 0x1C...0x20, 0xA0: return true
        case 0..<0x1680: return false
        default:
            switch properties.generalCategory {
            case .spaceSeparator, .lineSeparator, .paragraphSeparator: return true
            default: return false
            }
        }
    }

    /// Kotlin 的 Char.isLetter；基本平面以外的字在 Kotlin 里是两个代理字符，不算字母。
    var isKotlinLetter: Bool {
        guard value <= 0xFFFF else { return false }
        switch properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return false
        }
    }
}

extension StringProtocol {
    /// 去掉首尾空白，空白的范围与 Kotlin 的 trim() 一致。
    var trimmed: String {
        let u = unicodeScalars
        guard let a = u.firstIndex(where: { !$0.isKotlinSpace }), let b = u.lastIndex(where: { !$0.isKotlinSpace }) else { return "" }
        return String(String.UnicodeScalarView(u[a...b]))
    }

    var isBlank: Bool { unicodeScalars.allSatisfy(\.isKotlinSpace) }

    /// toIntOrNull：可带正负号的十进制整数，必须在 32 位范围内。
    var int32: Int? { Int32(self).map(Int.init) }

    /// toDoubleOrNull 的常见写法；不接受 inf、nan 这类文字。
    var double: Double? {
        let s = trimmed
        guard !s.isEmpty, s.utf8.allSatisfy({ (48...57).contains($0) || $0 == 43 || $0 == 45 || $0 == 46 || $0 == 69 || $0 == 101 }) else { return nil }
        return Double(s)
    }

    func split(_ separators: Set<Character>) -> [String] {
        let parts: [SubSequence] = split(maxSplits: .max, omittingEmptySubsequences: false, whereSeparator: { separators.contains($0) })
        return parts.map { String($0) }
    }
}

/// java.lang.String.hashCode
func javaHash(_ s: String) -> Int32 { s.utf16.reduce(Int32(0)) { $0 &* 31 &+ Int32($1) } }

/// 一组互不相同的字符串在 java.util.HashMap 里的遍历次序。`keys` 按放入的先后排列。
/// 安卓端有一处按 HashMap 的次序输出连线，会影响连线编号，这里照样重现。
func javaHashOrder(_ keys: [String]) -> [String] {
    var size = 16
    while keys.count * 4 > size * 3 { size *= 2 }
    return keys.stableSorted(on: { k -> Int in
        let h = UInt32(bitPattern: javaHash(k))
        return Int((h ^ (h >> 16)) & UInt32(size - 1))
    })
}
