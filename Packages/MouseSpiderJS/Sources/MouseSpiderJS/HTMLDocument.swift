import Foundation

/// The content of an HTML element: a nested element or a run of text.
public enum HTMLContent {
    case element(HTMLNode)
    case text(String)

    var html: String {
        switch self {
        case .text(let text): HTMLNode.escapeText(text)
        case .element(let node): node.outerHTML
        }
    }
}

/// One parsed HTML element.
public final class HTMLNode {
    public weak var parent: HTMLNode?
    public let name: String
    public var attributes: [(name: String, value: String)]
    public var children: [HTMLContent]

    public static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr",
    ]

    init(name: String, attributes: [(name: String, value: String)] = []) {
        self.name = name
        self.attributes = attributes
        self.children = []
    }

    public func attribute(_ name: String) -> String? {
        let wanted = name.lowercased()
        return attributes.first { $0.name == wanted }?.value
    }

    public var classNames: [String] {
        attribute("class")?.split(whereSeparator: \.isHTMLSpace).map(String.init) ?? []
    }

    public var identifier: String? {
        attribute("id")
    }

    public var textContent: String {
        var output = ""
        for child in children {
            switch child {
            case .text(let text): output += text
            case .element(let node):
                if node.name != "script" && node.name != "style" { output += node.textContent }
            }
        }
        return output
    }

    public var innerHTML: String {
        children.map(\.html).joined()
    }

    public var outerHTML: String {
        if name.hasPrefix("#") { return innerHTML }
        var output = "<" + name
        for attribute in attributes {
            output += " " + attribute.name + "=\"" + Self.escapeAttribute(attribute.value) + "\""
        }
        output += ">"
        if Self.voidElements.contains(name) { return output }
        return output + innerHTML + "</" + name + ">"
    }

    /// All element descendants in document order.
    public func descendants() -> [HTMLNode] {
        var nodes: [HTMLNode] = []
        for child in children {
            if case .element(let node) = child {
                nodes.append(node)
                nodes += node.descendants()
            }
        }
        return nodes
    }

    static func escapeText(_ text: String) -> String {
        text.replacingAll("&", with: "&amp;").replacingAll("<", with: "&lt;").replacingAll(">", with: "&gt;")
    }

    static func escapeAttribute(_ text: String) -> String {
        escapeText(text).replacingAll("\"", with: "&quot;")
    }

    /// Decodes the HTML entities that appear in feeds and pages; unknown ones are kept.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var output = ""
        var rest = Substring(text)
        while let ampersand = rest.firstIndex(of: "&") {
            output += rest[..<ampersand]
            let after = rest[rest.index(after: ampersand)...]
            guard let semicolon = after.prefix(12).firstIndex(of: ";") else {
                output += "&"
                rest = after
                continue
            }
            let entity = after[..<semicolon]
            if let decoded = decodeEntity(String(entity)) {
                output.unicodeScalars.append(decoded)
            } else {
                output += rest[ampersand...semicolon]
            }
            rest = after[after.index(after: semicolon)...]
        }
        return output + rest
    }

    private static func decodeEntity(_ entity: String) -> Unicode.Scalar? {
        switch entity {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return "\u{00a0}"
        default:
            if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                return UInt32(entity.dropFirst(2), radix: 16).flatMap { Unicode.Scalar($0) }
            }
            if entity.hasPrefix("#") {
                return UInt32(entity.dropFirst()).flatMap { Unicode.Scalar($0) }
            }
            return nil
        }
    }
}

