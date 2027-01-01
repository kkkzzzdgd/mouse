/// A title as a site lists it: enough for a card, and to open its detail.
///
/// Field names follow the MacCMS JSON convention (`vod_*`) with the short aliases that spiders
/// and type-4 interfaces use; all of them are optional except the id, which falls back to the
/// name when a site omits both.
public struct VodItem: Sendable, Hashable, Codable {
    public var id: String
    public var name: String
    public var pic: String
    /// The note shown on a card ("更新至20集", "HD"); `note` and `state` are aliases.
    public var remarks: String?
    public var year: String?
    public var area: String?
    public var actor: String?
    public var director: String?
    /// Description; `des` is an alias.
    public var content: String?
    /// Name of the category the title belongs to (`type_name`, `type`).
    public var typeName: String?
    /// Rating text as the site shows it; `0` and `0.0` are treated as absent.
    public var score: String?
    public var doubanID: String?
    /// Site-defined tag; `folder` marks a navigable folder rather than a title.
    public var tag: String?
    /// FongMi's `vod.action`: when set, activating the item runs a site action instead of
    /// opening a detail (scan-to-login, cookie entry and similar settings live on such items).
    public var action: String?
    /// Folder target for navigable items, in whatever shape the site uses.
    public var cate: JSONValue?
    public var siteKey: SiteKey?
    public var siteName: String?

    public init(
        id: String,
        name: String,
        pic: String = "",
        remarks: String? = nil,
        year: String? = nil,
        area: String? = nil,
        actor: String? = nil,
        director: String? = nil,
        content: String? = nil,
        typeName: String? = nil,
        score: String? = nil,
        doubanID: String? = nil,
        tag: String? = nil,
        action: String? = nil,
        cate: JSONValue? = nil,
        siteKey: SiteKey? = nil,
        siteName: String? = nil
    ) {
        self.id = id
        self.name = name
        self.pic = pic
        self.remarks = remarks
        self.year = year
        self.area = area
        self.actor = actor
        self.director = director
        self.content = content
        self.typeName = typeName
        self.score = score
        self.doubanID = doubanID
        self.tag = tag
        self.action = action
        self.cate = cate
        self.siteKey = siteKey
        self.siteName = siteName
    }

    /// Reads a MacCMS-style row.
    ///
    /// Blank values are stored as `nil`.
    public init(json: JSONValue) {
        func text(_ keys: String...) -> String? {
            for key in keys {
                if let value = json[key].stringValue?.trimmingWhitespace, !value.isEmpty { return value }
            }
            return nil
        }
        let name = text("vod_name", "name") ?? ""
        let id = text("vod_id", "id") ?? (name.isEmpty ? "" : name)
        let rawScore = text("vod_score", "vod_douban_score", "score", "rating")
        let rawDouban = text("vod_douban_id", "douban_id")
        self.init(
            id: id,
            name: name,
            pic: text("vod_pic", "pic") ?? "",
            remarks: text("vod_remarks", "remarks", "note"),
            year: text("vod_year", "year"),
            area: text("vod_area", "area"),
            actor: text("vod_actor", "actor"),
            director: text("vod_director", "director"),
            content: text("vod_content", "content", "des"),
            typeName: text("type_name", "type"),
            score: (rawScore == "0" || rawScore == "0.0") ? nil : rawScore,
            doubanID: rawDouban.flatMap(Self.validDoubanID),
            tag: text("vod_tag", "tag", "vod_class"),
            action: text("action"),
            cate: json["cate"].objectValue == nil ? nil : json["cate"],
            siteKey: text("site_key").map { SiteKey($0) },
            siteName: text("site_name")
        )
    }

    /// Whether the item is navigated into like a folder instead of opened as a title.
    public var isFolder: Bool {
        tag == "folder" || cate != nil
    }

    /// Douban subject ids are 1 to 12 digits and never start with `0`.
    public static func validDoubanID(_ text: String?) -> String? {
        guard let text, (1...12).contains(text.count), text.first != "0", text.allSatisfy(\.isASCII),
            text.allSatisfy(\.isNumber)
        else {
            return nil
        }
        return text
    }
}

/// One playable entry of a line: its title and the address handed to the player or a parser.
public struct Episode: Sendable, Hashable, Codable {
    /// The title the site gave it; a number when the site listed a bare address.
    public var name: String
    public var url: String

    public init(name: String, url: String) {
        self.name = name
        self.url = url
    }
}

/// A line ("播放线路") of a title: the site's flag plus its episodes in site order.
public struct PlayFrom: Sendable, Hashable, Codable {
    /// The site's flag for the line, an entry of `vod_play_from`; empty when unnamed.
    public var flag: String
    public var episodes: [Episode]

    public init(flag: String, episodes: [Episode]) {
        self.flag = flag
        self.episodes = episodes
    }
}

/// The separators MacCMS uses in `vod_play_from` / `vod_play_url`.
public enum PlayURL {
    /// Between lines: `a.m3u8$$$b.m3u8`.
    public static let source = "$$$"
    /// Between episodes: `第1集$url#第2集$url`.
    public static let episode = "#"
    /// Between an episode title and its address: `第1集$url`.
    public static let name = "$"

    /// Splits one line's `vod_play_url` group into episodes.
    ///
    /// An entry without a title gets its 1-based position as the title; an entry with an empty
    /// address is dropped. Addresses keep any `$` they contain.
    public static func episodes(from group: String) -> [Episode] {
        var episodes: [Episode] = []
        for piece in group.splitting(on: episode) {
            let text = piece.trimmingWhitespace
            guard !text.isEmpty else { continue }
            guard let separator = text.range(of: name) else {
                episodes.append(Episode(name: "\(episodes.count + 1)", url: text))
                continue
            }
            let url = String(text[separator.upperBound...]).trimmingWhitespace
            guard !url.isEmpty else { continue }
            episodes.append(Episode(name: String(text[..<separator.lowerBound]).trimmingWhitespace, url: url))
        }
        return episodes
    }

    /// Splits `vod_play_from` and `vod_play_url` into lines, pairing them by position.
    ///
    /// Lines are kept up to the longer of the two lists, so an unnamed line still plays; a
    /// pairing with no episodes is dropped. `flag` is trimmed and may be empty.
    public static func sources(from flags: String, urls: String) -> [PlayFrom] {
        let names = flags.splitting(on: source).map(\.trimmingWhitespace)
        let groups = urls.splitting(on: source)
        var sources: [PlayFrom] = []
        for index in 0..<max(names.count, groups.count) {
            let episodes = episodes(from: index < groups.count ? groups[index] : "")
            guard !episodes.isEmpty else { continue }
            sources.append(PlayFrom(flag: index < names.count ? names[index] : "", episodes: episodes))
        }
        return sources
    }
}
