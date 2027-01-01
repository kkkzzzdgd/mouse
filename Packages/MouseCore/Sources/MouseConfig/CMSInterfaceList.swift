import MouseModels

/// A top-level JSON array of collection-site interfaces, each `{api, apiType, name}`.
///
/// This is the format interface lists are shared in; it carries nothing but the sites, so the
/// result is a subscription without parses, lives or rules.
public enum CMSInterfaceList {
    /// The sites described by `items`, or `nil` when the array is not such a list.
    public static func sites(from items: [JSONValue]) -> [Site]? {
        var sites: [Site] = []
        var usedKeys = Set<SiteKey>()
        for item in items {
            guard item.objectValue != nil,
                let api = item["api"].stringValue?.trimmingWhitespace,
                ["http", "https"].contains(URIReference(api).scheme)
            else { continue }
            // Interfaces carry `apiType` or `name`; anything else with an `api` is not one of them.
            guard item.objectValue?["apiType"] != nil || item.objectValue?["name"] != nil else { continue }
            let name = item["name"].stringValue?.trimmingWhitespace ?? ""
            let apiType = item["apiType"].stringValue?.trimmingWhitespace.lowercased() ?? ""
            let host = URIReference(api).host ?? ""
            let keyText = keyBase(api: api, host: host)
            sites.append(
                Site(
                    key: uniqueKey(keyText, used: &usedKeys),
                    name: name.isEmpty ? (host.isEmpty ? api : host) : name,
                    type: apiType == "xml" ? .xmlCMS : .jsonCMS,
                    api: api
                ))
        }
        return sites.isEmpty ? nil : sites
    }

    /// The host without its `www.`, which is what the sites end up being known by.
    private static func keyBase(api: String, host: String) -> String {
        guard !host.isEmpty else { return api }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private static func uniqueKey(_ base: String, used: inout Set<SiteKey>) -> SiteKey {
        var candidate = SiteKey(base)
        var serial = 2
        while !used.insert(candidate).inserted {
            candidate = SiteKey("\(base)-\(serial)")
            serial += 1
        }
        return candidate
    }
}
