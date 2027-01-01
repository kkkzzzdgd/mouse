/// A parsed XML element.
public struct XMLNode: Sendable, Hashable {
    /// Lower-cased tag name.
    public var name: String
    /// Attributes, with lower-cased names and decoded values.
    public var attributes: [String: String]
    /// The element's own text: entities decoded, surrounding whitespace removed.
    ///
    /// Text of children is not included.
    public var text: String
    public var children: [XMLNode]

    public init(name: String, attributes: [String: String] = [:], text: String = "", children: [XMLNode] = []) {
        self.name = name
        self.attributes = attributes
        self.text = text
        self.children = children
    }

    public func first(named name: String) -> XMLNode? {
        children.first { $0.name == name }
    }

    public func all(named name: String) -> [XMLNode] {
        children.filter { $0.name == name }
    }

    public func attribute(_ name: String) -> String? {
        attributes[name.lowercased()]
    }

    /// The element's text, or that of its first child when the element itself is empty.
    public func text(of child: String) -> String {
        first(named: child)?.text ?? ""
    }
}

/// A small, forgiving XML reader for the collection-site feeds.
///
/// It handles CDATA sections, the usual entities, comments, declarations and attributes in
/// either quote style, and recovers from the everyday breakage of these feeds: unclosed or
/// mismatched tags, stray `<` in text, and self-closing tags. Nothing is validated.
public enum XMLDocument {
    /// The root element; `nil` when the text holds no element at all.
    public static func parse(_ text: String) -> XMLNode? {
        var parser = Parser(text)
        return parser.parse()
    }

    /// Decodes `&amp; &lt; &gt; &quot; &apos;` and the numeric forms; anything else is kept.
    public static func decodeEntities(_ text: String) -> String {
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

    private struct Parser {
        private let chars: [Character]
        private var index = 0
        private var stack: [XMLNode] = []
        private var roots: [XMLNode] = []
        private var pendingText = ""

        init(_ text: String) {
            chars = Array(text)
        }

        mutating func parse() -> XMLNode? {
            while index < chars.count {
                guard chars[index] == "<" else {
                    let start = index
                    while index < chars.count, chars[index] != "<" { index += 1 }
                    pendingText += XMLDocument.decodeEntities(String(chars[start..<index]))
                    continue
                }
                if matches("<!--") {
                    skipPast("-->")
                } else if matches("<![CDATA[") {
                    index += 9
                    pendingText += collect(until: "]]>")
                } else if matches("<?") {
                    skipPast("?>")
                } else if matches("<!") {
                    skipDeclaration()
                } else if matches("</") {
                    closeTag()
                } else if index + 1 < chars.count, isNameStart(chars[index + 1]) {
                    openTag()
                } else {
                    pendingText += "<"
                    index += 1
                }
            }
            flushText()
            while !stack.isEmpty { pop() }
            return switch roots.count {
            case 0: nil
            case 1: roots[0]
            default: XMLNode(name: "#document", children: roots)
            }
        }

        private func matches(_ literal: String) -> Bool {
            chars[index...].starts(with: Array(literal))
        }

        /// Consumes up to and including `marker`, or to the end of input.
        private mutating func skipPast(_ marker: String) {
            _ = collect(until: marker)
        }

        /// Consumes up to and including `marker` and returns what came before it.
        private mutating func collect(until marker: String) -> String {
            let wanted = Array(marker)
            let start = index
            while index < chars.count {
                if chars[index...].starts(with: wanted) {
                    let content = String(chars[start..<index])
                    index += wanted.count
                    return content
                }
                index += 1
            }
            return String(chars[start...])
        }

        /// `<!DOCTYPE …>`, with an internal subset in brackets.
        private mutating func skipDeclaration() {
            var depth = 0
            index += 2
            while index < chars.count {
                let character = chars[index]
                index += 1
                if character == "[" {
                    depth += 1
                } else if character == "]" {
                    depth -= 1
                } else if character == ">", depth <= 0 {
                    return
                }
            }
        }

        private mutating func openTag() {
            index += 1
            let nameStart = index
            while index < chars.count, isNameChar(chars[index]) { index += 1 }
            let name = String(chars[nameStart..<index]).lowercased()
            var attributes: [String: String] = [:]
            var selfClosing = false
            while index < chars.count {
                skipWhitespace()
                guard index < chars.count else { break }
                if chars[index] == ">" {
                    index += 1
                    break
                }
                if chars[index] == "/", index + 1 < chars.count, chars[index + 1] == ">" {
                    index += 2
                    selfClosing = true
                    break
                }
                let attributeStart = index
                while index < chars.count, !chars[index].isXMLWhitespace, chars[index] != "=", chars[index] != ">",
                    chars[index] != "/"
                {
                    index += 1
                }
                guard index > attributeStart else {
                    index += 1
                    continue
                }
                let attribute = String(chars[attributeStart..<index]).lowercased()
                skipWhitespace()
                var value = ""
                if index < chars.count, chars[index] == "=" {
                    index += 1
                    skipWhitespace()
                    value = readAttributeValue()
                }
                if !attribute.isEmpty { attributes[attribute] = value }
            }
            flushText()
            let node = XMLNode(name: name, attributes: attributes)
            if selfClosing {
                append(node)
            } else {
                stack.append(node)
            }
        }

        private mutating func readAttributeValue() -> String {
            guard index < chars.count else { return "" }
            if chars[index] == "\"" || chars[index] == "'" {
                let quote = chars[index]
                index += 1
                let start = index
                while index < chars.count, chars[index] != quote { index += 1 }
                let value = String(chars[start..<index])
                if index < chars.count { index += 1 }
                return XMLDocument.decodeEntities(value)
            }
            let start = index
            while index < chars.count, !chars[index].isXMLWhitespace, chars[index] != ">" { index += 1 }
            return XMLDocument.decodeEntities(String(chars[start..<index]))
        }

        private mutating func closeTag() {
            index += 2
            let nameStart = index
            while index < chars.count, chars[index] != ">" { index += 1 }
            let name = String(chars[nameStart..<index]).trimmingWhitespace.lowercased()
            if index < chars.count { index += 1 }
            flushText()
            guard let match = stack.lastIndex(where: { $0.name == name }) else { return }
            while stack.count - 1 > match { pop() }
            pop()
        }

        private mutating func flushText() {
            let text = pendingText.trimmingWhitespace
            pendingText = ""
            if !text.isEmpty, !stack.isEmpty {
                stack[stack.count - 1].text += (stack[stack.count - 1].text.isEmpty ? "" : " ") + text
            }
        }

        private mutating func pop() {
            let node = stack.removeLast()
            append(node)
        }

        private mutating func append(_ node: XMLNode) {
            if stack.isEmpty {
                roots.append(node)
            } else {
                stack[stack.count - 1].children.append(node)
            }
        }

        private mutating func skipWhitespace() {
            while index < chars.count, chars[index].isXMLWhitespace { index += 1 }
        }

        private func isNameStart(_ character: Character) -> Bool {
            character.isLetter || character == "_" || character == ":"
        }

        private func isNameChar(_ character: Character) -> Bool {
            isNameStart(character) || character.isNumber || character == "-" || character == "."
        }
    }
}

extension Character {
    var isXMLWhitespace: Bool {
        self == " " || self == "\t" || self == "\n" || self == "\r"
    }
}
