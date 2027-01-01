import MouseModels

/// Speaks the MacCMS protocol to a site's HTTP endpoint.
///
/// Sites implement the protocol loosely, so every operation is a small chain of fallbacks:
/// if the standard request comes back empty, the other spellings the ecosystem settled on are
/// tried in turn. All of them are plain GETs, so the chain is cheap and side-effect free.
public struct CMSClient: Sendable {
    public static let defaultUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) "
        + "Chrome/128.0.0.0 Safari/537.36"

    public var transport: any CMSTransport
    /// Headers sent to every site; a site's own headers take precedence.
    public var headers: HTTPHeaders

    public init(transport: any CMSTransport, headers: HTTPHeaders = CMSClient.defaultHeaders) {
        self.transport = transport
        self.headers = headers
    }

    public static var defaultHeaders: HTTPHeaders {
        var headers = HTTPHeaders()
        headers.set(defaultUserAgent, for: .userAgent)
        headers.set("application/json, text/xml, application/xml, text/html, */*", for: .accept)
        return headers
    }

    // MARK: - Site facts

    /// The HTTP endpoint a site serves the protocol on.
    ///
    /// Usually the `api`; a `csp_*` site whose `ext` is an address (or a JSON naming one under
    /// `url`, `api` or `site`) is really an endpoint too. `nil` for sites that need a spider.
    public static func endpoint(for site: Site) -> String? {
        let api = site.api.trimmingWhitespace
        if isHTTP(api) { return api }
        if site.type == .extendedCMS { return nil }
        guard let ext = site.ext?.trimmingWhitespace, !ext.isEmpty else { return nil }
        if isHTTP(ext) { return ext }
        if ext.hasPrefix("{"), let object = LenientJSON.optional(ext)?.objectValue {
            return ["url", "api", "site"].lazy.map { object[$0]?.stringValue ?? "" }.first(where: isHTTP)
        }
        return nil
    }

    /// The `extend` query parameter the site expects.
    ///
    /// Type-4 sites take their whole `ext`; the others only when it is not an address (an
    /// address there means the endpoint, see ``endpoint(for:)``).
    public static func extendParameter(for site: Site) -> String? {
        guard let ext = site.ext?.trimmingWhitespace, !ext.isEmpty else { return nil }
        if site.type == .extendedCMS { return site.ext }
        return isHTTP(ext) ? nil : ext
    }

    /// Whether the site can be driven by this client at all.
    public static func supports(_ site: Site) -> Bool {
        endpoint(for: site) != nil
    }

    // MARK: - Operations

    /// The site's categories, their filters and its front page.
    public func home(_ site: Site) async throws -> VodPageResult {
        guard let endpoint = Self.endpoint(for: site) else { throw CMSError.noEndpoint(site.key.rawValue) }
        let extendQuery = Self.extendParameter(for: site).map { [("extend", $0)] } ?? []
        var query: [(String, String)] = []
        if site.type == .extendedCMS { query.append(("filter", "1")) }
        query += extendQuery
        var result = try await page(endpoint, site, query)
        if result.categories.isEmpty, result.list.isEmpty, site.type != .extendedCMS {
            try checkCancellation()
            query = [("ac", "videolist"), ("pg", "1")] + extendQuery
            result = try await page(endpoint, site, query, keeping: result)
        }
        if result.categories.isEmpty, result.list.isEmpty, site.type == .jsonCMS {
            try checkCancellation()
            query = [("ac", "detail"), ("pg", "1")] + extendQuery
            result = try await page(endpoint, site, query, keeping: result)
        }
        return result.restricted(toCategories: site.categories)
    }

    /// One page of a category, narrowed by `filters` (`key` to option value).
    public func category(_ site: Site, id: String, page number: Int, filters: [String: String] = [:]) async throws
        -> VodPageResult
    {
        guard let endpoint = Self.endpoint(for: site) else { throw CMSError.noEndpoint(site.key.rawValue) }
        let extendQuery = Self.extendParameter(for: site).map { [("extend", $0)] } ?? []
        let filterJSON = filters.isEmpty ? "{}" : JSONValue.object(filters.mapValues(JSONValue.string)).rendered
        var query: [(String, String)] = [("ac", Self.action(site)), ("t", id), ("pg", String(max(number, 1)))]
        query += extendQuery
        if site.type == .jsonCMS, !filters.isEmpty { query.append(("f", filterJSON)) }
        if site.type == .extendedCMS {
            query.append(("filter", "true"))
            query.append(("ext", Base64.encode(Array(filterJSON.utf8))))
        }
        var result = try await page(endpoint, site, query)
        if result.list.isEmpty, site.type == .jsonCMS {
            try checkCancellation()
            query = query.map { $0.0 == "ac" ? ("ac", "videolist") : $0 }
            result = try await page(endpoint, site, query)
        }
        if result.list.isEmpty, site.type != .extendedCMS {
            try checkCancellation()
            result = try await page(endpoint, site, query.filter { $0.0 != "ac" })
        }
        return result
    }

    /// A title's lines and episodes; ``VodDetail/fillingGaps(from:)`` completes it from the card.
    public func detail(_ site: Site, id: String) async throws -> VodDetail {
        guard let endpoint = Self.endpoint(for: site) else { throw CMSError.noEndpoint(site.key.rawValue) }
        let extendQuery = Self.extendParameter(for: site).map { [("extend", $0)] } ?? []
        var query: [(String, String)] = [("ac", Self.action(site)), ("ids", id)]
        query += extendQuery
        var body = try await get(endpoint, site, query)
        var detail = CMSResponseParser.detail(body, site: site)
        if detail == nil, site.type != .extendedCMS {
            try checkCancellation()
            query = [("ac", "detail"), ("id", id)] + extendQuery
            body = try await get(endpoint, site, query)
            detail = CMSResponseParser.detail(body, site: site)
        }
        guard let detail else { throw CMSError.notFound(id) }
        return detail
    }

    /// A page of search results.
    public func search(_ site: Site, keyword: String, page number: Int = 1) async throws -> VodPageResult {
        let keyword = keyword.trimmingWhitespace
        guard !keyword.isEmpty else { return .empty }
        guard let endpoint = Self.endpoint(for: site) else { throw CMSError.noEndpoint(site.key.rawValue) }
        let extendQuery = Self.extendParameter(for: site).map { [("extend", $0)] } ?? []
        let page = String(max(number, 1))
        var query: [(String, String)] = [("wd", keyword), ("pg", page)]
        if site.type == .extendedCMS { query.append(("quick", "false")) }
        query += extendQuery
        var result = try await self.page(endpoint, site, query)
        if result.list.isEmpty, site.type != .extendedCMS {
            try checkCancellation()
            query = [("ac", Self.action(site)), ("wd", keyword), ("pg", page)] + extendQuery
            result = try await self.page(endpoint, site, query)
        }
        if result.list.isEmpty, site.type == .jsonCMS {
            try checkCancellation()
            query = [("ac", "videolist"), ("wd", keyword), ("pg", page)] + extendQuery
            result = try await self.page(endpoint, site, query)
        }
        // Search results often list without posters; one more request fills them in.
        if site.type != .extendedCMS, result.list.contains(where: { $0.pic.isEmpty }) {
            try checkCancellation()
            let ids = result.list.filter { $0.pic.isEmpty }.prefix(20).map(\.id).joined(separator: ",")
            query = [("ac", Self.action(site)), ("ids", ids)] + extendQuery
            if let body = try? await get(endpoint, site, query) {
                result = result.fillingPosters(from: CMSResponseParser.page(body, site: site).list)
            }
        }
        return result
    }

    /// Asks a type-4 site to resolve an episode to a media address.
    public func play(_ site: Site, flag: String, id: String) async throws -> PlayResult {
        guard site.type == .extendedCMS, let endpoint = Self.endpoint(for: site) else {
            throw CMSError.noEndpoint(site.key.rawValue)
        }
        var query: [(String, String)] = [("play", id), ("flag", flag)]
        query += Self.extendParameter(for: site).map { [("extend", $0)] } ?? []
        let body = try await get(endpoint, site, query)
        guard let result = PlayResult(body: body) else { throw CMSError.notFound(id) }
        return result
    }

    // MARK: - Request plumbing

    /// `videolist` is the XML spelling of the list action, `detail` the JSON one.
    private static func action(_ site: Site) -> String {
        site.type == .xmlCMS ? "videolist" : "detail"
    }

    private static func isHTTP(_ text: String) -> Bool {
        text.hasPrefix("http://") || text.hasPrefix("https://")
    }

    private func page(
        _ endpoint: String, _ site: Site, _ query: [(String, String)], keeping previous: VodPageResult? = nil
    ) async throws
        -> VodPageResult
    {
        var result = CMSResponseParser.page(try await get(endpoint, site, query), site: site)
        result.siteIcon = result.siteIcon ?? previous?.siteIcon
        return result
    }

    private func get(_ endpoint: String, _ site: Site, _ query: [(String, String)]) async throws -> String {
        var headers = self.headers
        headers.merge(site.header, policy: .overrideExisting, valuePolicy: .allowNonASCII)
        let request = CMSRequest(url: CMSURL.build(api: endpoint, query: query), headers: headers)
        do {
            return try await transport.fetch(request).body
        } catch let error as CMSError {
            throw error
        } catch is CancellationError {
            throw CMSError.cancelled
        } catch {
            throw CMSError.transport(String(describing: error))
        }
    }

    private func checkCancellation() throws {
        if Task.isCancelled { throw CMSError.cancelled }
    }
}
