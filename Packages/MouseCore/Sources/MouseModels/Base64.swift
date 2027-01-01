/// Base64 decoding and encoding without Foundation.
///
/// Decoding accepts the standard and the URL-safe alphabets, ignores whitespace and tolerates
/// missing padding, because subscription texts are routinely rewrapped by editors and servers.
public enum Base64 {
    private static let alphabet: [Unicode.Scalar] = Array(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".unicodeScalars)
    private static let decodingTable: [Int8] = {
        var table = [Int8](repeating: -1, count: 128)
        for (index, scalar) in alphabet.enumerated() {
            table[Int(UInt8(scalar.value))] = Int8(index)
        }
        // URL-safe alternatives.
        table[Int(UInt8(ascii: "-"))] = 62
        table[Int(UInt8(ascii: "_"))] = 63
        return table
    }()

    /// Decodes `text`; `nil` when it holds a character outside both alphabets or ends with a
    /// dangling symbol that cannot form a byte.
    public static func decode(_ text: some StringProtocol) -> [UInt8]? {
        var output: [UInt8] = []
        output.reserveCapacity(text.utf8.count / 4 * 3)
        var accumulator: UInt32 = 0
        var bits = 0
        var paddingSeen = false
        for byte in text.utf8 {
            if byte == UInt8(ascii: "=") {
                paddingSeen = true
                continue
            }
            if paddingSeen { return nil }
            if byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") || byte == UInt8(ascii: "\n")
                || byte == UInt8(ascii: "\r")
            {
                continue
            }
            guard byte < 128 else { return nil }
            let value = decodingTable[Int(byte)]
            guard value >= 0 else { return nil }
            accumulator = (accumulator << 6) | UInt32(value)
            bits += 6
            if bits >= 8 {
                bits -= 8
                output.append(UInt8((accumulator >> bits) & 0xff))
            }
        }
        // A single leftover symbol carries too few bits to be a byte; two or three are fine.
        return bits == 6 ? nil : output
    }

    /// Standard-alphabet encoding with `=` padding.
    public static func encode(_ bytes: [UInt8]) -> String {
        var output = ""
        output.reserveCapacity((bytes.count + 2) / 3 * 4)
        var index = 0
        while index + 3 <= bytes.count {
            let triple = UInt32(bytes[index]) << 16 | UInt32(bytes[index + 1]) << 8 | UInt32(bytes[index + 2])
            append(&output, triple >> 18 & 0x3f, triple >> 12 & 0x3f, triple >> 6 & 0x3f, triple & 0x3f)
            index += 3
        }
        let rest = bytes.count - index
        if rest == 1 {
            let pair = UInt32(bytes[index]) << 16
            append(&output, pair >> 18 & 0x3f, pair >> 12 & 0x3f)
            output += "=="
        } else if rest == 2 {
            let pair = UInt32(bytes[index]) << 16 | UInt32(bytes[index + 1]) << 8
            append(&output, pair >> 18 & 0x3f, pair >> 12 & 0x3f, pair >> 6 & 0x3f)
            output += "="
        }
        return output
    }

    private static func append(_ output: inout String, _ indices: UInt32...) {
        for index in indices {
            output.unicodeScalars.append(alphabet[Int(index)])
        }
    }
}
