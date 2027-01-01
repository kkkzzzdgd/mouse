import MouseModels

/// What a decoded subscription turns out to be.
public enum ConfigDocumentKind: Sendable, Hashable {
    /// Sites with their parses, lives and rules.
    case vod
    /// A list of other subscriptions to choose from ("多仓").
    case depot
    /// A bare array of collection-site interfaces.
    case cmsInterfaces
    /// Not a subscription.
    case unknown
}

/// A subscription after decoding, classification and address resolution.
public struct ParsedConfig: Sendable, Hashable {
    public var kind: ConfigDocumentKind
    public var config: VodConfig
    /// Wrappers that were removed from the text, outermost first.
    public var carriers: [ConfigCarrier]

    public init(kind: ConfigDocumentKind, config: VodConfig, carriers: [ConfigCarrier] = []) {
        self.kind = kind
        self.config = config
        self.carriers = carriers
    }
}

/// Turns subscription text into a classified ``VodConfig``.
public enum ConfigParser {
    /// Decodes and classifies subscription text.
    ///
    /// - Parameters:
    ///   - text: The body as fetched or read.
    ///   - base: Where it came from, to resolve the relative addresses inside it.
    ///   - key: The key from the `;pk;` suffix of its address, if any.
    /// - Returns: The classified subscription, `.unknown` when the text holds no recognisable one.
    public static func parse(_ text: String, base: ConfigBase? = nil, key: String? = nil) -> ParsedConfig {
        guard let decoded = ConfigDecoder.decode(text, key: key) else {
            return unknown("the text is not a subscription", carriers: [])
        }
        switch decoded.value {
        case .array(let items):
            if let sites = CMSInterfaceList.sites(from: items) {
                return ParsedConfig(kind: .cmsInterfaces, config: VodConfig(sites: sites), carriers: decoded.carriers)
            }
            return unknown("the array holds no interfaces", carriers: decoded.carriers)
        case .object:
            let config = applyingDefaultHeaders(absolutize(VodConfig(json: decoded.value), base: base))
            let kind: ConfigDocumentKind = (config.sites.isEmpty && !config.depots.isEmpty) ? .depot : .vod
            return ParsedConfig(kind: kind, config: config, carriers: decoded.carriers)
        case .null, .bool, .int, .double, .string:
            return unknown("the text is not a subscription", carriers: decoded.carriers)
        }
    }

    private static func unknown(_ detail: String, carriers: [ConfigCarrier]) -> ParsedConfig {
        ParsedConfig(kind: .unknown, config: VodConfig(issues: [.init(.undecodable, detail)]), carriers: carriers)
    }

    // MARK: - Address resolution

    /// Resolves every address in `config` against `base`.
    ///
    /// Only values that are relative by syntax are touched (`./`, `../`, `//`), plus bare paths
    /// in fields that are certainly addresses (jars, icons, depots); free text such as an XBPQ
    /// `ext` is left alone.
    static func absolutize(_ config: VodConfig, base: ConfigBase?) -> VodConfig {
        var config = config
        guard let base else { return config }
        config.spider = base.resolve(config.spider, policy: .path)
        config.wallpaper = base.resolve(config.wallpaper, policy: .address)
        config.logo = base.resolve(config.logo, policy: .address)
        config.danmaku = base.resolve(config.danmaku)
        config.depots = config.depots.map { depot in
            var depot = depot
            depot.url = base.resolve(depot.url, policy: .address) ?? depot.url
            depot.icon = base.resolve(depot.icon, policy: .address)
            return depot
        }
        config.sites = config.sites.map { site in
            var site = site
            let scriptPath = site.isJavaScriptSpider || site.isPythonSpider
            site.api = base.resolve(site.api, policy: scriptPath ? .path : .explicitOnly) ?? site.api
            site.ext = resolveExt(site.ext, base: base)
            site.playUrl = parserAddress(site.playUrl, base: base)
            site.jar = base.resolve(site.jar, policy: .path)
            site.icon = base.resolve(site.icon, policy: .address) ?? ""
            site.logo = base.resolve(site.logo, policy: .address) ?? ""
            site.click = base.resolve(site.click) ?? ""
            return site
        }
        config.parses = config.parses.map { parse in
            var parse = parse
            parse.url = parserAddress(parse.url, base: base)
            return parse
        }
        config.lives = config.lives.map { live in
            var live = live
            live.url = base.resolve(live.url) ?? ""
            live.logo = base.resolve(live.logo, policy: .address)
            live.epg = base.resolve(live.epg)
            return live
        }
        return config
    }

    /// Headers set on the subscription apply to every site that does not set its own.
    static func applyingDefaultHeaders(_ config: VodConfig) -> VodConfig {
        var config = config
        let defaults = config.header
        guard !defaults.isEmpty else { return config }
        config.sites = config.sites.map { site in
            var site = site
            site.header.merge(defaults, policy: .fillMissingKeys, valuePolicy: .allowNonASCII)
            return site
        }
        return config
    }

    /// A parser address, which may be prefixed with `json:`; the address behind the prefix is resolved.
    static func parserAddress(_ value: String, base: ConfigBase) -> String {
        if value.hasPrefix("json:") {
            let inner = String(value.dropFirst(5))
            return "json:" + (base.resolve(inner) ?? inner)
        }
        return base.resolve(value) ?? value
    }

    private static let scriptAddressKeys: Set<String> = ["userScript", "userScriptUrl", "script", "scriptUrl"]

    /// A site's `ext`: a JSON object or array has only its script-address members resolved, a
    /// plain string is treated like any other address.
    static func resolveExt(_ ext: String?, base: ConfigBase) -> String? {
        guard let ext, !ext.trimmingWhitespace.isEmpty else { return ext }
        if let value = LenientJSON.optional(ext) {
            switch value {
            case .object, .array: return resolveExtValue(value, key: nil, base: base).rendered
            case .null, .bool, .int, .double, .string: break
            }
        }
        return base.resolve(ext)
    }

    private static func resolveExtValue(_ value: JSONValue, key: String?, base: ConfigBase) -> JSONValue {
        switch value {
        case .string(let text):
            guard let key, scriptAddressKeys.contains(key) else { return value }
            return .string(base.resolve(text, policy: .path) ?? text)
        case .array(let items):
            return .array(items.map { resolveExtValue($0, key: nil, base: base) })
        case .object(let members):
            return .object(
                Dictionary(
                    uniqueKeysWithValues: members.map { ($0.key, resolveExtValue($0.value, key: $0.key, base: base)) }))
        case .null, .bool, .int, .double:
            return value
        }
    }
}
