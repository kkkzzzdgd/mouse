/// A category of a site, as its home response lists it.
public struct VodCategory: Sendable, Hashable, Codable {
    public var id: String
    public var name: String
    /// Filter flags the site declares for the category (`type_flag`); raw text, rarely used.
    public var flag: String?

    public init(id: String, name: String, flag: String? = nil) {
        self.id = id
        self.name = name
        self.flag = flag
    }

    /// Reads `type_id` / `type_name` with the shorter aliases (`id`, `name`, `tid`, `tname`,
    /// `class_id`, `class_name`); `nil` when either part is missing.
    public init?(json: JSONValue) {
        func text(_ keys: String...) -> String? {
            for key in keys {
                if let value = json[key].stringValue?.trimmingWhitespace, !value.isEmpty { return value }
            }
            return nil
        }
        guard let id = text("type_id", "id", "class_id", "tid"),
            let name = text("type_name", "name", "class_name", "tname")
        else {
            return nil
        }
        self.init(id: id, name: name, flag: text("type_flag", "flag"))
    }
}

/// One choice of a filter: what is shown (`n`) and what goes back to the site (`v`).
public struct VodFilterOption: Sendable, Hashable, Codable {
    public var name: String
    /// Sent back verbatim; it may be a path fragment or a percent-encoded string.
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// A filter group of a category (`key`, `name`, `value`); one option is chosen at a time.
public struct VodFilter: Sendable, Hashable, Codable {
    public var key: String
    public var name: String
    public var options: [VodFilterOption]

    public init(key: String, name: String, options: [VodFilterOption]) {
        self.key = key
        self.name = name
        self.options = options
    }

    /// Reads a group.
    ///
    /// `nil` without a `key` or without any usable option. A missing `name` falls back to the
    /// key, a missing option `n` to its `v`.
    public init?(json: JSONValue) {
        guard let key = json["key"].stringValue?.trimmingWhitespace, !key.isEmpty,
            let rawOptions = json["value"].arrayValue
        else { return nil }
        let options = rawOptions.compactMap { option -> VodFilterOption? in
            let value = option["v"].stringValue ?? ""
            let name = option["n"].stringValue ?? ""
            let label = name.trimmingWhitespace.isEmpty ? value : name
            guard !label.trimmingWhitespace.isEmpty else { return nil }
            return VodFilterOption(name: label, value: value)
        }
        guard !options.isEmpty else { return nil }
        let name = json["name"].stringValue?.trimmingWhitespace ?? ""
        self.init(key: key, name: name.isEmpty ? key : name, options: options)
    }
}

/// One page of a listing, search or home response.
public struct VodPageResult: Sendable, Hashable {
    /// 1-based page number the site reported.
    public var page: Int
    public var pageCount: Int
    public var total: Int
    public var pageSize: Int
    /// Categories; only home responses carry them.
    public var categories: [VodCategory]
    public var list: [VodItem]
    /// Filters by category id; only home responses carry them.
    public var filters: [String: [VodFilter]]
    /// Icon the home response declared for the site, when it did.
    public var siteIcon: String?

    public init(
        page: Int = 1,
        pageCount: Int = 1,
        total: Int = 0,
        pageSize: Int = 20,
        categories: [VodCategory] = [],
        list: [VodItem] = [],
        filters: [String: [VodFilter]] = [:],
        siteIcon: String? = nil
    ) {
        self.page = page
        self.pageCount = pageCount
        self.total = total
        self.pageSize = pageSize
        self.categories = categories
        self.list = list
        self.filters = filters
        self.siteIcon = siteIcon
    }

    public static let empty = VodPageResult()

    /// Whether the site reported further pages.
    public var hasMore: Bool {
        page < pageCount
    }

    /// Reads the MacCMS JSON envelope (`list`, `class`, `page`, `pagecount`, …).
    ///
    /// The alternate list and category keys type-4 interfaces use (`data`, `items`, `results`,
    /// `types`, `classes`, `categories`) are accepted too, and a top-level array is the list itself.
    public init(json: JSONValue, siteKey: SiteKey? = nil, siteName: String? = nil) {
        let envelope: JSONValue = json.objectValue == nil ? .object(["list": json]) : json
        let listKey = ["list", "data", "items", "results"].first { envelope[$0].arrayValue != nil }
        let classKey = ["class", "types", "classes", "categories"].first { envelope[$0].arrayValue != nil }
        let list = (listKey.flatMap { envelope[$0].arrayValue } ?? []).compactMap { entry -> VodItem? in
            guard entry.objectValue != nil else { return nil }
            var item = VodItem(json: entry)
            item.siteKey = item.siteKey ?? siteKey
            item.siteName = item.siteName ?? siteName
            return item
        }
        self.init(
            page: envelope["page"].intValue(or: 1),
            pageCount: envelope["pagecount"].intValue(or: 1),
            total: envelope["total"].intValue(or: list.count),
            pageSize: envelope["limit"].intValue(or: 20),
            categories: (classKey.flatMap { envelope[$0].arrayValue } ?? []).compactMap(VodCategory.init(json:)),
            list: list,
            filters: VodFilter.groups(envelope["filters"])
        )
    }

    /// The result with `card`'s missing posters filled from `details` (by id).
    public func fillingPosters(from details: [VodItem]) -> VodPageResult {
        let posters = Dictionary(
            details.compactMap { item in item.pic.isEmpty ? nil : (item.id, item.pic) },
            uniquingKeysWith: { first, _ in first })
        guard !posters.isEmpty else { return self }
        var filled = self
        filled.list = list.map { item in
            guard item.pic.isEmpty, let pic = posters[item.id] else { return item }
            var item = item
            item.pic = pic
            return item
        }
        return filled
    }

    /// The result restricted to `categories`, when the site declares a subset and the
    /// response uses names from it.
    public func restricted(toCategories allowed: [String]) -> VodPageResult {
        guard !allowed.isEmpty, !categories.isEmpty else { return self }
        let allowed = Set(allowed)
        let kept = categories.filter { allowed.contains($0.name) }
        guard !kept.isEmpty else { return self }
        var restricted = self
        restricted.categories = kept
        return restricted
    }
}

extension VodFilter {
    /// Reads the `filters` object of a home response: category id to its groups.
    ///
    /// A category's value is a group or an array of groups; categories without a usable group
    /// are left out.
    public static func groups(_ json: JSONValue) -> [String: [VodFilter]] {
        guard let members = json.objectValue else { return [:] }
        var groups: [String: [VodFilter]] = [:]
        for (id, raw) in members {
            let rawGroups = raw.arrayValue ?? [raw]
            let filters = rawGroups.compactMap(VodFilter.init(json:))
            if !id.isEmpty, !filters.isEmpty { groups[id] = filters }
        }
        return groups
    }
}
