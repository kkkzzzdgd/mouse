import MouseModels

/// Turns collection-site responses into models, whatever their format.
public enum CMSResponseParser {
    /// The JSON behind a response body.
    ///
    /// Feeds misbehave in a handful of well-known ways, all tolerated here: a BOM, a JSONP
    /// wrapper, HTML-escaped quotes, or the JSON embedded in an error page.
    public static func json(_ body: String) -> JSONValue? {
        let trimmed = String(preparing(body)).trimmingWhitespace
        guard !trimmed.isEmpty else { return nil }
        var candidates = [trimmed]
        if trimmed.contains("&quot;") { candidates.append(XMLDocument.decodeEntities(trimmed)) }
        for candidate in candidates {
            if let value = LenientJSON.optional(candidate) { return value }
            if let open = candidate.firstIndex(of: "("), let close = candidate.lastIndex(of: ")"), open < close,
                let value = LenientJSON.optional(String(candidate[candidate.index(after: open)..<close]))
            {
                return value
            }
            for (open, close) in [("{", "}"), ("[", "]")] {
                if let start = candidate.firstIndex(of: Character(open)),
                    let end = candidate.lastIndex(of: Character(close)), start < end,
                    let value = LenientJSON.optional(String(candidate[start...end]))
                {
                    return value
                }
            }
        }
        return nil
    }

    /// A list page (home, category, search); empty when the body holds nothing usable.
    public static func page(_ body: String, site: Site) -> VodPageResult {
        if let value = json(body) {
            var result = VodPageResult(json: value, siteKey: site.key, siteName: site.name)
            result.siteIcon = siteIcon(in: value)
            return result
        }
        if let root = rootElement(body) {
            return page(root, site: site)
        }
        return .empty
    }

    /// The detail record of a response; `nil` when there is none.
    public static func detail(_ body: String, site: Site) -> VodDetail? {
        if let value = json(body), let record = listRecords(in: value).first {
            var detail = VodDetail(json: record)
            detail.item.siteKey = detail.item.siteKey ?? site.key
            detail.item.siteName = detail.item.siteName ?? site.name
            return detail
        }
        if let root = rootElement(body), let video = listElement(root).first(named: "video") {
            return detail(video, site: site)
        }
        return nil
    }

    // MARK: - JSON

    /// The rows of a list envelope, whatever key they came under; a top-level array is itself the list.
    static func listRecords(in value: JSONValue) -> [JSONValue] {
        if value.objectValue == nil { return value.arrayValue ?? [] }
        for key in ["list", "data", "items", "results"] {
            if let items = value[key].arrayValue { return items }
        }
        return []
    }

    private static func siteIcon(in value: JSONValue) -> String? {
        guard let icon = value["siteicon"].stringValue?.trimmingWhitespace,
            icon.hasPrefix("http://") || icon.hasPrefix("https://")
        else { return nil }
        return icon
    }

    // MARK: - XML

    private static func preparing(_ body: String) -> Substring {
        var text = Substring(body)
        if text.first == "\u{FEFF}" { text = text.dropFirst() }
        return text
    }

    private static func rootElement(_ body: String) -> XMLNode? {
        let trimmed = String(preparing(body)).trimmingWhitespace
        guard trimmed.hasPrefix("<") else { return nil }
        return XMLDocument.parse(trimmed)
    }

    private static func listElement(_ root: XMLNode) -> XMLNode {
        root.first(named: "list") ?? root
    }

    private static func page(_ root: XMLNode, site: Site) -> VodPageResult {
        let list = listElement(root)
        let items = list.all(named: "video").compactMap { record(in: $0)?.item }
        let classNode = list.first(named: "class") ?? list.first(named: "classes")
        let categories = classNode?.all(named: "ty").compactMap(VodCategory.init(xml:)) ?? []
        return VodPageResult(
            page: number(in: list, "page") ?? 1,
            pageCount: number(in: list, "pagecount") ?? 1,
            total: number(in: list, "total") ?? number(in: list, "recordcount") ?? items.count,
            pageSize: number(in: list, "pagesize") ?? 20,
            categories: categories,
            list: items.map { item in
                var item = item
                item.siteKey = item.siteKey ?? site.key
                item.siteName = item.siteName ?? site.name
                return item
            }
        )
    }

    private static func detail(_ video: XMLNode, site: Site) -> VodDetail? {
        guard let record = record(in: video) else { return nil }
        var item = record.item
        item.siteKey = item.siteKey ?? site.key
        item.siteName = item.siteName ?? site.name
        return VodDetail(item: item, sources: record.sources)
    }

    /// Pagination numbers sit on `<list>` as attributes, or inside it as elements.
    private static func number(in list: XMLNode, _ name: String) -> Int? {
        if let attribute = list.attribute(name) { return Int(attribute.trimmingWhitespace) }
        if let element = list.first(named: name) { return Int(element.text.trimmingWhitespace) }
        return nil
    }

    /// The item fields of a `<video>` and, when it has a `<dl>`, its lines.
    ///
    /// Detail feeds wrap the fields in `<last id="…">`; list feeds put them directly under
    /// `<video>`. Either way, the id may be an element or an attribute.
    private static func record(in video: XMLNode) -> (item: VodItem, sources: [PlayFrom])? {
        let fields = video.first(named: "last").flatMap { $0.children.isEmpty ? nil : $0 } ?? video
        let id = nonEmpty(fields.text(of: "id")) ?? video.attribute("id") ?? fields.attribute("id") ?? ""
        let name = fields.text(of: "name")
        guard !id.isEmpty || !name.isEmpty else { return nil }
        let sources =
            (fields.first(named: "dl") ?? video.first(named: "dl")).map { definitionList in
                definitionList.all(named: "dd").compactMap { definitionEntry -> PlayFrom? in
                    let episodes = PlayURL.episodes(from: definitionEntry.text)
                    guard !episodes.isEmpty else { return nil }
                    return PlayFrom(
                        flag: definitionEntry.attribute("flag") ?? definitionEntry.text(of: "flag"), episodes: episodes)
                }
            } ?? []
        let item = VodItem(
            id: id,
            name: name,
            pic: fields.text(of: "pic"),
            remarks: nonEmpty(fields.text(of: "note"))
                ?? nonEmpty(fields.text(of: "state")).flatMap { state in
                    state.allSatisfy(\.isNumber) ? nil : state
                },
            year: nonEmpty(fields.text(of: "year")),
            area: nonEmpty(fields.text(of: "area")),
            actor: nonEmpty(fields.text(of: "actor")),
            director: nonEmpty(fields.text(of: "director")),
            content: nonEmpty(fields.text(of: "des")),
            typeName: nonEmpty(fields.text(of: "type")),
            doubanID: VodItem.validDoubanID(
                nonEmpty(fields.text(of: "vod_douban_id")) ?? nonEmpty(fields.text(of: "douban_id"))),
            tag: nonEmpty(fields.text(of: "tag")),
            action: nonEmpty(fields.text(of: "action"))
        )
        return (item, sources)
    }

    private static func nonEmpty(_ text: String) -> String? {
        let trimmed = text.trimmingWhitespace
        return trimmed.isEmpty ? nil : trimmed
    }
}

extension VodCategory {
    /// A `<class>` entry: `<ty id="1">电影</ty>`.
    init?(xml node: XMLNode) {
        guard let id = node.attribute("id") ?? node.attribute("tid"), !id.isEmpty, !node.text.isEmpty else {
            return nil
        }
        self.init(id: id, name: node.text)
    }
}
