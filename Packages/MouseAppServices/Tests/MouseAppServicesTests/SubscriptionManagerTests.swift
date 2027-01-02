import Foundation
@testable import MouseAppServices
import MouseModels
import Testing

private final class MemorySubStorage: SubscriptionPersisting, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    func data(forKey key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    func setData(_ data: Data?, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        values[key] = data
    }
}

@Suite("SubscriptionManager")
struct SubscriptionManagerTests {
    private let jsonConfig = """
        {
          "spider": "https://example.test/spider.jar",
          "sites": [
            {"key":"cms1","name":"主站","type":1,"api":"https://cms1.example.test/api.php/provide/vod/","searchable":1},
            {"key":"cms2","name":"备用","type":1,"api":"https://cms2.example.test/api.php/provide/vod/","searchable":0}
          ],
          "parses": [],
          "flags": []
        }
        """

    @Test("Adds, persists and parses a TVBox JSON subscription, separating searchable CMS sites")
    func addAndLoad() async throws {
        let storage = MemorySubStorage()
        let body = jsonConfig
        let manager = SubscriptionManager(storage: storage) { _ in body }
        let entry = try await manager.addOrUpdate(title: "测试源", address: "https://sub.example.test/config.json")
        let loaded = try await manager.load(id: entry.id)

        #expect(loaded.cmsSites.count == 2)
        #expect(loaded.searchableCMSSites.count == 1)
        #expect(loaded.searchableCMSSites.first?.name == "主站")
        #expect(loaded.entry.siteCount == 2)

        // Second manager with same storage restores entry list.
        let second = SubscriptionManager(storage: storage) { _ in body }
        #expect(await second.entries.count == 1)
        #expect(await second.entries.first?.title == "测试源")
    }

    @Test("Falls back to cached body when network fails on refresh")
    func cacheFallback() async throws {
        let storage = MemorySubStorage()
        let body = jsonConfig
        let manager = SubscriptionManager(storage: storage) { _ in body }
        let entry = try await manager.addOrUpdate(title: "", address: "https://sub.example.test/a.json")
        let first = try await manager.load(id: entry.id)
        #expect(first.cmsSites.count == 2)

        // Switch underlying fetch to fail
        let offlineManager = SubscriptionManager(storage: storage) { _ in
            throw URLError(.networkConnectionLost)
        }
        let cached = try await offlineManager.load(id: entry.id, forceRefresh: true)
        #expect(cached.cmsSites.count == 2)
    }

    @Test("Multi-store subscription aggregates sites from referenced depots")
    func multiStore() async throws {
        let depotJSON = """
            {"urls":[{"name":"子仓A","url":"https://sub.example.test/child.json"}]}
            """
        let childJSON = """
            {"sites":[{"key":"child1","name":"子站","type":1,"api":"https://child.test/api.php/provide/vod/"}]}
            """
        let manager = SubscriptionManager(storage: MemorySubStorage()) { url in
            url.contains("child.json") ? childJSON : depotJSON
        }
        let entry = try await manager.addOrUpdate(title: "多仓", address: "https://sub.example.test/store.json")
        let loaded = try await manager.load(id: entry.id)
        #expect(loaded.cmsSites.contains { $0.key.rawValue == "child1" })
    }

    @Test("Inline JSON address works without network")
    func inlineJSON() async throws {
        let manager = SubscriptionManager(storage: MemorySubStorage()) { _ in
            throw URLError(.badURL)
        }
        let entry = try await manager.addOrUpdate(title: "内联", address: jsonConfig)
        let loaded = try await manager.load(id: entry.id)
        #expect(loaded.cmsSites.count == 2)
    }
}
