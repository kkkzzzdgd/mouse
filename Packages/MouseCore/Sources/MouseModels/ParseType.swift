/// TVBox `parses[].type` semantics.
///
/// Like ``SiteType``, unknown values are preserved rather than rejected.
public enum ParseType: Hashable, Sendable, Codable {
    /// `0` — 网页嗅探：加载解析页并截获其中的媒体请求.
    case webSniff
    /// `1` — JSON 解析接口：`url + 视频页地址` 返回 `{ "url": ... }`.
    case jsonAPI
    /// `2` — 多条 JSON 解析并发，取首个成功结果.
    case jsonExtension
    /// `3` — 网页嗅探与 JSON 解析混合.
    case mix
    /// `4` — 超级解析：多个网页解析并发.
    case superParse
    /// A type this build does not know; the raw number is kept for diagnostics.
    case other(Int)

    public var rawValue: Int {
        switch self {
        case .webSniff: 0
        case .jsonAPI: 1
        case .jsonExtension: 2
        case .mix: 3
        case .superParse: 4
        case .other(let value): value
        }
    }

    public init(rawValue: Int) {
        switch rawValue {
        case 0: self = .webSniff
        case 1: self = .jsonAPI
        case 2: self = .jsonExtension
        case 3: self = .mix
        case 4: self = .superParse
        default: self = .other(rawValue)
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
