/// One `parses[]` entry: how a web page address is turned into a playable URL.
public struct Parse: Sendable, Hashable, Codable {
    public var name: String
    public var type: ParseType
    public var url: String
    /// Parser options, usually `{ "flag": ["qq", "youku"] }`; kept raw because each `type` reads its own keys.
    public var ext: JSONValue?
    public var header: HTTPHeaders

    public init(
        name: String = "", type: ParseType = .webSniff, url: String, ext: JSONValue? = nil,
        header: HTTPHeaders = HTTPHeaders()
    ) {
        self.name = name
        self.type = type
        self.url = url
        self.ext = ext
        self.header = header
    }

    /// `nil` when `url` is missing or blank.
    public init?(json: JSONValue) {
        guard let url = json["url"].stringValue?.trimmingWhitespace, !url.isEmpty else { return nil }
        self.init(
            name: json["name"].stringValue ?? "",
            type: ParseType(rawValue: json["type"].intValue ?? 0),
            url: url,
            ext: json["ext"].isNull ? nil : json["ext"],
            header: HTTPHeaders(headerObject: json["header"])
        )
    }

    /// Site flags this parser applies to; empty means "any".
    public var flags: [String] {
        guard let ext else { return [] }
        switch ext {
        case .array: return ext.stringArrayValue
        case .string(let text):
            return text.split(whereSeparator: { $0 == "," || $0 == "|" }).map { String($0).trimmingWhitespace }
        case .object: return ext["flag"].stringArrayValue
        case .null, .bool, .int, .double: return []
        }
    }
}

/// One `rules[]` entry, normalised from the dialects in the wild.
///
/// An entry names the web page hosts it applies to (`host` or `hosts`; `*` stands for every host)
/// and carries groups of patterns. A group matches a candidate URL when every pattern in it is
/// found in the URL; the entry matches when any of its groups does.
public struct HostRule: Sendable, Hashable, Codable {
    /// Host that makes an entry apply to every page.
    public static let anyHost = "*"

    /// Web page hosts (not media hosts) the patterns apply to.
    public var hosts: [String]
    /// A sniffed URL counts as video when any group matches (`rule`, non-ad `regex`).
    public var include: [[String]]
    /// A sniffed URL is rejected when any group matches (`filter`, `exclude`).
    public var exclude: [[String]]
    /// Patterns for ad segments inside an m3u8 playlist; consumed by the playlist purifier.
    public var ads: [String]
    /// Scripts evaluated in the sniffing web view for these hosts.
    public var scripts: [String]

    public init(
        hosts: [String], include: [[String]] = [], exclude: [[String]] = [], ads: [String] = [], scripts: [String] = []
    ) {
        self.hosts = hosts
        self.include = include
        self.exclude = exclude
        self.ads = ads
        self.scripts = scripts
    }

    /// `nil` when the entry names no host.
    public init?(json: JSONValue) {
        var hosts = json["hosts"].stringArrayValue
        if let host = json["host"].stringValue { hosts.append(host) }
        hosts = hosts.map(\.trimmingWhitespace).filter { !$0.isEmpty }
        guard !hosts.isEmpty else { return nil }

        var include: [[String]] = []
        let rule = json["rule"].stringArrayValue
        if !rule.isEmpty { include.append(rule) }
        let regex = json["regex"].stringArrayValue
        let patterns = regex.filter { !Self.isAdPattern($0) }
        if !patterns.isEmpty { include.append(patterns) }

        var exclude: [[String]] = []
        let filter = json["filter"].stringArrayValue
        if !filter.isEmpty { exclude.append(filter) }
        exclude += json["exclude"].stringArrayValue.map { [$0] }

        self.init(
            hosts: hosts,
            include: include,
            exclude: exclude,
            ads: regex.filter(Self.isAdPattern),
            scripts: json["script"].stringArrayValue
        )
    }

    /// Whether a `regex` pattern describes ad segments inside an m3u8 playlist rather than a
    /// sniffed URL: it mentions an HLS tag or is a bare non-zero number.
    public static func isAdPattern(_ pattern: String) -> Bool {
        let tags = [
            "#EXT-X-DISCONTINUITY", "#EXTINF", "#EXT-X-ENDLIST", "#EXT-X-KEY", "#EXT-X-CUE-OUT", "#EXT-X-CUE-IN",
            "#EXT-X-DATERANGE",
        ]
        if tags.contains(where: pattern.contains) { return true }
        return Double(pattern).map { $0 != 0 } ?? false
    }

