import Foundation

/// 解析曲谱用的轻量 XML 树。只保留元素、属性和文字；写回时没动过的内容原样保留。
final class XmlElement {
    enum Node {
        case element(XmlElement)
        case text(String)
        /// 注释等不关心的内容，只记住“这里有东西”，写回时 <a></a> 与 <a/> 的写法才和安卓端一致。
        case other
    }

    let tagName: String
    private(set) var attributes: [String: String]
    private(set) var nodes: [Node] = []

    init(_ tagName: String, _ attributes: [String: String] = [:]) { self.tagName = tagName; self.attributes = attributes }

    var children: [XmlElement] { nodes.compactMap { if case .element(let e) = $0 { e } else { nil } } }

    func child(_ name: String) -> XmlElement? {
        for n in nodes { if case .element(let e) = n, e.tagName == name { return e } }
        return nil
    }

    func all(_ name: String) -> [XmlElement] { children.filter { $0.tagName == name } }
    func has(_ name: String) -> Bool { child(name) != nil }
    func text(_ name: String) -> String? { child(name)?.textContent.trimmed }
    func int(_ name: String) -> Int? { text(name)?.int32 }
    func attr(_ name: String) -> String? { attributes[name].flatMap { $0.isEmpty ? nil : $0 } }
    func setAttribute(_ name: String, _ value: String) { attributes[name] = value }

    var textContent: String {
        get {
            var out = ""
            collect(&out)
            return out
        }
        set { nodes = newValue.isEmpty ? [] : [.text(newValue)] }
    }

    private func collect(_ out: inout String) {
        for n in nodes {
            switch n {
            case .element(let e): e.collect(&out)
            case .text(let s): out += s
            case .other: break
            }
        }
    }

    func appendChild(_ e: XmlElement) { nodes.append(.element(e)) }
    func removeChild(_ e: XmlElement) { nodes.removeAll { if case .element(let x) = $0 { x === e } else { false } } }

    /// before 为空时加在最后。
    func insertBefore(_ e: XmlElement, _ before: XmlElement?) {
        let at = before.flatMap { b in nodes.firstIndex { if case .element(let x) = $0 { x === b } else { false } } }
        nodes.insert(.element(e), at: at ?? nodes.count)
    }

    fileprivate func append(_ n: Node) {
        if case .text(let s) = n, case .text(let last)? = nodes.last { nodes[nodes.count - 1] = .text(last + s) } else { nodes.append(n) }
    }
}

enum Xml {
    /// 解析并返回根元素。不加载外部实体，也不联网取文档类型声明。
    static func parse(_ data: Data) throws -> XmlElement {
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = builder
        let ok = parser.parse()
        // XMLParser 会丢掉文件内部定义的实体（<!ENTITY …>）。这种文件极少见，改用 XMLDocument 读，代价是元素之间的空白不保留
        if builder.hasEntities, let root = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]).rootElement() { return try convert(root, 0) }
        guard ok, let root = builder.root else { throw ScoreFormatError("曲谱内容不是有效的 XML") }
        return root
    }

    /// 层数过深的文件多半是恶意构造的，递归处理会耗尽栈空间。
    private static let maxDepth = 200

    private static func convert(_ e: XMLElement, _ depth: Int) throws -> XmlElement {
        guard depth < maxDepth else { throw ScoreFormatError("曲谱内容不是有效的 XML") }
        let out = XmlElement(e.name ?? "", Dictionary((e.attributes ?? []).map { ($0.name ?? "", $0.stringValue ?? "") }, uniquingKeysWith: { a, _ in a }))
        for n in e.children ?? [] {
            switch n.kind {
            case .element: out.append(.element(try convert(n as! XMLElement, depth + 1)))
            case .text: out.append(.text(n.stringValue ?? ""))
            default: out.append(.other)
            }
        }
        return out
    }

    static func escape(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for c in s.unicodeScalars {
            switch c {
            case "&": out.append(contentsOf: "&amp;".unicodeScalars)
            case "<": out.append(contentsOf: "&lt;".unicodeScalars)
            case ">": out.append(contentsOf: "&gt;".unicodeScalars)
            case "\"": out.append(contentsOf: "&quot;".unicodeScalars)
            case "\n", "\t": out.append(c)
            default: if c.value >= 0x20 { out.append(c) }
            }
        }
        return String(out)
    }

    static func serialize(_ e: XmlElement) -> String {
        var out = ""
        write(e, &out)
        return out
    }

    private static func write(_ e: XmlElement, _ out: inout String) {
        out += "<"; out += e.tagName
        // 安卓端单元测试所用的解析器按名称排列属性，这里取同样的次序
        for (k, v) in e.attributes.sorted(by: { $0.key.utf16.lexicographicallyPrecedes($1.key.utf16) }) {
            out += " "; out += k; out += "=\""; out += escape(v); out += "\""
        }
        if e.nodes.isEmpty { out += "/>"; return }
        out += ">"
        for n in e.nodes {
            switch n {
            case .element(let c): write(c, &out)
            case .text(let s): out += escape(s)
            case .other: break
            }
        }
        out += "</"; out += e.tagName; out += ">"
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var root: XmlElement?
        var hasEntities = false
        private var stack: [XmlElement] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            let e = XmlElement(name, attributes)
            if let top = stack.last { top.append(.element(e)) } else { root = e }
            stack.append(e)
            if stack.count > maxDepth { parser.abortParsing() }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { stack.removeLast() }
        func parser(_ parser: XMLParser, foundCharacters s: String) { stack.last?.append(.text(s)) }
        func parser(_ parser: XMLParser, foundCDATA data: Data) { stack.last?.append(.text(String(decoding: data, as: UTF8.self))) }
        func parser(_ parser: XMLParser, foundComment comment: String) { stack.last?.append(.other) }
        func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) { stack.last?.append(.other) }
        func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { hasEntities = true; parser.abortParsing() }
        func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) { hasEntities = true; parser.abortParsing() }
    }
}
