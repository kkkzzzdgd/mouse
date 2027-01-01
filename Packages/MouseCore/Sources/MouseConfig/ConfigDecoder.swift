import MouseModels

/// How a subscription's text is wrapped around its JSON.
public enum ConfigCarrier: Sendable, Hashable, CustomStringConvertible {
    /// Bare JSON.
    case plain
    /// A web page with the JSON inside a `<pre>` element.
    case htmlPre
    /// The `2423` AES shell (``ConfigShell``).
    case shell
    /// `XXXXXXXX**` followed by Base64.
    case markerBase64
    /// The whole text is Base64.
    case wholeBase64
    /// AES-ECB hex encrypted with the key from the `;pk;` suffix of the address.
    case keyEncrypted

    public var description: String {
        switch self {
        case .plain: "plain JSON"
        case .htmlPre: "HTML <pre>"
        case .shell: "2423 AES shell"
        case .markerBase64: "marked Base64"
        case .wholeBase64: "Base64"
        case .keyEncrypted: "AES-ECB (;pk; key)"
        }
    }
}

/// A subscription's JSON together with the wrappers that were removed to get to it.
public struct DecodedConfig: Sendable, Hashable {
    public var value: JSONValue
    /// Wrappers removed, outermost first; empty for bare JSON.
    public var carriers: [ConfigCarrier]
    /// The JSON text that produced ``value``.
    public var json: String

    public init(value: JSONValue, carriers: [ConfigCarrier] = [], json: String) {
        self.value = value
        self.carriers = carriers
        self.json = json
    }
}

/// Finds the JSON inside subscription text, whatever carrier it arrives in.
///
/// Carriers in the wild: a web page wrapping the JSON in `<pre>`, bare JSON with comments and
/// unquoted names, the `2423` AES shell, `XXXXXXXX**` + Base64, the whole text Base64-encoded,
/// and AES-ECB hex decrypted with the key given after `;pk;` in the address. Wrappers stack, so
/// each layer is decoded and the result is examined again.
public enum ConfigDecoder {
    private static let maxDepth = 4

    /// Decodes subscription text into its JSON structure.
    ///
    /// `nil` when no carrier yields a JSON object or array: a bare scalar is not a subscription.
    public static func decode(_ text: String, key: String? = nil) -> DecodedConfig? {
        var body = trimming(text)
        guard !body.isEmpty else { return nil }
        var carriers: [ConfigCarrier] = []
        if let inner = unwrapPre(body) {
            body = inner
            carriers.append(.htmlPre)
        }
        return decodeBody(body, key: key, carriers: carriers, depth: 0)
    }

    /// The content of the first `<pre>` element, trimmed; `nil` when there is none or it is blank.
    public static func unwrapPre(_ text: String) -> String? {
        let lowered = text.lowercased()
        guard let open = lowered.range(of: "<pre"),
            let contentStart = lowered[open.upperBound...].firstIndex(of: ">"),
            let close = lowered.range(of: "</pre", atOrAfter: contentStart)
        else { return nil }
        let inner = String(text[lowered.index(after: contentStart)..<close.lowerBound]).trimmingWhitespace
        return inner.isEmpty ? nil : inner
    }

    private static func decodeBody(_ body: String, key: String?, carriers: [ConfigCarrier], depth: Int)
        -> DecodedConfig?
    {
        if let value = LenientJSON.optional(body), isStructure(value) {
            return DecodedConfig(value: value, carriers: carriers, json: body)
        }
        guard depth < maxDepth else { return nil }
        func peel(_ inner: String, _ carrier: ConfigCarrier) -> DecodedConfig? {
            decodeBody(trimming(inner), key: key, carriers: carriers + [carrier], depth: depth + 1)
        }

        if ConfigShell.looksEncrypted(body) {
            if let plain = ConfigShell.decrypt(body), !ConfigShell.looksEncrypted(trimming(plain)),
                let decoded = peel(plain, .shell)
            {
                return decoded
            }
        }
        if let payload = markerPayload(body), let bytes = Base64.decode(payload),
            let decoded = peel(String(decoding: bytes, as: UTF8.self), .markerBase64)
        {
            return decoded
        }
        if let key, let plain = decryptWithKey(body, key: key), let decoded = peel(plain, .keyEncrypted) {
            return decoded
        }
        if let bytes = Base64.decode(body), let decoded = peel(String(decoding: bytes, as: UTF8.self), .wholeBase64) {
            return decoded
        }
        // A page that embeds the JSON without `<pre>`: take it from the first `{` to the last `}`.
        if let start = body.firstIndex(of: "{"), let end = body.lastIndex(of: "}"), start < end {
            let slice = String(body[start...end])
            if let value = LenientJSON.optional(slice), isStructure(value) {
                return DecodedConfig(value: value, carriers: carriers, json: slice)
            }
        }
        return nil
    }

    private static func isStructure(_ value: JSONValue) -> Bool {
        switch value {
        case .object, .array: true
        case .null, .bool, .int, .double, .string: false
        }
    }

    /// Everything after the first `XXXXXXXX**` marker (8 ASCII alphanumerics then `**`).
    private static func markerPayload(_ text: String) -> String? {
        let bytes = Array(text.utf8)
        guard bytes.count >= 10 else { return nil }
        for index in bytes.indices.dropFirst(8)
        where bytes[index] == 0x2a && index + 1 < bytes.count && bytes[index + 1] == 0x2a {
            let marker = bytes[(index - 8)..<index]
            if marker.allSatisfy({
                ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5a) || ($0 >= 0x61 && $0 <= 0x7a)
            }) {
                return String(decoding: bytes[(index + 2)...], as: UTF8.self)
            }
        }
        return nil
    }

    /// AES-ECB decryption of hex text with the `;pk;` key, right-padded with `0` to 16 bytes.
    static func decryptWithKey(_ text: String, key: String) -> String? {
        guard let bytes = ConfigShell.hexToBytes(text.filter { !$0.isConfigWhitespace }), !bytes.isEmpty,
            let plain = AES128.decryptECB(bytes, key: AES128.paddedKey(key))
        else { return nil }
        return String(decoding: plain, as: UTF8.self)
    }

    private static func trimming(_ text: String) -> String {
        var body = Substring(text)
        if body.first == "\u{FEFF}" { body = body.dropFirst() }
        return String(body).trimmingWhitespace
    }
}
