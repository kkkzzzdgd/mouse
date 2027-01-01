import Foundation

import MouseModels

@testable import MouseSearch

import Testing

@Suite("SearchResultRanker")
struct SearchResultRankerTests {
    @Test("Exact, decorated, prefix, contains and other rank in stable tiers")
    func tiers() {
        let ranker = SearchResultRanker(query: "星 球 大战")
        #expect(ranker.tier(forTitle: "星球大战") == .exact)
        #expect(ranker.tier(forTitle: "[1080P] 星球大战 (4K)") == .decorated)
        #expect(ranker.tier(forTitle: "【蓝光】星球大战：新希望") == .prefix)
        #expect(ranker.tier(forTitle: "星球大战前传") == .prefix)
        #expect(ranker.tier(forTitle: "新·星球大战传奇") == .contains)
        #expect(ranker.tier(forTitle: "星球大战外传演员表") == .prefix)
        #expect(ranker.tier(forTitle: "剧场版·星球大战") == .contains)
        #expect(ranker.tier(forTitle: "星际迷航") == .other)

        let ordered = ranker.order([
            VodItem(id: "5", name: "星际迷航"),
            VodItem(id: "6", name: "剧场版·星球大战"),
            VodItem(id: "4", name: "新星球大战"),
            VodItem(id: "3", name: "星球大战2"),
            VodItem(id: "2", name: "【4K】星球大战"),
            VodItem(id: "1", name: "星球大战"),
        ]).map(\.id)
        #expect(ordered == ["1", "2", "3", "6", "4", "5"])
    }

    @Test("Full-width letters/digits fold, brackets with real subtitles do not get stripped")
    func fullWidthAndLabels() {
        #expect(SearchResultRanker(query: "第２章").tier(forTitle: "第2章(1080P)") == .decorated)
        #expect(SearchResultRanker(query: "第2章(1080P)").tier(forTitle: "第２章 1080P") == .exact)
        let bracketSubtitle = SearchResultRanker(query: "流浪地球")
        #expect(bracketSubtitle.tier(forTitle: "流浪地球【2】") == .prefix)
        #expect(bracketSubtitle.tier(forTitle: "星际：流浪地球【2】") == .contains)
        #expect(SearchResultRanker(query: "abc").tier(forTitle: "ＡＢＣ") == .exact)
    }

    @Test("Deduplication key combines site, id and name")
    func keys() {
        let a = VodItem(id: "1", name: "片名", siteKey: SiteKey(rawValue: "s1"))
        let b = VodItem(id: "1", name: "片名", siteKey: SiteKey(rawValue: "s2"))
        #expect(SearchResultRanker.itemKey(a) != SearchResultRanker.itemKey(b))
    }
}
private struct StubPerformer: SiteSearchPerforming {
    /// Per-site simulated delays in seconds, keyed by `site.key.rawValue`.
    var delays: [String: Double] = [:]
    var failing: Set<String> = []
    var itemsBySite: [String: [VodItem]] = [:]
    let tracker: Tracker

    final class Tracker: @unchecked Sendable {
        private let lock = NSLock()
        private var activeSpiders = 0
        private var peakSpiders = 0
        private var startedSites: [String] = []

        func begin(key: String, spider: Bool) {
            lock.lock()
            startedSites.append(key)
            if spider {
                activeSpiders += 1
                peakSpiders = max(peakSpiders, activeSpiders)
            }
            lock.unlock()
        }

        func end(spider: Bool) {
            lock.lock()
            if spider { activeSpiders -= 1 }
            lock.unlock()
        }

        var peak: Int {
            lock.lock()
            defer { lock.unlock() }
            return peakSpiders
        }

        var started: [String] {
            lock.lock()
            defer { lock.unlock() }
            return startedSites
        }
    }

    func search(site: Site, keyword: String, page: Int, token: SearchCancelToken) async throws -> [VodItem] {
        let isSpider = site.type == .spider
        tracker.begin(key: site.key.rawValue, spider: isSpider)
        defer { tracker.end(spider: isSpider) }
        let delay = delays[site.key.rawValue] ?? 0.01
        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        try Task.checkCancellation()
        if failing.contains(site.key.rawValue) {
            throw NSError(domain: "Stub", code: 42)
        }
        return itemsBySite[site.key.rawValue] ?? [VodItem(id: site.key.rawValue, name: keyword)]
    }
}
@Suite("SearchAggregator")
struct SearchAggregatorTests {
    private func site(_ key: String, type: SiteType = .jsonCMS, searchable: Bool = true, api: String = "https://x.test")
        -> Site
    {
        Site(key: SiteKey(rawValue: key), name: key, type: type, api: api, searchable: searchable)
    }

