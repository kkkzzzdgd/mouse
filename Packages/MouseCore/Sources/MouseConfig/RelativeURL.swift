import MouseModels

/// The pieces of a URI reference, split on ASCII delimiters without percent-decoding.
///
/// Splitting never fails: whatever is not a recognised component is path. This keeps addresses
/// with spaces or non-ASCII characters intact instead of rejecting them the way `URL` would.
public struct URIReference: Sendable, Hashable {
    /// Lower-cased scheme, when the reference has one.
    public var scheme: String?
    /// `user@host:port` when the reference has `//`.
    public var authority: String?
    public var path: String
    /// Present (possibly empty) when the reference has a `?`.
    public var query: String?
    public var fragment: String?

    public init(
        scheme: String? = nil, authority: String? = nil, path: String = "", query: String? = nil,
        fragment: String? = nil
    ) {
        self.scheme = scheme
        self.authority = authority
        self.path = path
        self.query = query
        self.fragment = fragment
    }

    public init(_ text: String) {
        var rest = Substring(text)
        var scheme: String?
        if let colon = rest.firstIndex(of: ":"), Self.isScheme(rest[..<colon]) {
            scheme = rest[..<colon].lowercased()
            rest = rest[rest.index(after: colon)...]
        }
        var authority: String?
        if rest.hasPrefix("//") {
            rest = rest.dropFirst(2)
            let end = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? rest.endIndex
            authority = String(rest[..<end])
            rest = rest[end...]
        }
        var query: String?
        var fragment: String?
        if let hash = rest.firstIndex(of: "#") {
            fragment = String(rest[rest.index(after: hash)...])
            rest = rest[..<hash]
        }
        if let mark = rest.firstIndex(of: "?") {
            query = String(rest[rest.index(after: mark)...])
            rest = rest[..<mark]
        }
        self.init(scheme: scheme, authority: authority, path: String(rest), query: query, fragment: fragment)
    }

    /// The reference put back together.
    public var stringValue: String {
        var text = scheme.map { $0 + ":" } ?? ""
        if let authority { text += "//" + authority }
        text += path
        if let query { text += "?" + query }
        if let fragment { text += "#" + fragment }
        return text
    }

    /// Host without userinfo, port and brackets, lower-cased; `nil` when there is no authority.
    public var host: String? {
        guard var authority else { return nil }
        if let atIndex = authority.lastIndex(of: "@") {
            authority = String(authority[authority.index(after: atIndex)...])
        }
        if authority.hasPrefix("["), let close = authority.firstIndex(of: "]") {
            return String(authority[authority.index(after: authority.startIndex)..<close]).lowercased()
        }
        if let colon = authority.lastIndex(of: ":") { authority = String(authority[..<colon]) }
        return authority.isEmpty ? nil : authority.lowercased()
    }

    /// Whether the reference names a scheme and is therefore absolute.
    public var isAbsolute: Bool {
        scheme != nil
    }

    private static func isScheme<S: StringProtocol>(_ text: S) -> Bool {
        guard let first = text.first, first.isASCII, first.isLetter else { return false }
        return text.allSatisfy { character in
            character.isASCII
                && (character.isLetter || character.isNumber || character == "+" || character == "-"
                    || character == ".")
        }
    }
}

/// RFC 3986 reference resolution.
public enum RelativeURL {
    /// Resolves `reference` against `base`.
    ///
    /// `base` must be absolute for a relative reference to resolve; a reference that is already
    /// absolute comes back unchanged, so callers can hand either kind in.
    public static func resolve(_ reference: URIReference, against base: URIReference) -> URIReference {
        if reference.isAbsolute {
            var absolute = reference
            absolute.path = removingDotSegments(absolute.path)
            return absolute
        }
        var target = URIReference(scheme: base.scheme, path: "", query: nil, fragment: reference.fragment)
        if reference.authority != nil {
            target.authority = reference.authority
            target.path = removingDotSegments(reference.path)
            target.query = reference.query
        } else {
            if reference.path.isEmpty {
                target.path = base.path
                target.query = reference.query ?? base.query
            } else {
                if reference.path.hasPrefix("/") {
                    target.path = removingDotSegments(reference.path)
                } else {
                    target.path = removingDotSegments(
                        merge(basePath: base.path, authority: base.authority, referencePath: reference.path))
                }
                target.query = reference.query
            }
            target.authority = base.authority
        }
        return target
    }

