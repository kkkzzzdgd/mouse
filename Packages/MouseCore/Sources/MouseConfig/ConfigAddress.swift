import MouseModels

/// A subscription address as entered by the user, normalised.
///
/// Accepts the forms seen in the wild: with or without `http://`, `clan://host/…` (a phone's
/// local file server), `clan://localhost/…` and `file://` (files on this device), and an
/// optional `;pk;KEY` suffix naming the AES key the subscription is encrypted with.
public struct ConfigAddress: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        /// Served over `http://` or `https://`.
        case remote
        /// A file on this device (`file://`).
        case localFile
        /// `clan://localhost/…`: a file in the app's own shared folder on this device.
        case clan
    }

    public static let keySeparator = ";pk;"

    /// The address without the key suffix; relative to nothing.
    public var url: String
    /// The key after `;pk;`.
    public var key: String?
    public var kind: Kind

    public init(url: String, key: String? = nil, kind: Kind) {
        self.url = url
        self.key = key
        self.kind = kind
    }

    /// `nil` for blank input or an address that is nothing but a key.
    public static func parse(_ input: String) -> ConfigAddress? {
        var text = input.trimmingWhitespace
        guard !text.isEmpty else { return nil }
        var key: String?
        if let separator = text.range(of: keySeparator) {
            let rest = String(text[separator.upperBound...])
            let keyText = rest.range(of: keySeparator).map { String(rest[..<$0.lowerBound]) } ?? rest
            let trimmed = String(keyText).trimmingWhitespace
            key = trimmed.isEmpty ? nil : trimmed
            text = String(text[..<separator.lowerBound]).trimmingWhitespace
        }
        guard !text.isEmpty else { return nil }

        let lowered = text.lowercased()
        if lowered.hasPrefix("clan://localhost/") {
            return ConfigAddress(url: text, key: key, kind: .clan)
        }
        if lowered.hasPrefix("clan://") {
            // `clan://host/path` is `http://host/file/path`.
            let body = text.dropFirst("clan://".count)
            guard let slash = body.firstIndex(of: "/") else { return nil }
            return ConfigAddress(
                url: "http://" + body[..<slash] + "/file/" + body[body.index(after: slash)...], key: key, kind: .remote)
        }
        if lowered.hasPrefix("file:") {
            return ConfigAddress(url: text, key: key, kind: .localFile)
        }
        if URIReference(text).isAbsolute {
            return ConfigAddress(url: text, key: key, kind: .remote)
        }
        return ConfigAddress(url: "http://" + text, key: key, kind: .remote)
    }
}
