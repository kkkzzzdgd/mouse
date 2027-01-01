/// A title's detail: the listing fields plus its lines and episodes.
public struct VodDetail: Sendable, Hashable, Codable {
    public var item: VodItem
    /// Lines in site order; empty for a title the site lists without play addresses.
    public var sources: [PlayFrom]
    /// The card's poster, kept aside because detail responses often omit it.
    public var cardPic: String?

    public init(item: VodItem, sources: [PlayFrom], cardPic: String? = nil) {
        self.item = item
        self.sources = sources
        self.cardPic = cardPic
    }

    /// Reads a MacCMS-style row together with `vod_play_from` / `vod_play_url`.
    public init(json: JSONValue) {
        let item = VodItem(json: json)
        let sources = PlayURL.sources(
            from: json["vod_play_from"].stringValue ?? "", urls: json["vod_play_url"].stringValue ?? "")
        self.init(item: item, sources: sources)
    }

    /// Fills in what the detail response left blank from the card the user tapped.
    ///
    /// Some sites return only the episode list; the list row that led here still knows the
    /// name, year, cast and origin. Only blank fields are filled, and only when both describe
    /// the same title.
    public func fillingGaps(from card: VodItem) -> VodDetail {
        guard item.id == card.id, item.siteKey == card.siteKey || item.siteKey == nil else { return self }
        var filled = self
        var item = self.item
        func gap(_ detail: String, _ fallback: String) -> String {
            detail.trimmingWhitespace.isEmpty ? fallback : detail
        }
        func gap(_ detail: String?, _ fallback: String?) -> String? {
            (detail?.trimmingWhitespace.isEmpty ?? true) ? fallback : detail
        }
        item.name = gap(item.name, card.name)
        item.year = gap(item.year, card.year)
        item.typeName = gap(item.typeName, card.typeName)
        item.actor = gap(item.actor, card.actor)
        item.director = gap(item.director, card.director)
        item.remarks = gap(item.remarks, card.remarks)
        item.siteKey = gap(item.siteKey?.rawValue, card.siteKey?.rawValue).map { SiteKey($0) }
        item.siteName = gap(item.siteName, card.siteName)
        item.doubanID = item.doubanID ?? card.doubanID
        filled.item = item
        if item.pic.trimmingWhitespace.isEmpty { filled.cardPic = card.pic }
        return filled
    }

    /// The same detail with lines that list their episodes newest-first turned around.
    ///
    /// Sites disagree on episode order. When a title has few lines and the numbers in the
    /// first episode titles clearly count down, they are reversed so the list reads the way
    /// people expect; anything ambiguous is left as the site sent it.
    public func withAscendingEpisodes() -> VodDetail {
        guard sources.count <= 5 else { return self }
        var ordered = self
        ordered.sources = sources.map { line in
            var line = line
            if EpisodeNumbering.isDescending(line.episodes.map(\.name)) { line.episodes.reverse() }
            return line
        }
        return ordered
    }
}

/// Whether episode titles count up or down, decided from the numbers in the first few titles.
public enum EpisodeNumbering {
    /// The first number in `title`, or `nil` when there is none.
    public static func number(in title: String) -> Int? {
        var digits = ""
        for character in title {
            if let ascii = character.asciiValue, (48...57).contains(ascii) {
                digits.append(character)
            } else if !digits.isEmpty {
                break
            }
        }
        return digits.isEmpty ? nil : Int(digits)
    }

    /// `true` when the leading titles count down: two descending steps are seen before two
    /// ascending ones among the first seven pairs.
    public static func isDescending(_ titles: [String]) -> Bool {
        var ascending = 0
        var descending = 0
        let pairs = min(titles.count - 1, 6)
        for index in 0..<max(pairs, 0) {
            let current = number(in: titles[index]) ?? 0
            let next = number(in: titles[index + 1]) ?? 0
            if current < next {
                ascending += 1
                if ascending == 2 { return false }
            } else if current > next {
                descending += 1
                if descending == 2 { return true }
            }
        }
        return false
    }
}