    /// RFC 3986 §5.2.3.
    private static func merge(basePath: String, authority: String?, referencePath: String) -> String {
        if authority != nil, basePath.isEmpty { return "/" + referencePath }
        guard let slash = basePath.lastIndex(of: "/") else { return referencePath }
        return String(basePath[...slash]) + referencePath
    }

    /// RFC 3986 §5.2.4.
    static func removingDotSegments(_ path: String) -> String {
        let slashDot: [Character] = ["/", "."]
        let slashDotDot: [Character] = ["/", ".", "."]
        let dot: [Character] = ["."]
        let dotDot: [Character] = [".", "."]
        var input = ArraySlice(Array(path))
        var output: [Character] = []
        func removeLastSegment() {
            if let slash = output.lastIndex(of: "/") {
                output.removeSubrange(slash...)
            } else {
                output.removeAll()
            }
        }
        while !input.isEmpty {
            if input.starts(with: [".", ".", "/"]) {
                input.removeFirst(3)
            } else if input.starts(with: [".", "/"]) {
                input.removeFirst(2)
            } else if input.starts(with: ["/", ".", "/"]) {
                input.removeFirst(2)
            } else if Array(input) == slashDot {
                input = ["/"]
            } else if input.starts(with: ["/", ".", ".", "/"]) {
                input.removeFirst(3)
                removeLastSegment()
            } else if Array(input) == slashDotDot {
                input = ["/"]
                removeLastSegment()
            } else if Array(input) == dot || Array(input) == dotDot {
                input = []
            } else {
                // Move the first segment, including a leading `/` but not the following one.
                let start = input.startIndex
                let searchFrom = input[start] == "/" ? input.index(after: start) : start
                let end = input[searchFrom...].firstIndex(of: "/") ?? input.endIndex
                output.append(contentsOf: input[..<end])
                input = input[end...]
            }
        }
        return String(output)
    }
}

/// How eagerly a value taken from a config is treated as a relative address.
public enum RelativeURLPolicy: Sendable, Hashable {
    /// Only references that are relative by syntax (`./`, `../`, `//`) are resolved.
    case explicitOnly
    /// Bare paths that contain `/` and no `:` are resolved too, for fields that are certainly addresses.
    case path
    /// Any value without a scheme is resolved, including a bare file name (icons, logos).
    case address
}

/// Where a subscription was loaded from; the addresses inside it are relative to it.
public struct ConfigBase: Sendable, Hashable {
    /// Final address of the document, after redirects; `file://…` for local files.
    public var url: String?
    /// The `http://host:port/file/` prefix a clan server serves local files under, when the
    /// subscription itself came from one; `clan://localhost/` references map onto it.
    public var clanBase: String?

    public init(url: String?, clanBase: String? = nil) {
        self.url = url
        self.clanBase = clanBase
    }

    /// Uses `url`, deriving ``clanBase`` when it was served by a clan server.
    public init(url: String?) {
        var clanBase: String?
        if let url, let range = url.range(of: "/file/") {
            clanBase = String(url[..<range.upperBound])
        }
        self.init(url: url, clanBase: clanBase)
    }

    /// Resolves a value from the document against this base, following `policy`.
    ///
    /// `nil` only for `nil` input; anything that is not a relative address comes back unchanged.
    public func resolve(_ value: String?, policy: RelativeURLPolicy = .explicitOnly) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingWhitespace
        guard !trimmed.isEmpty, let url else { return value }
        if let clanBase {
            if trimmed.hasPrefix("clan://localhost/") { return clanBase + trimmed.dropFirst("clan://localhost/".count) }
            if trimmed.hasPrefix("file://") { return clanBase + trimmed.dropFirst("file://".count) }
        }
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") { return value }
        let reference = URIReference(trimmed)
        let base = URIReference(url)
        if reference.isAbsolute { return value }
        if reference.authority != nil {
            return (base.scheme ?? "https") + ":" + trimmed
        }
        let isExplicit = trimmed.hasPrefix("./") || trimmed.hasPrefix("../")
        let isBarePath =
            policy != .explicitOnly && !trimmed.contains(":") && (policy == .address || trimmed.contains("/"))
        guard isExplicit || isBarePath, base.isAbsolute else { return value }
        return RelativeURL.resolve(reference, against: base).stringValue
    }
}
