/// Ordered, case-insensitive HTTP header collection.
///
/// - Field names keep their original casing for display but compare case-insensitively (RFC 9110 §5.1).
/// - Repeated field names are preserved (for example `Set-Cookie`).
/// - Values are validated before insertion: control characters and, by default, non-ASCII bytes are
///   rejected, because a single malformed header coming from a remote config must never break a request.
/// - Equality ignores insertion order.
public struct HTTPHeaders: Sendable, Hashable, Codable {
    /// A field name.
    ///
    /// Equality and hashing ignore case; ``rawValue`` keeps the original casing.
    public struct Name: Hashable, Sendable, Codable, CustomStringConvertible, ExpressibleByStringLiteral {
        public var rawValue: String

        public init(_ rawValue: String) {
            self.rawValue = rawValue
        }

        public init(stringLiteral value: String) {
            rawValue = value
        }

        public var description: String {
            rawValue
        }

        var normalized: String {
            rawValue.lowercased()
        }

        /// RFC 9110 field-name token: letters, digits and `!#$%&'*+-.^_`|~`.
        public var isValid: Bool {
            !rawValue.isEmpty && rawValue.unicodeScalars.allSatisfy(Self.isValidTokenScalar)
        }

        private static func isValidTokenScalar(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar {
            case "a"..."z", "A"..."Z", "0"..."9": true
            case "!", "#", "$", "%", "&", "'", "*", "+", "-", ".", "^", "_", "`", "|", "~": true
            default: false
            }
        }

        public static func == (lhs: Name, rhs: Name) -> Bool {
            lhs.normalized == rhs.normalized
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(normalized)
        }

        public init(from decoder: Decoder) throws {
            rawValue = try decoder.singleValueContainer().decode(String.self)
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(rawValue)
        }
    }

    /// How values from a remote source are combined with the values already present.
    public enum MergePolicy: Sendable {
        /// Only names that are absent are added; existing values win.
        case fillMissingKeys
        /// Every name from the other collection replaces the existing values.
        case overrideExisting
    }

    /// Which byte ranges a field value may contain.
    public enum ValuePolicy: Sendable {
        /// Printable ASCII plus horizontal tab. The safe default for config-driven headers.
        case asciiOnly
        /// Also accepts non-ASCII characters (some sources send them in `Referer` or `Cookie`).
        case allowNonASCII
    }

    private var values: [Name: [String]] = [:]
    private var insertionOrder: [Name] = []

    public init() {}

    /// Builds from `(name, value)` pairs, dropping every pair whose name or value is invalid.
    public init<S>(sanitizing pairs: S, policy: ValuePolicy = .asciiOnly)
    where S: Sequence, S.Element == (Name, String) {
        self.init()
        for (name, value) in pairs {
            add(value, for: name, policy: policy)
        }
    }

    /// Number of field lines (a repeated name counts once per value).
    public var count: Int {
        values.values.reduce(0) { $0 + $1.count }
    }

    /// Number of distinct names, in insertion order.
    public var names: [Name] {
        insertionOrder
    }

    public var isEmpty: Bool {
        insertionOrder.isEmpty
    }

    /// First value for `name`, if any.
    public subscript(name: Name) -> String? {
        values[name]?.first
    }

    public func values(for name: Name) -> [String] {
        values[name] ?? []
    }

    public func contains(_ name: Name) -> Bool {
        values[name] != nil
    }

    /// Replaces all values of `name`.
    ///
    /// Returns `false` (and changes nothing) if the name or value is invalid.
    @discardableResult
    public mutating func set(_ value: String, for name: Name, policy: ValuePolicy = .asciiOnly) -> Bool {
        guard Self.isValid(name: name, value: value, policy: policy) else { return false }
        if values[name] == nil {
            insertionOrder.append(name)
        }
        values[name] = [value]
        return true
    }

    /// Appends a value for `name`, preserving repeats.
    ///
    /// Returns `false` (and changes nothing) if invalid.
    @discardableResult
    public mutating func add(_ value: String, for name: Name, policy: ValuePolicy = .asciiOnly) -> Bool {
        guard Self.isValid(name: name, value: value, policy: policy) else { return false }
        if values[name] == nil {
            insertionOrder.append(name)
            values[name] = [value]
        } else {
            values[name]?.append(value)
        }
        return true
    }

