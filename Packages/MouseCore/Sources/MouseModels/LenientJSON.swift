/// Parses the JSON dialect real config files are written in.
///
/// On top of RFC 8259 it accepts what hand-edited TVBox configs contain: `//`, `/* */` and `#`
/// comments, unquoted object keys and bare values, single-quoted strings, trailing commas, and
/// `NaN` / `Infinity`. Integer precision is preserved. Strict JSON parses to exactly what a
/// conforming parser would produce.
public enum LenientJSON {
    public enum ParseError: Error, Equatable, Sendable {
        /// Input ended inside a value.
        case unexpectedEnd(offset: Int)
        /// A character appeared where no value could start.
        case unexpectedCharacter(UInt8, offset: Int)
        /// A number-like token that is not a number.
        case invalidNumber(offset: Int)
        /// A `\u` escape that is not four hex digits.
        case invalidStringEscape(offset: Int)
        /// Non-trivia content follows the top-level value.
        case trailingContent(offset: Int)
    }

    /// Parses a complete document.
    ///
    /// Only trivia may follow the top-level value.
    public static func parse(_ text: String) throws(ParseError) -> JSONValue {
        var parser = Parser(text)
        return try parser.parseDocument()
    }

    /// Parses a complete document, reporting failure as `nil`.
    public static func optional(_ text: String) -> JSONValue? {
        try? parse(text)
    }
}

/// Byte-oriented recursive-descent parser over a copy of the UTF-8 input.
private typealias ParseError = LenientJSON.ParseError

private struct Parser {
    private enum Ascii {
        static let tab: UInt8 = 0x09
        static let lineFeed: UInt8 = 0x0A
        static let carriageReturn: UInt8 = 0x0D
        static let space: UInt8 = 0x20
        static let quote: UInt8 = UInt8(ascii: "\"")
        static let apostrophe: UInt8 = UInt8(ascii: "'")
        static let backslash: UInt8 = UInt8(ascii: "\\")
        static let slash: UInt8 = UInt8(ascii: "/")
        static let asterisk: UInt8 = UInt8(ascii: "*")
        static let hash: UInt8 = UInt8(ascii: "#")
        static let semicolon: UInt8 = UInt8(ascii: ";")
        static let colon: UInt8 = UInt8(ascii: ":")
        static let comma: UInt8 = UInt8(ascii: ",")
        static let openBrace: UInt8 = UInt8(ascii: "{")
        static let closeBrace: UInt8 = UInt8(ascii: "}")
        static let openBracket: UInt8 = UInt8(ascii: "[")
        static let closeBracket: UInt8 = UInt8(ascii: "]")
        static let minus: UInt8 = UInt8(ascii: "-")
        static let plus: UInt8 = UInt8(ascii: "+")
        static let dot: UInt8 = UInt8(ascii: ".")
        static let zero: UInt8 = UInt8(ascii: "0")
        static let nine: UInt8 = UInt8(ascii: "9")
        static let uEscape: UInt8 = UInt8(ascii: "u")
    }

    private static let byteOrderMark: [UInt8] = [0xEF, 0xBB, 0xBF]
    private static let replacement = Unicode.Scalar(0xFFFD)!

    private let bytes: [UInt8]
    private var index = 0

    init(_ text: String) {
        bytes = Array(text.utf8)
    }

    private var current: UInt8? {
        index < bytes.count ? bytes[index] : nil
    }

    private func peek(_ distance: Int = 1) -> UInt8? {
        let position = index + distance
        return position < bytes.count ? bytes[position] : nil
    }

    private var isAtLineFeedOrEnd: Bool {
        current == nil || current == Ascii.lineFeed
    }

    // MARK: - Document

    mutating func parseDocument() throws(ParseError) -> JSONValue {
        if bytes.starts(with: Self.byteOrderMark) {
            index = Self.byteOrderMark.count
        }
        skipTrivia()
        let value = try parseValue()
        skipTrivia()
        guard index == bytes.count else { throw .trailingContent(offset: index) }
        return value
    }

    // MARK: - Values

    mutating func parseValue() throws(ParseError) -> JSONValue {
        skipTrivia()
        guard let byte = current else { throw .unexpectedEnd(offset: index) }
        switch byte {
        case Ascii.openBrace: return try parseObject()
        case Ascii.openBracket: return try parseArray()
        case Ascii.quote: return .string(try parseString(quote: Ascii.quote))
        case Ascii.apostrophe: return .string(try parseString(quote: Ascii.apostrophe))
        default: return try parseLiteral()
        }
    }

