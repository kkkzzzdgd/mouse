import Foundation

/// A parsed selector: one step per compound selector, each with the combinator that links it to
/// the previous step.
struct HTMLSelector {
    struct Step {
        enum Combinator {
            case descendant
            case child
        }

        enum Pseudo {
            case eq(Int)
            case first
            case last
            case lt(Int)
            case gt(Int)
        }

        var combinator: Combinator = .descendant
        var tag: String?
        var id: String?
        var classes: [String] = []
        var attributes: [(name: String, value: String?)] = []
        var pseudos: [Pseudo] = []
    }

    var steps: [Step]

    static func parse(_ text: String) -> HTMLSelector? {
        var steps: [Step] = []
        var pendingCombinator: Step.Combinator = .descendant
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

    private static func parseCompound(_ text: String, combinator: Step.Combinator) -> Step? {
        var step = Step(combinator: combinator)
        let chars = Array(text)
        let count = chars.count
        var index = 0

        func isDelimiter(_ character: Character) -> Bool {
            character == "." || character == "#" || character == "[" || character == ":"
        }

        if let first = chars.first, !isDelimiter(first) {
            var tag = ""
            while index < count, !isDelimiter(chars[index]) {
                tag.append(chars[index])
                index += 1
            }
            let lowered = tag.lowercased()
            step.tag = lowered == "*" ? nil : lowered
        }

        while index < count {
            switch chars[index] {
            case ".":
                index += 1
                var name = ""
                while index < count, !isDelimiter(chars[index]) {
                    name.append(chars[index])
                    index += 1
                }
                if !name.isEmpty { step.classes.append(name) }
            case "#":
                index += 1
                var name = ""
                while index < count, !isDelimiter(chars[index]) {
                    name.append(chars[index])
                    index += 1
                }
                if !name.isEmpty { step.id = name }
            case "[":
                index += 1
                var body = ""
                while index < count, chars[index] != "]" {
                    body.append(chars[index])
                    index += 1
                }
                if index < count { index += 1 }
                step.attributes.append(parseAttribute(body))
            case ":":
                index += 1
                var name = ""
                while index < count, chars[index] != "(", !isDelimiter(chars[index]) {
                    name.append(chars[index])
                    index += 1
                }
                var argument = ""
                if index < count, chars[index] == "(" {
                    index += 1
                    while index < count, chars[index] != ")" {
                        argument.append(chars[index])
                        index += 1
                    }
                    if index < count { index += 1 }
                }
                if let pseudo = parsePseudo(name.lowercased(), argument: argument) { step.pseudos.append(pseudo) }
            default:
                index += 1
            }
        }
        return step
    }

    private static func parseAttribute(_ body: String) -> (name: String, value: String?) {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if let equals = trimmed.firstIndex(of: "=") {
            let name = String(trimmed[..<equals]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var value = String(trimmed[trimmed.index(after: equals)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast())
            } else if value.count >= 2, value.hasPrefix("'"), value.hasSuffix("'") {
                value = String(value.dropFirst().dropLast())
            }
            return (name, value)
        }
        return (trimmed.lowercased(), nil)
    }

    private static func parsePseudo(_ name: String, argument: String) -> Step.Pseudo? {
        switch name {
        case "eq": return .eq(Int(argument.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0)
        case "first": return .first
        case "last": return .last
        case "lt": return .lt(Int(argument.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0)
        case "gt": return .gt(Int(argument.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0)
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
                    let next: [HTMLNode]
                    if step.combinator == .child {
                        next = node.children.compactMap { child in
                            if case .element(let element) = child { return element }
                            return nil
                        }
                    } else {
                        next = node.descendants()
                    }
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

    private static func matches(_ step: Step, _ node: HTMLNode) -> Bool {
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

    private static func apply(_ pseudo: Step.Pseudo, to nodes: [HTMLNode]) -> [HTMLNode] {
        switch pseudo {
        case .eq(let index):
            let position = index < 0 ? nodes.count + index : index
            return nodes.indices.contains(position) ? [nodes[position]] : []
        case .first:
            return nodes.first.map { [$0] } ?? []
        case .last:
            return nodes.last.map { [$0] } ?? []
        case .lt(let bound):
            return Array(nodes.prefix(max(0, bound)))
        case .gt(let bound):
            return Array(nodes.dropFirst(max(0, bound + 1)))
        }
    }
}

/// The HTML helpers CatVod's JavaScript engines expose as `pdfh`, `pdfa` and `pd`.
///
/// The rule syntax is the one the ecosystem's scripts are written in: a chain of CSS-like steps
/// separated by spaces, each optionally narrowed with `':eq'`-style index pseudos, followed for
/// extraction by `&&` and either an attribute name, `Text` or `Html` (`a.item&&href`).
public enum CatVodHTML {
    /// First match of `rule` in `html`, read according to the `&&` option (`pd` in the JS API).
    public static func parseDomForUrl(html: String, rule: String, addURL: String) -> String {
        let document = HTMLParser.parse(html)
        if rule == "body&&Text" || rule == "Text" { return collapse(document.textContent) }
        if rule == "body&&Html" || rule == "Html" { return document.innerHTML }

        var option = ""
        var currentRule = rule
        if let separator = rule.range(of: "&&", options: .backwards) {
            option = String(rule[separator.upperBound...])
            currentRule = String(rule[..<separator.lowerBound])
        }
        currentRule = hikerToJQ(currentRule, first: true)
        guard let selector = HTMLSelector.parse(currentRule) else { return "" }
        let nodes = HTMLSelector.select(document, selector)
        guard !nodes.isEmpty else { return "" }

        if option.isEmpty { return nodes.map(\.outerHTML).joined() }
        if option == "Text" {
            return nodes.map { collapse($0.textContent) }.filter { !$0.isEmpty }.joined(separator: " ")
        }
        if option == "Html" { return nodes.map(\.innerHTML).joined() }

        var value = nodes[0].attribute(option) ?? ""
        if option.lowercased().contains("style"), value.contains("url(") {
            value = extractStyleURL(value) ?? value
        }
        if !value.isEmpty, !addURL.isEmpty {
            let lowered = option.lowercased()
            let isAddress = Self.urlAttributeSuffixes.contains { lowered.hasSuffix($0) }
            let isSpecial = Self.specialSchemes.contains { value.lowercased().hasPrefix($0) }
            if isAddress, !isSpecial {
                if let scheme = value.range(of: "http", options: .caseInsensitive) {
                    value = String(value[scheme.lowerBound...])
                } else {
                    value = joinUrl(parent: addURL, child: value)
                }
            }
        }
        return value
    }

    /// Every match of `rule` in `html`, each as its own outer HTML (`pdfa` in the JS API).
    public static func parseDomForArray(html: String, rule: String) -> [String] {
        let document = HTMLParser.parse(html)
        let currentRule = hikerToJQ(rule, first: false)
        guard let selector = HTMLSelector.parse(currentRule) else { return [] }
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
