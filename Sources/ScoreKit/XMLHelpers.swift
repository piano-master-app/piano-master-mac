import Foundation

extension XMLElement {
    func child(_ name: String) -> XMLElement? { elements(forName: name).first }
    func text(_ name: String) -> String? { child(name)?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
    func int(_ name: String) -> Int? { text(name).flatMap { Double($0) }.map { Int($0) } }
    func has(_ name: String) -> Bool { child(name) != nil }
    var parts: [XMLElement] { (children ?? []).compactMap { $0 as? XMLElement } }

    func remove(_ names: String...) {
        for name in names { for e in elements(forName: name) { e.detach() } }
    }

    static func make(_ name: String, _ text: String? = nil, _ attributes: [String: String] = [:]) -> XMLElement {
        let e = XMLElement(name: name, stringValue: text)
        for (k, v) in attributes.sorted(by: { $0.key < $1.key }) { e.set(k, v) }
        return e
    }

    func set(_ attribute: String, _ value: String?) {
        removeAttribute(forName: attribute)
        if let value { addAttribute(XMLNode.attribute(withName: attribute, stringValue: value) as! XMLNode) }
    }

    func value(_ attribute: String) -> String? { self.attribute(forName: attribute)?.stringValue }

    /// MusicXML 规定了子元素的先后次序，插错位置别的软件会拒绝打开。`order` 是完整次序，返回放好的元素。
    @discardableResult
    func place(_ e: XMLElement, order: [String]) -> XMLElement {
        let rank = order.firstIndex(of: e.name ?? "") ?? order.count
        var at = childCount
        for (i, c) in (children ?? []).enumerated() where c.kind == .element {
            if (order.firstIndex(of: c.name ?? "") ?? order.count) > rank { at = i; break }
        }
        insertChild(e, at: at)
        return e
    }

    /// 有就改内容，没有就按次序新建。
    @discardableResult
    func put(_ name: String, _ text: String, order: [String]) -> XMLElement {
        if let e = child(name) { e.stringValue = text; return e }
        return place(.make(name, text), order: order)
    }
}

enum Order {
    static let note = ["grace", "cue", "chord", "pitch", "unpitched", "rest", "duration", "tie", "instrument", "footnote", "level", "voice", "type", "dot",
                       "accidental", "time-modification", "stem", "notehead", "notehead-text", "staff", "beam", "notations", "lyric", "play", "listen"]
    static let notations = ["tied", "slur", "tuplet", "glissando", "slide", "ornaments", "technical", "articulations", "dynamics", "fermata", "arpeggiate"]
    static let attributes = ["footnote", "level", "divisions", "key", "time", "staves", "part-symbol", "instruments", "clef", "staff-details", "transpose", "directive", "measure-style"]
    static let root = ["work", "movement-number", "movement-title", "identification", "defaults", "credit", "part-list", "part"]
    static let barline = ["bar-style", "footnote", "level", "wavy-line", "segno", "coda", "fermata", "ending", "repeat"]
}
