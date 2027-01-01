import Foundation

/// How a selector step attaches to the previous one.
enum SelectorCombinator {
    case descendant
    case child
}

/// An index filter at the end of a selector step.
enum SelectorPseudo {
    case equal(Int)
    case first
    case last
    case lessThan(Int)
    case greaterThan(Int)
}

/// One compound selector (tag, id, classes, attributes and index pseudos) plus its combinator.
struct SelectorStep {
    var combinator: SelectorCombinator = .descendant
    var tag: String?
    var id: String?
    var classes: [String] = []
    var attributes: [(name: String, value: String?)] = []
    var pseudos: [SelectorPseudo] = []
}

/// A parsed selector: one step per compound selector.
struct HTMLSelector {
    var steps: [SelectorStep]

    static func parse(_ text: String) -> HTMLSelector? {
        var steps: [SelectorStep] = []
        var pendingCombinator: SelectorCombinator = .descendant
        var token = ""
        var depth = 0
        let chars = Array(text)

        func flush() {
            let trimmed = String(token).trimmingCharacters(in: .whitespacesAndNewlines)
            token = ""
            guard !trimmed.isEmpty,
                let step = parseCompound(trimmed, combinator: steps.isEmpty ? .descendant : pendingCombinator)
            else { return }
            steps.append(step)
            pendingCombinator = .descendant
        }

        for character in chars {
            if character == "[" || character == "(" {
                depth += 1
                token.append(character)
            } else if character == "]" || character == ")" {
                depth = max(0, depth - 1)
                token.append(character)
            } else if depth == 0, character.isHTMLSpace || character == ">" {
                flush()
                if character == ">" { pendingCombinator = .child }
            } else {
                token.append(character)
            }
        }
        flush()
        guard !steps.isEmpty else { return nil }
        return HTMLSelector(steps: steps)
    }

    private static func parseCompound(_ text: String, combinator: SelectorCombinator) -> SelectorStep? {
        var step = SelectorStep(combinator: combinator)
        let chars = Array(text)
        var index = 0
        step.tag = readTag(chars, &index)
        while index < chars.count {
            switch chars[index] {
            case ".":
                index += 1
                let name = readName(chars, &index, until: isDelimiter)
                if !name.isEmpty { step.classes.append(name) }
            case "#":
                index += 1
                let name = readName(chars, &index, until: isDelimiter)
                if !name.isEmpty { step.id = name }
            case "[":
                step.attributes.append(readAttribute(chars, &index))
            case ":":
                if let pseudo = readPseudo(chars, &index) { step.pseudos.append(pseudo) }
            default:
                index += 1
            }
        }
        return step
    }

    private static func isDelimiter(_ character: Character) -> Bool {
        character == "." || character == "#" || character == "[" || character == ":"
    }

    private static func readTag(_ chars: [Character], _ index: inout Int) -> String? {
        guard let first = chars.first, !isDelimiter(first) else { return nil }
        var tag = ""
        while index < chars.count, !isDelimiter(chars[index]) {
            tag.append(chars[index])
            index += 1
        }
        let lowered = tag.lowercased()
        return lowered == "*" ? nil : lowered
    }

    private static func readAttribute(_ chars: [Character], _ index: inout Int) -> (name: String, value: String?) {
        index += 1
        var body = ""
        while index < chars.count, chars[index] != "]" {
            body.append(chars[index])
            index += 1
        }
        if index < chars.count { index += 1 }
        return parseAttribute(body)
    }

    private static func readPseudo(_ chars: [Character], _ index: inout Int) -> SelectorPseudo? {
        index += 1
        let name = readName(chars, &index) { $0 == "(" || isDelimiter($0) }
        var argument = ""
        if index < chars.count, chars[index] == "(" {
            index += 1
            while index < chars.count, chars[index] != ")" {
                argument.append(chars[index])
                index += 1
            }
            if index < chars.count { index += 1 }
        }
        return parsePseudo(name.lowercased(), argument: argument)
    }

    private static func readName(_ chars: [Character], _ index: inout Int, until stop: (Character) -> Bool) -> String {
        var name = ""
        while index < chars.count, !stop(chars[index]) {
            name.append(chars[index])
            index += 1
        }
        return name
    }

