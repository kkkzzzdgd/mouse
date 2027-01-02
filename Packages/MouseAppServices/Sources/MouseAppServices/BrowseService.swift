import Foundation
import MouseCms
import MouseModels
import MouseNetworking
import MousePersistence
/// Bridges `SearchAggregator` to `CMSClient`.
import MouseSearch

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Facade for CMS browsing, aggregated search and GRDB-backed history/favorites.
public struct CMSPerformingAdapter: SiteSearchPerforming {
    private let transport: any CMSTransport

    public init(transport: any CMSTransport) {
        self.transport = transport
    }

    public func search(site: Site, keyword: String, page: Int, token: SearchCancelToken) async throws -> [VodItem] {
        if token.isCancelled { throw CancellationError() }
        var headers = CMSClient.defaultHeaders
        for name in site.header.names {
            if let value = site.header[name] { headers.set(value, for: name) }
        }
        let client = CMSClient(transport: transport, headers: headers)
        let result = try await client.search(site, keyword: keyword, page: page)
        return result.list
    }
}
public final class BrowseService: @unchecked Sendable {
    public let database: AppDatabase
    private let transport: URLSessionTransport

    public init(database: AppDatabase, session: URLSession? = nil) {
        self.database = database
        self.transport = URLSessionTransport(session: session, timeout: 15)
    }

    public func home(_ site: Site) async throws -> VodPageResult {
        try await client(for: site).home(site)
    }

    public func category(_ site: Site, id: String, page: Int, filters: [String: String] = [:]) async throws
        -> VodPageResult
    {
        try await client(for: site).category(site, id: id, page: page, filters: filters)
    }

    public func detail(_ site: Site, id: String) async throws -> VodDetail {
        try await client(for: site).detail(site, id: id)
    }

    public func aggregator() -> SearchAggregator {
        SearchAggregator(
            performer: CMSPerformingAdapter(transport: transport),
            cmsConcurrency: 12, spiderConcurrency: 1, siteTimeout: 15, spiderTimeout: 30)
    }

    private func client(for site: Site) -> CMSClient {
        var headers = CMSClient.defaultHeaders
        for name in site.header.names {
            if let value = site.header[name] { headers.set(value, for: name) }
        }
        return CMSClient(transport: transport, headers: headers)
    }

    // MARK: - History & Favorites

    public func historyEntries() async throws -> [HistoryEntry] {
        try await database.history.entries(limit: 100)
    }

    public func recordHistory(detail: VodDetail, site: Site) async throws {
        let entry = HistoryEntry(
            siteKey: site.key.rawValue, vodID: detail.item.id, name: detail.item.name,
            pic: detail.item.pic, remarks: detail.item.remarks ?? "",
            typeName: detail.item.typeName ?? "", playFrom: detail.sources.first?.flag ?? "",
            episodeIndex: 0, episodeName: detail.sources.first?.episodes.first?.name ?? "",
            updatedAt: Date())
        try await database.history.record(entry)
    }

    public func isFavorite(siteKey: String, vodID: String) async throws -> Bool {
        try await database.favorites.contains(siteKey: siteKey, vodID: vodID)
    }

    public func toggleFavorite(detail: VodDetail, siteKey: String) async throws -> Bool {
        let currently = try await database.favorites.contains(siteKey: siteKey, vodID: detail.item.id)
        if currently {
            try await database.favorites.remove(siteKey: siteKey, vodID: detail.item.id)
            return false
        } else {
            let entry = FavoriteEntry(
                siteKey: siteKey, vodID: detail.item.id, name: detail.item.name,
                pic: detail.item.pic, remarks: detail.item.remarks ?? "",
                year: detail.item.year ?? "", typeName: detail.item.typeName ?? "", addedAt: Date())
            try await database.favorites.add(entry)
            return true
        }
    }

    public func favoriteItems() async throws -> [FavoriteEntry] {
        try await database.favorites.entries(limit: 200)
    }
}
