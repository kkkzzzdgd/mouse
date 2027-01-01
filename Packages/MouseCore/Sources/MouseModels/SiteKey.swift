/// Stable identifier of a site inside a subscription (TVBox `sites[].key`).
///
/// Wrapped so a site key cannot be confused with subscription ids, vod ids or episode names,
/// all of which are plain strings in the ecosystem's JSON.
public struct SiteKey: RawRepresentable, Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
    public var rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public static func < (lhs: SiteKey, rhs: SiteKey) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var description: String {
        rawValue
    }

    // Codable as a bare JSON string, matching the ecosystem's config format.
    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