    private mutating func parseObject() throws(ParseError) -> JSONValue {
        index += 1
        var members: [String: JSONValue] = [:]
        skipTrivia()
        if current == Ascii.closeBrace {
            index += 1
            return .object(members)
        }
        while true {
            let key = try parseKey()
            skipTrivia()
            guard current == Ascii.colon else { throw unexpectedToken() }
            index += 1
            members[key] = try parseValue()
            skipTrivia()
            if current == Ascii.comma {
                index += 1
                skipTrivia()
                if current == Ascii.closeBrace {
                    index += 1
                    return .object(members)
                }
                continue
            }
            guard current == Ascii.closeBrace else { throw unexpectedToken() }
            index += 1
            return .object(members)
        }
    }

    private mutating func parseArray() throws(ParseError) -> JSONValue {
        index += 1
        var elements: [JSONValue] = []
        skipTrivia()
        if current == Ascii.closeBracket {
            index += 1
            return .array(elements)
        }
        while true {
            elements.append(try parseValue())
            skipTrivia()
            if current == Ascii.comma {
                index += 1
                skipTrivia()
                if current == Ascii.closeBracket {
                    index += 1
                    return .array(elements)
                }
                continue
            }
            guard current == Ascii.closeBracket else { throw unexpectedToken() }
            index += 1
            return .array(elements)
        }
    }

    /// `true`, `false`, `null`, `NaN`, `Infinity`, a number, or a bare (unquoted) string.
    private mutating func parseLiteral() throws(ParseError) -> JSONValue {
        if current == Ascii.minus, peekWord(after: 1) == "Infinity" {
            index += 1 + "Infinity".utf8.count
            return .double(-.infinity)
        }
        if let word = matchIdentifier() {
            switch word {
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "null": return .null
            case "NaN": return .double(.nan)
            case "Infinity": return .double(.infinity)
            default: break
            }
            // Not a literal: an unquoted value that may continue past the identifier.
            index -= word.utf8.count
        }
        if current == Ascii.minus || current == Ascii.plus || isDigit(current) || current == Ascii.dot {
            if let number = try parseNumber() {
                return number
            }
        }
        return .string(try parseBareString())
    }

    /// Consumes identifier-shaped bytes (`[A-Za-z0-9_$]` and anything non-ASCII) if there are any.
    private mutating func matchIdentifier() -> String? {
        let start = index
        while let byte = current, isIdentifierByte(byte) {
            index += 1
        }
        guard index > start else { return nil }
        return String(decoding: bytes[start..<index], as: UTF8.self)
    }

    private func peekWord(after distance: Int) -> String? {
        var position = index + distance
        let start = position
        while position < bytes.count, isIdentifierByte(bytes[position]) {
            position += 1
        }
        guard position > start else { return nil }
        return String(decoding: bytes[start..<position], as: UTF8.self)
    }

    /// `[+-]? digits [ "." digits ] [ (e|E) [+-]? digits ]`; `nil` (position untouched) when this is not a number.
    private mutating func parseNumber() throws(ParseError) -> JSONValue? {
        let start = index
        if current == Ascii.minus || current == Ascii.plus {
            index += 1
        }
        var significandDigits = 0
        if current == Ascii.dot {
            index += 1
        }
        while isDigit(current) {
            index += 1
            significandDigits += 1
        }
        if current == Ascii.dot {
            index += 1
            while isDigit(current) {
                index += 1
                significandDigits += 1
            }
        }
        guard significandDigits > 0 else {
            index = start
            return nil
        }
        if current == UInt8(ascii: "e") || current == UInt8(ascii: "E") {
            index += 1
            if current == Ascii.minus || current == Ascii.plus {
                index += 1
            }
            var exponentDigits = 0
            while isDigit(current) {
                index += 1
                exponentDigits += 1
            }
            guard exponentDigits > 0 else {
                index = start
                throw .invalidNumber(offset: start)
            }
        }
        let text = String(decoding: bytes[start..<index], as: UTF8.self)
        if let integer = Int(text) {
            return .int(integer)
        }
        if let double = Double(text) {
            return .double(double)
        }
        index = start
        throw .invalidNumber(offset: start)
    }

    /// Unquoted string: runs until a structural delimiter, `#`, `;` or whitespace.
    ///
    /// A `//` inside is part of the value, so an unquoted `https://…` survives; comments after a
    /// bare value need a space.
    private mutating func parseBareString() throws(ParseError) -> String {
        let start = index
        while let byte = current {
            if byte == Ascii.comma || byte == Ascii.closeBrace || byte == Ascii.closeBracket { break }
            if byte == Ascii.hash || byte == Ascii.semicolon { break }
            if isWhitespace(byte) { break }
            index += 1
        }
        guard index > start else { throw unexpectedToken() }
        return String(decoding: bytes[start..<index], as: UTF8.self)
    }

    private func unexpectedToken() -> ParseError {
        current.map { .unexpectedCharacter($0, offset: index) } ?? .unexpectedEnd(offset: index)
    }

    // MARK: - Strings and keys