/// A small, forgiving HTML reader.
///
/// It knows the parts of HTML that make pages parseable without a validator: void elements,
/// raw-text elements like `<script>`, common implied end tags (`<li>`, `<td>`, `<p>`), comments,
/// doctypes and entities. It does not build a fully spec-compliant tree.
public enum HTMLParser {
    public static func parse(_ html: String) -> HTMLNode {
        let root = HTMLNode(name: "#document")
        var stack: [HTMLNode] = [root]
        let chars = Array(html)
        let count = chars.count
        var index = 0

        func starts(with literal: String, at position: Int) -> Bool {
            var cursor = position
            for character in literal {
                guard cursor < count, chars[cursor] == character else { return false }
                cursor += 1
            }
            return true
        }

        func startsCaseInsensitive(with literal: String, at position: Int) -> Bool {
            var cursor = position
            for character in literal {
                guard cursor < count, String(chars[cursor]).lowercased() == String(character).lowercased() else {
                    return false
                }
                cursor += 1
            }
            return true
        }

        func skipPast(_ marker: String) {
            while index < count {
                if starts(with: marker, at: index) {
                    index += marker.count
                    return
                }
                index += 1
            }
        }

        func appendText(_ text: String) {
            guard let current = stack.last, !text.isEmpty else { return }
            let decoded = HTMLNode.decodeEntities(text)
            if case .text(let existing)? = current.children.last {
                current.children[current.children.count - 1] = .text(existing + decoded)
            } else {
                current.children.append(.text(decoded))
            }
        }

        func readName() -> String {
            var name = ""
            while index < count, chars[index].isHTMLNameCharacter {
                name.append(chars[index])
                index += 1
            }
            return name.lowercased()
        }

        func parseAttributes() -> (attributes: [(name: String, value: String)], selfClosing: Bool) {
            var attributes: [(name: String, value: String)] = []
            var selfClosing = false
            while index < count {
                while index < count, chars[index].isHTMLSpace { index += 1 }
                guard index < count else { break }
                if chars[index] == ">" {
                    index += 1
                    break
                }
                if chars[index] == "/" {
                    if index + 1 < count, chars[index + 1] == ">" {
                        selfClosing = true
                        index += 2
                        break
                    }
                    index += 1
                    continue
                }
                var name = ""
                while index < count, !chars[index].isHTMLSpace, chars[index] != "=", chars[index] != ">",
                    !(chars[index] == "/" && index + 1 < count && chars[index + 1] == ">")
                {
                    name.append(chars[index])
                    index += 1
                }
                guard !name.isEmpty else {
                    index += 1
                    continue
                }
                while index < count, chars[index].isHTMLSpace { index += 1 }
                var value = ""
                if index < count, chars[index] == "=" {
                    index += 1
                    while index < count, chars[index].isHTMLSpace { index += 1 }
                    if index < count, chars[index] == "\"" || chars[index] == "'" {
                        let quote = chars[index]
                        index += 1
                        let start = index
                        while index < count, chars[index] != quote { index += 1 }
                        value = String(chars[start..<index])
                        if index < count { index += 1 }
                    } else {
                        let start = index
                        while index < count, !chars[index].isHTMLSpace, chars[index] != ">" { index += 1 }
                        value = String(chars[start..<index])
                    }
                }
                attributes.append((name.lowercased(), HTMLNode.decodeEntities(value)))
            }
            return (attributes, selfClosing)
        }

        while index < count {
            guard chars[index] == "<" else {
                let start = index
                while index < count, chars[index] != "<" { index += 1 }
                appendText(String(chars[start..<index]))
                continue
            }
            if starts(with: "<!--", at: index) {
                index += 4
                skipPast("-->")
                continue
            }
            if starts(with: "<![CDATA[", at: index) {
                index += 9
                let start = index
                while index < count, !starts(with: "]]>", at: index) { index += 1 }
                appendText(String(chars[start..<index]))
                skipPast("]]>")
                continue
            }
            if starts(with: "<!", at: index) || starts(with: "<?", at: index) {
                index += 2
                skipPast(">")
                continue
            }
            if starts(with: "</", at: index) {
                index += 2
                let name = readName()
                skipPast(">")
                if let position = stack.lastIndex(where: { $0.name == name }), position > 0 {
                    stack.removeSubrange(position...)
                }
                continue
            }
            if index + 1 < count, chars[index + 1].isLetter {
                index += 1
                let name = readName()
                let parsed = parseAttributes()
                let node = HTMLNode(name: name, attributes: parsed.attributes)
                while stack.count > 1, Self.closes(top: stack[stack.count - 1].name, opened: name) {
                    stack.removeLast()
                }
                let parent = stack[stack.count - 1]
                parent.children.append(.element(node))
                node.parent = parent
                if parsed.selfClosing || HTMLNode.voidElements.contains(name) { continue }
                if name == "script" || name == "style" {
                    let closing = "</" + name
                    let start = index
                    while index < count, !startsCaseInsensitive(with: closing, at: index) { index += 1 }
                    let raw = String(chars[start..<index])
                    if !raw.isEmpty { node.children.append(.text(raw)) }
                    skipPast(">")
                    continue
                }
                stack.append(node)
                continue
            }
            appendText("<")
            index += 1
        }
        return root
    }

    /// Whether `opened` implies closing the current top element of this name.
    private static func closes(top: String, opened: String) -> Bool {
        switch opened {
        case "li": return top == "li"
        case "dt", "dd": return top == "dt" || top == "dd"
        case "option": return top == "option"
        case "td", "th": return top == "td" || top == "th"
        case "tr": return top == "tr" || top == "td" || top == "th"
        case "p": return top == "p"
        case "div", "ul", "ol", "table", "section", "article", "header", "footer", "nav", "form", "blockquote", "pre",
            "h1", "h2",
            "h3", "h4", "h5", "h6":
            return top == "p"
        default:
            return false
        }
    }
}

extension Character {
    var isHTMLSpace: Bool {
        self == " " || self == "\t" || self == "\n" || self == "\r" || self == "\u{0C}"
    }

    var isHTMLNameCharacter: Bool {
        isLetter || isNumber || self == "-" || self == "_" || self == ":" || self == "."
    }
}

extension String {
    func replacingAll(_ target: String, with replacement: String) -> String {
        guard contains(target) else { return self }
        return components(separatedBy: target).joined(separator: replacement)
    }
}