    private static func parseAttribute(_ body: String) -> (name: String, value: String?) {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let equals = trimmed.firstIndex(of: "=") else { return (trimmed.lowercased(), nil) }
        let name = String(trimmed[..<equals]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var value = String(trimmed[trimmed.index(after: equals)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            value = String(value.dropFirst().dropLast())
        } else if value.count >= 2, value.hasPrefix("'"), value.hasSuffix("'") {
            value = String(value.dropFirst().dropLast())
        }
        return (name, value)
    }

    private static func parsePseudo(_ name: String, argument: String) -> SelectorPseudo? {
        let number = Int(argument.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        switch name {
        case "eq": return .equal(number)
        case "first": return .first
        case "last": return .last
        case "lt": return .lessThan(number)
        case "gt": return .greaterThan(number)
        default: return nil
        }
    }

    static func select(_ root: HTMLNode, _ selector: HTMLSelector) -> [HTMLNode] {
        var current: [HTMLNode] = [root]
        for (index, step) in selector.steps.enumerated() {
            var candidates: [HTMLNode] = []
            if index == 0 {
                candidates = root.descendants()
            } else {
                var seen = Set<ObjectIdentifier>()
                for node in current {
                    let next = step.combinator == .child ? childElements(of: node) : node.descendants()
                    for candidate in next where seen.insert(ObjectIdentifier(candidate)).inserted {
                        candidates.append(candidate)
                    }
                }
            }
            var matched = candidates.filter { matches(step, $0) }
            for pseudo in step.pseudos {
                matched = apply(pseudo, to: matched)
            }
            guard !matched.isEmpty else { return [] }
            current = matched
        }
        return current
    }

    private static func childElements(of node: HTMLNode) -> [HTMLNode] {
        node.children.compactMap { child in
            if case .element(let element) = child { return element }
            return nil
        }
    }

    private static func matches(_ step: SelectorStep, _ node: HTMLNode) -> Bool {
        if let tag = step.tag, node.name != tag { return false }
        if let id = step.id, node.identifier != id { return false }
        if !step.classes.isEmpty {
            let classes = node.classNames
            guard step.classes.allSatisfy({ classes.contains($0) }) else { return false }
        }
        for attribute in step.attributes {
            guard let value = node.attribute(attribute.name) else { return false }
            if let expected = attribute.value, value != expected { return false }
        }
        return true
    }

    private static func apply(_ pseudo: SelectorPseudo, to nodes: [HTMLNode]) -> [HTMLNode] {
        switch pseudo {
        case .equal(let index):
            let position = index < 0 ? nodes.count + index : index
            return nodes.indices.contains(position) ? [nodes[position]] : []
        case .first:
            return nodes.first.map { [$0] } ?? []
        case .last:
            return nodes.last.map { [$0] } ?? []
        case .lessThan(let bound):
            return Array(nodes.prefix(max(0, bound)))
        case .greaterThan(let bound):
            return Array(nodes.dropFirst(max(0, bound + 1)))
        }
    }
}

/// The HTML helpers CatVod's JavaScript engines expose as `pdfh`, `pdfa` and `pd`.
///
/// The rule syntax is the one the ecosystem's scripts are written in: a chain of CSS-like steps
/// separated by spaces, each optionally narrowed with `:eq`-style index pseudos, followed for
/// extraction by `&&` and either an attribute name, `Text` or `Html` (`a.item&&href`).
public enum CatVodHTML {
    /// First match of `rule` in `html`, read according to the `&&` option (`pd` / `pdfh` in JS).
    public static func parseDomForUrl(html: String, rule: String, addURL: String) -> String {
        let document = HTMLParser.parse(html)
        if rule == "body&&Text" || rule == "Text" { return collapse(document.textContent) }
        if rule == "body&&Html" || rule == "Html" { return document.innerHTML }
        let parts = splitRule(rule)
        guard let selector = HTMLSelector.parse(hikerToJQ(parts.rule, first: true)) else { return "" }
        let nodes = HTMLSelector.select(document, selector)
        guard !nodes.isEmpty else { return "" }
        return extract(from: nodes, option: parts.option, addURL: addURL)
    }

    /// Every match of `rule` in `html`, each as its own outer HTML (`pdfa` in JS).
    public static func parseDomForArray(html: String, rule: String) -> [String] {
        let document = HTMLParser.parse(html)
        guard let selector = HTMLSelector.parse(hikerToJQ(rule, first: false)) else { return [] }
        return HTMLSelector.select(document, selector).map(\.outerHTML)
    }

    /// Resolves `child` against `parent` the way a browser would.
    public static func joinUrl(parent: String, child: String) -> String {
        guard !parent.isEmpty else { return child }
        if let base = URL(string: parent), let resolved = URL(string: child, relativeTo: base) {
            return resolved.absoluteString
        }
        return child
    }

    private static let urlAttributeSuffixes = ["url", "src", "href", "-original", "-src", "-play", "-url", "style"]
    private static let specialSchemes = ["ftp:", "magnet:", "thunder:", "ws:"]

    private static func splitRule(_ rule: String) -> (rule: String, option: String) {
        guard let separator = rule.range(of: "&&", options: .backwards) else { return (rule, "") }
        return (String(rule[..<separator.lowerBound]), String(rule[separator.upperBound...]))
    }

    private static func extract(from nodes: [HTMLNode], option: String, addURL: String) -> String {
        if option.isEmpty { return nodes.map(\.outerHTML).joined() }
        if option == "Text" {
            return nodes.map { collapse($0.textContent) }.filter { !$0.isEmpty }.joined(separator: " ")
        }
        if option == "Html" { return nodes.map(\.innerHTML).joined() }
        return attributeValue(of: nodes[0], option: option, addURL: addURL)
    }

    private static func attributeValue(of node: HTMLNode, option: String, addURL: String) -> String {
        var value = node.attribute(option) ?? ""
        if option.lowercased().contains("style"), value.contains("url(") {
            value = extractStyleURL(value) ?? value
        }
        guard !value.isEmpty, !addURL.isEmpty else { return value }
        let lowered = option.lowercased()
        let isAddress = urlAttributeSuffixes.contains { lowered.hasSuffix($0) }
        let isSpecial = specialSchemes.contains { value.lowercased().hasPrefix($0) }
        guard isAddress, !isSpecial else { return value }
        if let scheme = value.range(of: "http", options: .caseInsensitive) {
            return String(value[scheme.lowerBound...])
        }
        return joinUrl(parent: addURL, child: value)
    }

    /// Mirrors the reference engines: earlier steps pick the first match, later ones all matches.
    private static func hikerToJQ(_ rule: String, first: Bool) -> String {
        if rule.contains("&&") {
            let segments = rule.components(separatedBy: "&&")
            var output: [String] = []
            for (index, segment) in segments.enumerated() {
                if hasIndexPseudo(lastToken(of: segment)) {
                    output.append(segment)
                } else if !first, index >= segments.count - 1 {
                    output.append(segment)
                } else {
                    output.append(segment + ":eq(0)")
                }
            }
            return output.joined(separator: " ")
        }
        if hasIndexPseudo(lastToken(of: rule)) { return rule }
        return first ? rule + ":eq(0)" : rule
    }

    private static func lastToken(of text: String) -> String {
        text.split(whereSeparator: \.isHTMLSpace).last.map(String.init) ?? text
    }

    private static func hasIndexPseudo(_ token: String) -> Bool {
        if [":eq", ":lt", ":gt", ":first", ":last"].contains(where: token.contains) { return true }
        return token == "body" || token.hasPrefix("#")
    }

    /// The `url(...)` inside an inline `style` attribute, unquoted.
    private static func extractStyleURL(_ style: String) -> String? {
        guard let start = style.range(of: "url(") else { return nil }
        let rest = style[start.upperBound...]
        guard let end = rest.firstIndex(of: ")") else { return nil }
        var value = String(rest[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            value = String(value.dropFirst().dropLast())
        } else if value.count >= 2, value.hasPrefix("'"), value.hasSuffix("'") {
            value = String(value.dropFirst().dropLast())
        }
        return value
    }

    private static func collapse(_ text: String) -> String {
        text.split(whereSeparator: \.isHTMLSpace).joined(separator: " ")
    }
}
