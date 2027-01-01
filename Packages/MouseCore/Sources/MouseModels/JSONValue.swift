/// A JSON value that tolerates the shapes real config files contain.
///
/// The ecosystem's configs are hand-edited: booleans appear as `1`, `"1"` or `true`, numbers as
/// strings, and optional fields are simply missing. Accessors therefore coerce instead of failing,
/// and subscripts on objects treat a missing key as `null` so call sites can chain without checks.
public enum JSONValue: Sendable, Hashable, Codable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    // MARK: - Accessors

    public var isNull: Bool {
        if case .null = self { true } else { false }
    }

    /// `true` / `false`, `1` / `0`, `"1"` / `"0"`, `"true"` / `"false"` (any case).
    public var boolValue: Bool? {
        switch self {
        case .bool(let value): value
        case .int(let value): value == 1 ? true : value == 0 ? false : nil
        case .double(let value): value == 1 ? true : value == 0 ? false : nil
        case .string(let value):
            switch value.lowercased() {
            case "1", "true", "yes", "on": true
            case "0", "false", "no", "off": false
            default: nil
            }
        case .null, .array, .object: nil
        }
    }

    /// Integers, exactly representable doubles, booleans and numeric strings.
    public var intValue: Int? {
        switch self {
        case .int(let value): value
        case .double(let value): Int(exactly: value)
        case .bool(let value): value ? 1 : 0
        case .string(let value): Int(value) ?? Double(value).flatMap { Int(exactly: $0) }
        case .null, .array, .object: nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .int(let value): Double(value)
        case .double(let value): value
        case .bool(let value): value ? 1 : 0
        case .string(let value): Double(value)
        case .null, .array, .object: nil
        }
    }

    /// Strings as-is; numbers and booleans in their natural textual form.
    ///
    /// `null` and containers give `nil`.
    public var stringValue: String? {
        switch self {
        case .string(let value): value
        case .int(let value): String(value)
        case .double(let value): Int(exactly: value).map(String.init) ?? String(value)
        case .bool(let value): value ? "true" : "false"
        case .null, .array, .object: nil
        }
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { value } else { nil }
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { value } else { nil }
    }

    /// Object member, or `null` when this is not an object or the key is absent.
    ///
    /// Assigning to a non-object does nothing; assigning `null` to a member removes it.
    public subscript(key: String) -> JSONValue {
        get { objectValue?[key] ?? .null }
        set {
            guard case .object(var members) = self else { return }
            members[key] = newValue.isNull ? nil : newValue
            self = .object(members)
        }
    }

    /// Array element, or `null` when this is not an array or the index is out of range.
    public subscript(index: Int) -> JSONValue {
        guard let array = arrayValue, array.indices.contains(index) else { return .null }
        return array[index]
    }

    /// Coerced boolean with a default for anything that is not boolean-like.
    public func boolValue(or fallback: Bool) -> Bool {
        boolValue ?? fallback
    }

    /// Coerced integer with a default for anything that is not numeric.
    public func intValue(or fallback: Int) -> Int {
        intValue ?? fallback
    }

    /// Coerced string with a default for `null`, arrays and objects.
    public func stringValue(or fallback: String) -> String {
        stringValue ?? fallback
    }

    /// Every string in an array, coercing scalars; anything else gives `[]`.
    public var stringArrayValue: [String] {
        arrayValue?.compactMap(\.stringValue) ?? []
    }

    // MARK: - Equality and hashing

    /// `1` and `1.0` compare equal; every other case is structural.
    public static func == (lhs: JSONValue, rhs: JSONValue) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): true
        case (.bool(let left), .bool(let right)): left == right
        case (.string(let left), .string(let right)): left == right
        case (.array(let left), .array(let right)): left == right
        case (.object(let left), .object(let right)): left == right
        case (.int(let left), .int(let right)): left == right
        case (.double(let left), .double(let right)): left == right
        case (.int(let left), .double(let right)): Double(exactly: left) == right
        case (.double(let left), .int(let right)): left == Double(exactly: right)
        default: false
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch self {
        case .null: hasher.combine(0)
        case .bool(let value):
            hasher.combine(1)
            hasher.combine(value)
        case .int(let value):
            hasher.combine(2)
            if let exact = Double(exactly: value) { hasher.combine(exact) } else { hasher.combine(value) }
        case .double(let value):
            hasher.combine(2)
            hasher.combine(value)
        case .string(let value):
            hasher.combine(3)
            hasher.combine(value)
        case .array(let value):
            hasher.combine(4)
            hasher.combine(value)
        case .object(let value):
            hasher.combine(5)
            hasher.combine(value)
        }
    }
}

// MARK: - Rendering

extension JSONValue {
    /// Compact JSON text; object keys are sorted so the output is deterministic.
    public var rendered: String {
        var output = ""
        write(into: &output)
        return output
    }

    private func write(into output: inout String) {
        switch self {
        case .null: output += "null"
        case .bool(let flag): output += flag ? "true" : "false"
        case .int(let number): output += String(number)
        case .double(let number): output += Int(exactly: number).map(String.init) ?? String(number)
        case .string(let text): write(text, into: &output)
        case .array(let items): write(items, into: &output)
        case .object(let members): write(members, into: &output)
        }
    }

    /// Writes a string literal, escaping the characters JSON requires.
    private func write(_ text: String, into output: inout String) {
        output += "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            default: output.unicodeScalars.append(scalar)
            }
        }
        output += "\""
    }

    private func write(_ items: [JSONValue], into output: inout String) {
        output += "["
        for (index, item) in items.enumerated() {
            if index > 0 { output += "," }
            item.write(into: &output)
        }
        output += "]"
    }

    private func write(_ members: [String: JSONValue], into output: inout String) {
        output += "{"
        for (index, key) in members.keys.sorted().enumerated() {
            if index > 0 { output += "," }
            JSONValue.string(key).write(into: &output)
            output += ":"
            (members[key] ?? .null).write(into: &output)
        }
        output += "}"
    }
}

// MARK: - Codable

extension JSONValue {
    struct CodingKey: Swift.CodingKey {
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
        if let container = try? decoder.container(keyedBy: CodingKey.self) {
            var object: [String: JSONValue] = [:]
            for key in container.allKeys {
                object[key.stringValue] = try container.decode(JSONValue.self, forKey: key)
            }
            self = .object(object)
            return
        }
        if var array = try? decoder.unkeyedContainer() {
            var items: [JSONValue] = []
            while !array.isAtEnd {
                items.append(try array.decode(JSONValue.self))
            }
            self = .array(items)
            return
        }
        let scalar = try decoder.singleValueContainer()
        if scalar.decodeNil() {
            self = .null
        } else if let value = try? scalar.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? scalar.decode(Int.self) {
            self = .int(value)
        } else if let value = try? scalar.decode(Double.self) {
            self = .double(value)
        } else {
            self = .string(try scalar.decode(String.self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var scalar = encoder.singleValueContainer()
        switch self {
        case .null: try scalar.encodeNil()
        case .bool(let value): try scalar.encode(value)
        case .int(let value): try scalar.encode(value)
        case .double(let value): try scalar.encode(value)
        case .string(let value): try scalar.encode(value)
        case .array(let value):
            var array = encoder.unkeyedContainer()
            for element in value {
                try array.encode(element)
            }
        case .object(let value):
            var object = encoder.container(keyedBy: CodingKey.self)
            for (key, element) in value.sorted(by: { $0.key < $1.key }) {
                try object.encode(element, forKey: CodingKey(key))
            }
        }
    }
}
