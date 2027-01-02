import Foundation

/// A subscription entry stored by the user.
import MouseConfig

import MouseModels

/// File-backed key-value storage inside a directory (on iOS: Application Support/MouseConfig).

/// Loads, caches and persists TVBox-style subscriptions (single and multi-store).
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct SubscriptionEntry: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    public var title: String
    public var address: String
    public var isEnabled: Bool
    public var lastUpdated: Date?
    public var siteCount: Int

    public init(
        id: UUID = UUID(), title: String, address: String, isEnabled: Bool = true,
        lastUpdated: Date? = nil, siteCount: Int = 0
    ) {
        self.id = id
        self.title = title
        self.address = address
        self.isEnabled = isEnabled
        self.lastUpdated = lastUpdated
        self.siteCount = siteCount
    }
}
public protocol SubscriptionPersisting: Sendable {
    func data(forKey key: String) -> Data?
    func setData(_ data: Data?, forKey key: String)
}
public final class FileSubscriptionStorage: SubscriptionPersisting, @unchecked Sendable {
    private let directory: URL
    private let lock = NSLock()

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func data(forKey key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return try? Data(contentsOf: directory.appendingPathComponent(key))
    }

    public func setData(_ data: Data?, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        let target = directory.appendingPathComponent(key)
        if let data {
            try? data.write(to: target, options: [.atomic])
        } else {
            try? FileManager.default.removeItem(at: target)
        }
    }
}
public struct LoadedSubscription: Sendable {
    public var entry: SubscriptionEntry
    public var config: VodConfig
    public var allSites: [Site]
    public var cmsSites: [Site]
    public var searchableCMSSites: [Site]
}
public enum SubscriptionError: Error, LocalizedError, Sendable {
    case emptyInput
    case networkFailed(String)
    case parseFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyInput: "请输入订阅地址或直接粘贴订阅 JSON"
        case .networkFailed(let message): "订阅下载失败：\(message)"
        case .parseFailed(let message): "订阅解析失败：\(message)"
        }
    }
}
public actor SubscriptionManager {
    private let storage: any SubscriptionPersisting
    private let fetchText: @Sendable (String) async throws -> String
    private let entriesKey = "subscriptions.entries.v1"
    private let activeKey = "subscriptions.activeID.v1"
    private let cachePrefix = "subscriptions.cache."

    public private(set) var entries: [SubscriptionEntry]
    public private(set) var activeEntryID: UUID?

    public init(storage: any SubscriptionPersisting, fetchText: (@Sendable (String) async throws -> String)? = nil) {
        self.storage = storage
        self.fetchText = fetchText ?? SubscriptionManager.defaultFetchText
        if let data = storage.data(forKey: entriesKey),
            let decoded = try? JSONDecoder().decode([SubscriptionEntry].self, from: data)
        {
            entries = decoded
        } else {
            entries = []
        }
        if let raw = storage.data(forKey: activeKey), let uuid = UUID(uuidString: String(decoding: raw, as: UTF8.self))
        {
            activeEntryID = uuid
        } else {
            activeEntryID = entries.first?.id
        }
    }

    public static let defaultFetchText: @Sendable (String) async throws -> String = { urlString in
        guard let url = URL(string: urlString) else {
            throw SubscriptionError.networkFailed("无效地址 \(urlString)")
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) AppleWebKit/605.1.15",
            forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw SubscriptionError.networkFailed("HTTP \(http.statusCode)")
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    public func addOrUpdate(title: String, address: String) throws -> SubscriptionEntry {
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAddress.isEmpty else { throw SubscriptionError.emptyInput }
        if let index = entries.firstIndex(where: { $0.address == trimmedAddress }) {
            if !title.trimmingCharacters(in: .whitespaces).isEmpty { entries[index].title = title }
            let updated = entries[index]
            activeEntryID = updated.id
            persist()
            return updated
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = SubscriptionEntry(
            title: cleanTitle.isEmpty ? Self.deriveTitle(from: trimmedAddress) : cleanTitle,
            address: trimmedAddress)
        entries.append(entry)
        activeEntryID = entry.id
        persist()
        return entry
    }

    public func setActive(id: UUID) {
        activeEntryID = id
        persist()
    }

    public func remove(id: UUID) {
        entries.removeAll { $0.id == id }
        storage.setData(nil, forKey: cachePrefix + id.uuidString + ".txt")
        if activeEntryID == id { activeEntryID = entries.first?.id }
        persist()
    }

    public func activeEntry() -> SubscriptionEntry? {
        entries.first { $0.id == activeEntryID } ?? entries.first
    }

    public func load(id: UUID, forceRefresh: Bool = true) async throws -> LoadedSubscription {
        guard let entry = entries.first(where: { $0.id == id }) else {
            throw SubscriptionError.emptyInput
        }
        return try await loadEntry(entry, forceRefresh: forceRefresh)
    }

    public func loadActive(forceRefresh: Bool = false) async throws -> LoadedSubscription? {
        guard let entry = activeEntry() else { return nil }
        return try await loadEntry(entry, forceRefresh: forceRefresh)
    }

    private func loadEntry(_ entry: SubscriptionEntry, forceRefresh: Bool) async throws -> LoadedSubscription {
        let cacheKey = cachePrefix + entry.id.uuidString + ".txt"
        let trimmed = entry.address.trimmingCharacters(in: .whitespacesAndNewlines)
        let isInline = trimmed.hasPrefix("{") || trimmed.hasPrefix("[")

        let rawText: String
        if isInline {
            rawText = entry.address
        } else if !forceRefresh, let cached = storage.data(forKey: cacheKey) {
            rawText = String(decoding: cached, as: UTF8.self)
        } else {
            do {
                rawText = try await fetchSubscriptionBody(from: trimmed)
            } catch {
                if let cached = storage.data(forKey: cacheKey) {
                    return try await parseLoaded(
                        text: String(decoding: cached, as: UTF8.self), entry: entry, baseURL: trimmed)
                }
                throw SubscriptionError.networkFailed(error.localizedDescription)
            }
            storage.setData(Data(rawText.utf8), forKey: cacheKey)
        }

        var loaded = try await parseLoaded(text: rawText, entry: entry, baseURL: trimmed)
        loaded.entry.lastUpdated = Date()
        loaded.entry.siteCount = loaded.allSites.count
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[index] = loaded.entry
            persist()
        }
        return loaded
    }

    private func parseLoaded(text: String, entry: SubscriptionEntry, baseURL: String) async throws -> LoadedSubscription
    {
        let key = ConfigAddress.parse(baseURL)?.key
        let parsed = ConfigParser.parse(text, base: ConfigBase(url: baseURL), key: key)
        var allSites = parsed.config.sites

        // Multi-store aggregation: fetch referenced sub-configs (up to 10, depth 1).
        if parsed.kind == .depot || !parsed.config.depots.isEmpty {
            for depot in parsed.config.depots.prefix(10) {
                let depotURL = depot.url
                guard depotURL.hasPrefix("http://") || depotURL.hasPrefix("https://") else { continue }
                if let extraText = try? await fetchText(depotURL) {
                    let extra = ConfigParser.parse(extraText, base: ConfigBase(url: depotURL), key: nil)
                    allSites.append(contentsOf: extra.config.sites)
                }
            }
        }

        // CMS interface list carrier (`urls` array of CMS endpoints, handled by cmsInterfaces or `websites`).
        if parsed.kind == .cmsInterfaces {
            allSites = parsed.config.sites
        }

        var dedup: [String: Site] = [:]
        var order: [String] = []
        for site in allSites {
            let id = site.key.rawValue + "|" + site.api
            if dedup[id] == nil {
                dedup[id] = site
                order.append(id)
            }
        }
        let merged = order.compactMap { dedup[$0] }
        let cms = merged.filter { $0.type.isCMS && cmsClientSupports($0) }
        let searchable = cms.filter { $0.searchable }

        var resolvedEntry = entry
        if resolvedEntry.title.isEmpty { resolvedEntry.title = Self.deriveTitle(from: baseURL) }
        return LoadedSubscription(
            entry: resolvedEntry, config: parsed.config, allSites: merged,
            cmsSites: cms, searchableCMSSites: searchable)
    }

    private nonisolated func cmsClientSupports(_ site: Site) -> Bool {
        switch site.type {
        case .xmlCMS, .jsonCMS, .extendedCMS: return !site.api.trimmingCharacters(in: .whitespaces).isEmpty
        default: return false
        }
    }

    private func fetchSubscriptionBody(from address: String) async throws -> String {
        if address.lowercased().hasPrefix("clan://localhost/") {
            // Map clan://localhost/... onto local Documents file if present, else ignore host prefix.
            let relative = String(address.dropFirst("clan://localhost".count))
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            if let localURL = docs?.appendingPathComponent(relative),
                let localText = try? String(contentsOf: localURL, encoding: .utf8)
            {
                return localText
            }
        }
        if address.lowercased().hasPrefix("file://"), let url = URL(string: address) {
            return try String(contentsOf: url, encoding: .utf8)
        }
        if !address.hasPrefix("http://") && !address.hasPrefix("https://") {
            return try await fetchText("https://\(address)")
        }
        return try await fetchText(address)
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) {
            storage.setData(data, forKey: entriesKey)
        }
        if let id = activeEntryID {
            storage.setData(Data(id.uuidString.utf8), forKey: activeKey)
        }
    }

    static func deriveTitle(from address: String) -> String {
        if let host = URL(string: address)?.host, !host.isEmpty { return host }
        if address.count > 24 { return String(address.prefix(24)) + "…" }
        return address.isEmpty ? "订阅" : address
    }
}
