import MouseModels

/// Percent-encoding for URL parts.
public enum PercentEncoding {
    /// Encodes `text` for use as a query value or name: everything but unreserved characters
    /// becomes `%XX` of its UTF-8 bytes (spaces included, as `%20`).
    public static func queryComponent(_ text: String) -> String {
        var output = ""
        for byte in text.utf8 {
            switch byte {
            case 0x41...0x5a, 0x61...0x7a, 0x30...0x39, 0x2d, 0x2e, 0x5f, 0x7e:
                output.unicodeScalars.append(Unicode.Scalar(byte))
            default:
                output += "%"
                output.append(hexDigits[Int(byte >> 4)])
                output.append(hexDigits[Int(byte & 0x0f)])
            }
        }
        return output
    }

    /// Decodes `%XX` sequences and `+` (as space) in `text`; malformed sequences are kept.
    public static func decodeQueryComponent(_ text: String) -> String {
        let bytes = Array(text.utf8)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x2b {
                output.append(0x20)
                index += 1
            } else if byte == 0x25, index + 2 < bytes.count, let high = hexValue(bytes[index + 1]),
                let low = hexValue(bytes[index + 2])
            {
                output.append(high << 4 | low)
                index += 3
            } else {
                output.append(byte)
                index += 1
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    private static let hexDigits: [Character] = [
        "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "A", "B", "C", "D", "E", "F",
    ]

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x41...0x46: byte - 0x37
        case 0x61...0x66: byte - 0x57
        default: nil
        }
    }
}

/// Query-string construction for collection-site endpoints.
public enum CMSURL {
    /// Appends `query` to `api`.
    ///
    /// Endpoints in configs end every which way (`…/vod/`, `…?`, `…&`, `…?at=xml`); whatever is
    /// already there is kept and the new pairs are appended after the right separator.
    public static func build(api: String, query: [(name: String, value: String)]) -> String {
        var url = api.trimmingWhitespace
        while url.hasSuffix("?") || url.hasSuffix("&") {
            url.removeLast()
        }
        guard !query.isEmpty else { return url }
        url += url.contains("?") ? "&" : "?"
        return url
            + query.map { PercentEncoding.queryComponent($0.name) + "=" + PercentEncoding.queryComponent($0.value) }
            .joined(separator: "&")
    }
}
