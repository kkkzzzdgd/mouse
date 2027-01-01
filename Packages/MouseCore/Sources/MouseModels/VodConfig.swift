/// A parsed subscription (TVBox `config.json`).
///
/// Parsing never throws: entries that cannot be understood are skipped and reported in ``issues``,
/// because a single broken site must not take the rest of a subscription down.
public struct VodConfig: Sendable, Hashable {
    /// Global spider jar, used by sites that do not name their own.
    public var spider: String?
    public var wallpaper: String?
    public var warning: String?
    public var sites: [Site]
    public var parses: [Parse]
    public var lives: [LiveConfig]
    public var rules: [HostRule]
    public var flags: [String]
    public var ads: [String]
    /// `host=ip` pairs used to override DNS for matching hosts.
    public var hosts: [String]
    public var danmaku: String?
    public var jarCache: String?
    public var logo: String?
    /// Subscriptions named by `urls[]`, plus `sites[]` entries that only reference one.
    public var depots: [DepotReference]
    /// Request headers every site of the subscription sends unless it names its own.
    public var header: HTTPHeaders
    public var issues: [ConfigIssue]

    public init(
        spider: String? = nil,
        wallpaper: String? = nil,
        warning: String? = nil,
        sites: [Site] = [],
        parses: [Parse] = [],
        lives: [LiveConfig] = [],
        rules: [HostRule] = [],
        flags: [String] = [],
        ads: [String] = [],
        hosts: [String] = [],
        danmaku: String? = nil,
        jarCache: String? = nil,
        logo: String? = nil,
        depots: [DepotReference] = [],
        header: HTTPHeaders = HTTPHeaders(),
        issues: [ConfigIssue] = []
    ) {
        self.spider = spider
        self.wallpaper = wallpaper
        self.warning = warning
        self.sites = sites
        self.parses = parses
        self.lives = lives
        self.rules = rules
        self.flags = flags
        self.ads = ads
        self.hosts = hosts
        self.danmaku = danmaku
        self.jarCache = jarCache
        self.logo = logo
        self.depots = depots
        self.header = header
        self.issues = issues
    }

    /// Parses the top-level object of a subscription.
    public init(json: JSONValue) {
        self.init()
        guard json.objectValue != nil else {
            issues.append(.init(.notAnObject, "configuration is not a JSON object"))
            return
        }
        let spider = json["spider"].stringValue?.trimmingWhitespace
        self.spider = (spider?.isEmpty == false) ? spider : nil
        wallpaper = json["wallpaper"].stringValue
        warning = json["warning"].stringValue
        flags = json["flags"].stringArrayValue
        ads = json["ads"].stringArrayValue
        hosts = json["hosts"].stringArrayValue
        danmaku = json["danmaku"].stringValue
        jarCache = json["jarCache"].stringValue
        logo = json["logo"].stringValue
        header = HTTPHeaders(headerObject: json["header"])

        // Sites that only reference another subscription are depots, not sites.
        let siteEntries = json["sites"].arrayValue ?? []
        let references = siteEntries.filter(DepotReference.isReference)
        parseSites(siteEntries.filter { !DepotReference.isReference($0) }, websites: json["websites"], spider: spider)
        parseParses(json["parses"])
        parseLives(json["lives"])
        rules = (json["rules"].arrayValue ?? []).compactMap(HostRule.init(json:))
        depots = (json["urls"].arrayValue ?? []).compactMap(DepotReference.init(json:))
        depots += references.compactMap(DepotReference.init(json:))
    }

    /// Parses the site entries under unique keys, falling back to `websites[]` when none are left.
    private mutating func parseSites(_ entries: [JSONValue], websites: JSONValue?, spider: String?) {
        let siteEntries = entries.isEmpty ? Self.sites(fromWebsites: websites) : entries
        var usedKeys = Set<SiteKey>()
        for (index, entry) in siteEntries.enumerated() {
            guard var site = Site(json: entry, defaultSpider: spider) else {
                issues.append(.init(.incompleteSite, "sites[\(index)] lacks type or api"))
                continue
            }
            if usedKeys.contains(site.key) {
                // Keep the site, but under a key that does not collide with an earlier one.
                let unique = Self.uniqueKey(for: site.key, used: usedKeys)
                issues.append(.init(.duplicateSiteKey, "\(site.key.rawValue) -> \(unique.rawValue)"))
                site.key = unique
            }
            usedKeys.insert(site.key)
            if case .other(let raw) = site.type {
                issues.append(.init(.unsupportedSiteType, "\(site.key.rawValue): type \(raw)"))
            }
            sites.append(site)
        }
    }

    /// `key`, then `key-2`, `key-3`… until a key is free.
    private static func uniqueKey(for key: SiteKey, used: Set<SiteKey>) -> SiteKey {
        var serial = 2
        var candidate = SiteKey("\(key.rawValue)-\(serial)")
        while used.contains(candidate) {
            serial += 1
            candidate = SiteKey("\(key.rawValue)-\(serial)")
        }
        return candidate
    }

    private mutating func parseParses(_ raw: JSONValue?) {
        for (index, entry) in (raw?.arrayValue ?? []).enumerated() {
            guard let parse = Parse(json: entry) else {
                issues.append(.init(.incompleteParse, "parses[\(index)] lacks url"))
                continue
            }
            parses.append(parse)
        }
    }

    private mutating func parseLives(_ raw: JSONValue?) {
        for (index, entry) in (raw?.arrayValue ?? []).enumerated() {
            guard let live = LiveConfig(json: entry) else {
                issues.append(.init(.incompleteLive, "lives[\(index)] lacks url or channels"))
                continue
            }
            lives.append(live)
        }
    }

    /// `websites[]` of a NowShowTime-style subscription (`{id, name, jsUrl}`) as XPTV sites.
    private static func sites(fromWebsites raw: JSONValue?) -> [JSONValue] {
        (raw?.arrayValue ?? []).enumerated().compactMap { index, item in
            guard let jsURL = item["jsUrl"].stringValue?.trimmingWhitespace, !jsURL.isEmpty else { return nil }
            let name = item["name"].stringValue?.trimmingWhitespace ?? ""
            var id = item["id"].stringValue?.trimmingWhitespace ?? ""
            if id.isEmpty { id = name.isEmpty ? "\(index)" : name }
            return .object([
                "key": .string("nst_\(id)"),
                "name": .string(name.isEmpty ? id : name),
                "type": .int(3),
                "api": .string("csp_\(id)"),
                "ext": .string(jsURL),
            ])
        }
    }

    /// The site with the given key.
    public func site(_ key: SiteKey) -> Site? {
        sites.first { $0.key == key }
    }

    /// Sites that take part in aggregated search.
    public var searchableSites: [Site] {
        sites.filter(\.searchable)
    }

    /// Rules that apply to web page host `hostname`.
    public func rules(matching hostname: String) -> [HostRule] {
        rules.filter { $0.applies(to: hostname) }
    }
}