    /// Whether `hostname` is one of the entry's hosts, a subdomain of one, or the entry covers every host.
    public func applies(to hostname: String) -> Bool {
        let lowered = hostname.lowercased()
        return hosts.contains { host in
            host == Self.anyHost || lowered == host.lowercased() || lowered.hasSuffix("." + host.lowercased())
        }
    }
}

/// A `urls[]` entry of a multi-depot ("多仓") config, or a subscription listed under `sites[]`
/// without `type`/`api`: a named subscription to load on demand.
public struct DepotReference: Sendable, Hashable, Codable {
    public var name: String
    public var url: String
    public var icon: String?

    public init(name: String, url: String, icon: String? = nil) {
        self.name = name
        self.url = url
        self.icon = icon
    }

    /// Accepts the object form and the bare-string form (`"https://example.test/a.json"`).
    ///
    /// `nil` when `url` is missing or blank.
    public init?(json: JSONValue) {
        if case .string(let text) = json {
            let url = text.trimmingWhitespace
            guard !url.isEmpty else { return nil }
            self.init(name: url, url: url)
            return
        }
        guard let url = json["url"].stringValue?.trimmingWhitespace, !url.isEmpty else { return nil }
        let icon = json["icon"].stringValue ?? json["logo"].stringValue
        self.init(name: json["name"].stringValue?.trimmingWhitespace ?? "", url: url, icon: icon)
        if self.name.isEmpty { self.name = url }
    }

    /// Whether a `sites[]` entry is a subscription reference rather than a site: a bare address,
    /// or an object naming a `url` with neither `type` nor `api`.
    public static func isReference(_ json: JSONValue) -> Bool {
        if case .string(let text) = json { return !text.trimmingWhitespace.isEmpty }
        guard let url = json["url"].stringValue?.trimmingWhitespace, !url.isEmpty else { return false }
        return json["type"].isNull && (json["api"].stringValue ?? "").trimmingWhitespace.isEmpty
    }
}

/// One `lives[]` entry.
///
/// Only the common fields are modelled; `raw` keeps the whole entry for the live module (catch-up,
/// time shift, channel groups) which reads the rest later.
public struct LiveConfig: Sendable, Hashable, Codable {
    public var name: String
    public var type: Int
    public var url: String
    public var group: String?
    public var logo: String?
    public var epg: String?
    public var userAgent: String?
    public var referer: String?
    public var header: HTTPHeaders
    public var timeout: Int?
    public var format: String?
    public var raw: JSONValue

    public init(
        name: String,
        type: Int = 0,
        url: String,
        group: String? = nil,
        logo: String? = nil,
        epg: String? = nil,
        userAgent: String? = nil,
        referer: String? = nil,
        header: HTTPHeaders = HTTPHeaders(),
        timeout: Int? = nil,
        format: String? = nil,
        raw: JSONValue? = nil
    ) {
        self.name = name
        self.type = type
        self.url = url
        self.group = group
        self.logo = logo
        self.epg = epg
        self.userAgent = userAgent
        self.referer = referer
        self.header = header
        self.timeout = timeout
        self.format = format
        self.raw = raw ?? .null
    }

    /// Accepts the object form and the bare-string form (`"https://example.test/live.txt"`).
    ///
    /// `nil` when neither `url` nor an inline channel list is present.
    public init?(json: JSONValue) {
        if let text = json.stringValue {
            let url = text.trimmingWhitespace
            guard !url.isEmpty else { return nil }
            self.init(name: url, url: url, raw: json)
            return
        }
        let url = json["url"].stringValue ?? ""
        let hasInlineChannels =
            !(json["channels"].arrayValue?.isEmpty ?? true) || !(json["lines"].arrayValue?.isEmpty ?? true)
        guard !url.isEmpty || hasInlineChannels else { return nil }
        self.init(
            name: json["name"].stringValue ?? url,
            type: json["type"].intValue ?? 0,
            url: url,
            group: json["group"].stringValue,
            logo: json["logo"].stringValue,
            epg: json["epg"].stringValue,
            userAgent: json["ua"].stringValue,
            referer: json["referer"].stringValue,
            header: HTTPHeaders(headerObject: json["header"]),
            timeout: json["timeout"].intValue.flatMap { $0 > 0 ? $0 : nil },
            format: json["format"].stringValue,
            raw: json
        )
    }
}

/// Something in a subscription that was worked around instead of failing the whole config.
public struct ConfigIssue: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable {
        case notAnObject
        case undecodable
        case incompleteSite
        case duplicateSiteKey
        case unsupportedSiteType
        case incompleteParse
        case incompleteLive
    }

    public var kind: Kind
    public var detail: String

    public init(_ kind: Kind, _ detail: String) {
        self.kind = kind
        self.detail = detail
    }
}