    /// Removes every value of `name` and returns them (empty if the name was absent).
    @discardableResult
    public mutating func remove(_ name: Name) -> [String] {
        guard let removed = values.removeValue(forKey: name) else { return [] }
        insertionOrder.removeAll { $0 == name }
        return removed
    }

    public mutating func removeAll() {
        values.removeAll()
        insertionOrder.removeAll()
    }

    /// Merges `other` into `self` according to `policy`; invalid entries in `other` are skipped.
    public mutating func merge(
        _ other: HTTPHeaders, policy mergePolicy: MergePolicy, valuePolicy: ValuePolicy = .asciiOnly
    ) {
        for name in other.insertionOrder {
            guard let incoming = other.values[name] else { continue }
            switch mergePolicy {
            case .fillMissingKeys:
                guard values[name] == nil else { continue }
                for value in incoming {
                    add(value, for: name, policy: valuePolicy)
                }
            case .overrideExisting:
                // Invalid incoming values never replace the valid ones already held.
                let valid = incoming.filter { Self.isValid(name: name, value: $0, policy: valuePolicy) }
                guard !valid.isEmpty else { continue }
                if values[name] == nil {
                    insertionOrder.append(name)
                }
                values[name] = valid
            }
        }
    }

    /// First value of each name keyed by the original casing, the shape URLSession and AVPlayer expect.
    public var asDictionary: [String: String] {
        var result: [String: String] = [:]
        for name in insertionOrder {
            if let first = values[name]?.first {
                result[name.rawValue] = first
            }
        }
        return result
    }

    public static func isValid(name: Name, value: String, policy: ValuePolicy) -> Bool {
        guard name.isValid else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            switch scalar {
            case "\t": true
            case Unicode.Scalar(0x20)!...Unicode.Scalar(0x7E)!: true
            case Unicode.Scalar(0x80)...: policy == .allowNonASCII
            default: false
            }
        }
    }

    // Equality and hashing ignore insertion order so two collections built in different orders compare equal.
    public static func == (lhs: HTTPHeaders, rhs: HTTPHeaders) -> Bool {
        lhs.values == rhs.values
    }

    public func hash(into hasher: inout Hasher) {
        for name in values.keys.sorted(by: { $0.normalized < $1.normalized }) {
            hasher.combine(name)
            hasher.combine(values[name])
        }
    }
}

// MARK: - Well-known field names

extension HTTPHeaders.Name {
    public static let userAgent = HTTPHeaders.Name("User-Agent")
    public static let referer = HTTPHeaders.Name("Referer")
    public static let origin = HTTPHeaders.Name("Origin")
    public static let cookie = HTTPHeaders.Name("Cookie")
    public static let accept = HTTPHeaders.Name("Accept")
    public static let range = HTTPHeaders.Name("Range")
    public static let authorization = HTTPHeaders.Name("Authorization")
}

// MARK: - Codable (object of string or string-array values, as TVBox `header` fields are written)

extension HTTPHeaders {
    private struct AnyCodingKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }

        init(_ stringValue: String) {
            self.stringValue = stringValue
        }

        init?(stringValue: String) {
            self.init(stringValue)
        }

        init?(intValue: Int) {
            nil
        }
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let container = try decoder.container(keyedBy: AnyCodingKey.self)
        for key in container.allKeys {
            let name = Name(key.stringValue)
            if let single = try? container.decode(String.self, forKey: key) {
                values[name] = [single]
            } else if let many = try? container.decode([String].self, forKey: key) {
                values[name] = many
            } else {
                // Numbers, booleans and nested objects are not valid header values; drop the pair.
                continue
            }
            insertionOrder.append(name)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AnyCodingKey.self)
        for name in insertionOrder {
            guard let list = values[name] else { continue }
            let key = AnyCodingKey(name.rawValue)
            if list.count == 1 {
                try container.encode(list[0], forKey: key)
            } else {
                try container.encode(list, forKey: key)
            }
        }
    }
}
