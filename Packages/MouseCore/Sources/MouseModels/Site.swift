/// One `sites[]` entry of a subscription.
///
/// Construction is lenient the way the ecosystem is: booleans accept `0/1/"1"/true`, `ext` may be a
/// string, object or array, and an entry without `key`, `type` or `api` is skipped by the caller.
public struct Site: Sendable, Hashable, Codable {
    public var key: SiteKey
    public var name: String
    public var type: SiteType
    public var api: String
    public var searchable: Bool
    public var quickSearch: Bool
    public var changeable: Bool
    public var filterable: Bool
    public var playUrl: String
    /// Spider arguments.
    ///
    /// Objects and arrays are stored as JSON text, the form spiders expect.
    public var ext: String?
    /// Spider jar for this site; falls back to the subscription's `spider` when absent.
    public var jar: String?
    public var playerType: Int
    public var categories: [String]
    /// Per-site timeout in seconds as declared; `nil` means "use the default".
    public var timeout: Int?
    /// Selector or script evaluated in the sniffing web view after the page loads.
    public var click: String
    public var style: String
    public var icon: String
    public var logo: String
    public var hide: Bool
    public var danmaku: Bool
    public var header: HTTPHeaders

    public init(
        key: SiteKey,
        name: String? = nil,
        type: SiteType,
        api: String,
        searchable: Bool = true,
        quickSearch: Bool = true,
        changeable: Bool = true,
        filterable: Bool = true,
        playUrl: String = "",
        ext: String? = nil,
        jar: String? = nil,
        playerType: Int = -1,
        categories: [String] = [],
        timeout: Int? = nil,
        click: String = "",
        style: String = "",
        icon: String = "",
        logo: String = "",
        hide: Bool = false,
        danmaku: Bool = true,
        header: HTTPHeaders = HTTPHeaders()
    ) {
        self.key = key
        self.name = name ?? key.rawValue
        self.type = type
        self.api = api
        self.searchable = searchable
        self.quickSearch = quickSearch
        self.changeable = changeable
        self.filterable = filterable
        self.playUrl = playUrl
        self.ext = ext
        self.jar = jar
        self.playerType = playerType
        self.categories = categories
        self.timeout = timeout
        self.click = click
        self.style = style
        self.icon = icon
        self.logo = logo
        self.hide = hide
        self.danmaku = danmaku
        self.header = header
    }

    /// Parses a `sites[]` entry.
    ///
    /// `nil` when `type` or `api` is missing or blank. A missing `key` falls back to the api so the
    /// entry can still be told apart; the caller makes keys unique.
    public init?(json: JSONValue, defaultSpider: String? = nil) {
        guard json["type"].intValue != nil,
            let api = json["api"].stringValue?.trimmingWhitespace, !api.isEmpty
        else { return nil }
        let type = SiteType(rawValue: json["type"].intValue ?? 0)
        let name = json["name"].stringValue?.trimmingWhitespace ?? ""
        let key = json["key"].stringValue?.trimmingWhitespace ?? ""
        let keyText = key.isEmpty ? api : key
        let rawJar = json["jar"].stringValue?.trimmingWhitespace
        let ext: String?
        switch json["ext"] {
        case .null: ext = nil
        case .string(let text): ext = text
        case let value: ext = value.rendered
        }
        self.init(
            key: SiteKey(keyText),
            name: name.isEmpty ? nil : name,
            type: type,
            api: api,
            searchable: json["searchable"].boolValue(or: true),
            quickSearch: json["quickSearch"].boolValue(or: true),
            changeable: json["changeable"].boolValue(or: true),
            filterable: key.hasPrefix("py_") ? true : json["filterable"].boolValue(or: true),
            playUrl: json["playUrl"].stringValue ?? "",
            ext: ext,
            jar: (rawJar?.isEmpty == false) ? rawJar : defaultSpider,
            playerType: json["playerType"].intValue(or: -1),
            categories: json["categories"].stringArrayValue,
            timeout: json["timeout"].intValue.flatMap { $0 > 0 ? $0 : nil },
            click: json["click"].stringValue ?? "",
            style: json["style"].stringValue ?? "",
            icon: json["icon"].stringValue ?? "",
            logo: json["logo"].stringValue ?? "",
            hide: json["hide"].boolValue ?? false,
            danmaku: json["danmaku"].boolValue(or: true),
            header: HTTPHeaders(headerObject: json["header"])
        )
    }

    /// Whether content is produced by a spider rather than a plain HTTP interface.
    public var usesSpider: Bool {
        if type == .spider { return true }
        guard type != .extendedCMS else { return false }
        return isJavaScriptSpider || isPythonSpider || isJarSpider
    }

    /// `csp_*` class name, or a jar path (the class is then named by `ext`).
    public var isJarSpider: Bool {
        api.hasPrefix("csp_") || apiPath.lowercased().hasSuffix(".jar")
    }

    /// A `.js` script address (`drpy2.min.js;md5;…`, `spider.js?v=3`, …).
    public var isJavaScriptSpider: Bool {
        apiPath.lowercased().hasSuffix(".js")
    }

    /// `py_*` class name or a `.py` script address.
    public var isPythonSpider: Bool {
        api.hasPrefix("py_") || apiPath.lowercased().hasSuffix(".py")
    }

    /// `api` without the `;md5;…`, query and fragment suffixes that often follow the script name.
    private var apiPath: String {
        if let end = api.firstIndex(where: { $0 == ";" || $0 == "?" || $0 == "#" }) {
            return String(api[..<end])
        }
        return api
    }

    /// `ext` parsed as JSON when it holds an object or array; `nil` otherwise.
    public var extJSON: JSONValue? {
        guard let ext, let value = LenientJSON.optional(ext) else { return nil }
        switch value {
        case .object, .array: return value
        default: return nil
        }
    }
}

extension HTTPHeaders {
    /// `header` members: an object of scalar values (numbers are stringified, nested values dropped).
    init(headerObject json: JSONValue) {
        self.init()
        guard let members = json.objectValue else { return }
        for (name, value) in members.sorted(by: { $0.key < $1.key }) {
            if let text = value.stringValue {
                add(text, for: HTTPHeaders.Name(name), policy: .allowNonASCII)
            }
        }
    }
}

extension String {
    /// Without surrounding ASCII whitespace and newlines.
    public var trimmingWhitespace: String {
        var start = startIndex
        var end = endIndex
        while start < end, self[start].isASCIIWhitespace { start = index(after: start) }
        while end > start, self[index(before: end)].isASCIIWhitespace { end = index(before: end) }
        return String(self[start..<end])
    }
}

extension Character {
    fileprivate var isASCIIWhitespace: Bool {
        self == " " || self == "\t" || self == "\n" || self == "\r"
    }
}
