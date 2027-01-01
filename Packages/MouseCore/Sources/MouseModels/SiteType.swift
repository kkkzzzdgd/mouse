/// TVBox `sites[].type` semantics.
///
/// Unknown numeric values are preserved in ``other(_:)`` instead of rejecting the whole
/// subscription: configs in the wild regularly carry types a given client does not implement,
/// and one unsupported site must never take the rest of the list down with it.
public enum SiteType: Hashable, Sendable, Codable {
    /// `0` — 苹果CMS XML 接口.
    case xmlCMS
    /// `1` — 苹果CMS JSON 接口.
    case jsonCMS
    /// `3` — 爬虫（`csp_*` jar、`.js`、`.py`）.
    case spider
    /// `4` — 扩展接口（`play` / `flag` / `extend` 参数）.
    case extendedCMS
    /// A type this build does not know; the raw number is kept for diagnostics.
    case other(Int)

    public var rawValue: Int {
        switch self {
        case .xmlCMS: 0
        case .jsonCMS: 1
        case .spider: 3
        case .extendedCMS: 4
        case .other(let value): value
        }
    }

    public init(rawValue: Int) {
        switch rawValue {
        case 0: self = .xmlCMS
        case 1: self = .jsonCMS
        case 3: self = .spider
        case 4: self = .extendedCMS
        default: self = .other(rawValue)
        }
    }

    /// Whether the site is served by one of the plain HTTP interfaces (no spider involved).
    public var isCMS: Bool {
        switch self {
        case .xmlCMS, .jsonCMS, .extendedCMS: true
        case .spider, .other: false
        }
    }

    public init(from decoder: Decoder) throws {
        let rawValue = try decoder.singleValueContainer().decode(Int.self)
        self.init(rawValue: rawValue)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