    @Test("Emits batches as each site finishes, isolating failures and filtering unsearchable sites")
    func incrementalAndErrors() async throws {
        let performer = StubPerformer(
            delays: ["fast": 0.01, "slow": 0.2, "bad": 0.02],
            failing: ["bad"],
            itemsBySite: ["fast": [VodItem(id: "1", name: "科幻片")]],
            tracker: StubPerformer.Tracker())
        let aggregator = SearchAggregator(performer: performer)
        let sites = [
            site("slow"), site("bad"), site("fast"),
            site("unsearchable", searchable: false), site("emptyapi", api: "   "),
        ]
        var batches: [SearchBatch] = []
        for try await batch in aggregator.search(sites: sites, keyword: "科幻") {
            batches.append(batch)
        }
        #expect(batches.count == 3)
        #expect(batches.first?.site.key.rawValue == "fast")
        #expect(batches.last?.completed == 3 && batches.last?.total == 3)
        let bad = try #require(batches.first { $0.site.key.rawValue == "bad" })
        #expect(bad.items.isEmpty && bad.errorMessage != nil)
        #expect(performer.tracker.started.sorted() == ["bad", "fast", "slow"])
    }

    @Test("searchAll deduplicates across sites and ranks exact titles first")
    func mergedRanking() async throws {
        let tracker = StubPerformer.Tracker()
        let performer = StubPerformer(
            delays: ["b": 0.02, "a": 0.01],
            itemsBySite: [
                "a": [
                    VodItem(id: "1", name: "星际迷航"),
                    VodItem(id: "2", name: "星球大战"),
                ],
                "b": [
                    VodItem(id: "9", name: "星球大战"),
                    VodItem(id: "9", name: "星球大战"),  // same batch duplicate
                ],
            ],
            tracker: tracker)
        let aggregator = SearchAggregator(performer: performer)
        let merged = try await aggregator.searchAll(sites: [site("a"), site("b")], keyword: "星球大战")
        #expect(merged.map(\.name) == ["星球大战", "星球大战", "星际迷航"])
        #expect(merged[0].siteKey?.rawValue != merged[1].siteKey?.rawValue)
    }

    @Test("Spider sites never exceed spiderConcurrency, and cancel prevents starting queued spiders")
    func spiderConcurrencyAndCancel() async throws {
        let tracker = StubPerformer.Tracker()
        let delays = Dictionary(uniqueKeysWithValues: (0..<12).map { ("sp\($0)", 0.12) })
        let performer = StubPerformer(delays: delays, tracker: tracker)
        let aggregator = SearchAggregator(performer: performer, spiderConcurrency: 3, siteTimeout: 5, spiderTimeout: 5)
        let token = SearchCancelToken()
        let spiders = (0..<12).map { site("sp\($0)", type: .spider) }

        // Start consuming in background; cancel once 3 batches have arrived.
        let consumer = Task { () -> Int in
            var received = 0
            for try await _ in aggregator.search(sites: spiders, keyword: "q", token: token) {
                received += 1
                if received == 3 { token.cancel() }
            }
            return received
        }
        try await Task.sleep(nanoseconds: 60_000_000)
        token.cancel()
        _ = try await consumer.value
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(tracker.peak <= 3)
        #expect(tracker.started.count <= 6, "no more than 2 waves of 3 spiders may start")
    }

    @Test("Slow sites time out and produce error batches without stalling fast ones")
    func perSiteTimeout() async throws {
        let performer = StubPerformer(
            delays: ["stuck": 5.0, "ok": 0.01], tracker: StubPerformer.Tracker())
        let aggregator = SearchAggregator(performer: performer, siteTimeout: 0.2, spiderTimeout: 0.2)
        var received: [SearchBatch] = []
        for try await batch in aggregator.search(sites: [site("stuck"), site("ok")], keyword: "q") {
            received.append(batch)
        }
        #expect(received.count == 2)
        let stuck = try #require(received.first { $0.site.key.rawValue == "stuck" })
        #expect(stuck.errorMessage != nil)
    }

    @Test("Blank query or pre-cancelled token performs zero requests")
    func shortCircuits() async throws {
        let tracker = StubPerformer.Tracker()
        let performer = StubPerformer(tracker: tracker)
        let aggregator = SearchAggregator(performer: performer)
        #expect(try await aggregator.searchAll(sites: [site("a")], keyword: "   ").isEmpty)
        let token = SearchCancelToken()
        token.cancel()
        #expect(try await aggregator.searchAll(sites: [site("a")], keyword: "q", token: token).isEmpty)
        #expect(tracker.started.isEmpty)
    }
}