    private mutating func parseString(quote: UInt8) throws(ParseError) -> String {
        index += 1
        var buffer: [UInt8] = []
        while true {
            guard let byte = current else { throw .unexpectedEnd(offset: index) }
            if byte == quote {
                index += 1
                return String(decoding: buffer, as: UTF8.self)
            }
            if byte == Ascii.backslash {
                let escapeStart = index
                index += 1
                try appendEscape(into: &buffer, escapeStart: escapeStart)
                continue
            }
            buffer.append(byte)
            index += 1
        }
    }

    private mutating func appendEscape(into buffer: inout [UInt8], escapeStart: Int) throws(ParseError) {
        guard let byte = current else { throw .unexpectedEnd(offset: index) }
        index += 1
        switch byte {
        case Ascii.quote, Ascii.apostrophe, Ascii.backslash, Ascii.slash:
            buffer.append(byte)
        case UInt8(ascii: "b"): buffer.append(0x08)
        case UInt8(ascii: "f"): buffer.append(0x0C)
        case UInt8(ascii: "n"): buffer.append(Ascii.lineFeed)
        case UInt8(ascii: "r"): buffer.append(Ascii.carriageReturn)
        case UInt8(ascii: "t"): buffer.append(Ascii.tab)
        case Ascii.uEscape:
            guard let unit = parseHex4() else { throw .invalidStringEscape(offset: escapeStart) }
            var scalar = Unicode.Scalar(unit) ?? Self.replacement
            // A high surrogate must be followed by `\uDC00…\uDFFF`; otherwise it is replaced.
            if (0xD800...0xDBFF).contains(unit), current == Ascii.backslash, peek() == Ascii.uEscape {
                let afterHigh = index
                index += 2
                if let low = parseHex4(), (0xDC00...0xDFFF).contains(low) {
                    let combined = 0x10000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(low) - 0xDC00)
                    scalar = Unicode.Scalar(combined) ?? Self.replacement
                } else {
                    index = afterHigh
                }
            }
            buffer.append(contentsOf: Array(String(scalar).utf8))
        default:
            // Unknown escapes are kept verbatim, the way lenient parsers do.
            buffer.append(Ascii.backslash)
            buffer.append(byte)
        }
    }

    /// Four hex digits; `nil` (position untouched) when they are missing or malformed.
    private mutating func parseHex4() -> UInt16? {
        var value: UInt16 = 0
        for distance in 0..<4 {
            guard let byte = peek(distance), let digit = hexDigit(byte) else { return nil }
            value = value << 4 | digit
        }
        index += 4
        return value
    }

    private mutating func parseKey() throws(ParseError) -> String {
        if current == Ascii.quote {
            return try parseString(quote: Ascii.quote)
        }
        if current == Ascii.apostrophe {
            return try parseString(quote: Ascii.apostrophe)
        }
        let start = index
        while let byte = current {
            if byte == Ascii.colon || byte == Ascii.comma || byte == Ascii.closeBrace { break }
            if isWhitespace(byte) || byte == Ascii.hash || byte == Ascii.semicolon { break }
            index += 1
        }
        guard index > start else { throw unexpectedToken() }
        return String(decoding: bytes[start..<index], as: UTF8.self)
    }

    // MARK: - Trivia

    mutating func skipTrivia() {
        while let byte = current {
            if isWhitespace(byte) {
                index += 1
            } else if byte == Ascii.slash, peek() == Ascii.slash {
                skipLineComment()
            } else if byte == Ascii.slash, peek() == Ascii.asterisk {
                index += 2
                while let inner = current {
                    if inner == Ascii.asterisk, peek() == Ascii.slash {
                        index += 2
                        break
                    }
                    index += 1
                }
            } else if byte == Ascii.hash {
                skipLineComment()
            } else {
                return
            }
        }
    }

    private mutating func skipLineComment() {
        while !isAtLineFeedOrEnd {
            index += 1
        }
    }

    // MARK: - Character classes

    private func isWhitespace(_ byte: UInt8) -> Bool {
        byte == Ascii.space || byte == Ascii.tab || byte == Ascii.lineFeed || byte == Ascii.carriageReturn
    }

    private func isDigit(_ byte: UInt8?) -> Bool {
        guard let byte else { return false }
        return (Ascii.zero...Ascii.nine).contains(byte)
    }

    private func isIdentifierByte(_ byte: UInt8) -> Bool {
        isDigit(byte)
            || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
            || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
            || byte == UInt8(ascii: "_")
            || byte == UInt8(ascii: "$")
            || byte >= 0x80
    }

    private func hexDigit(_ byte: UInt8) -> UInt16? {
        switch byte {
        case Ascii.zero...Ascii.nine: UInt16(byte - Ascii.zero)
        case UInt8(ascii: "a")...UInt8(ascii: "f"): UInt16(byte - UInt8(ascii: "a")) + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): UInt16(byte - UInt8(ascii: "A")) + 10
        default: nil
        }
    }
}
