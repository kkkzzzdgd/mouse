import Foundation
import MouseModels

/// Cooperative cancellation token for an aggregated search.
///
/// Two levels of "stop" mirror xiugou-tv's `SearchCancelToken`:
/// - The UI immediately stops receiving batches (``isCancelled`` flips synchronously).
/// - In-flight work gets the signal via ``onCancel`` handlers and ``Task.isCancelled``; code that
///   cannot interrupt its underlying thread (e.g. a JVM or JS spider mid-call) simply never starts
///   queued work after cancellation.
public final class SearchCancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var handlers: [@Sendable () -> Void] = []

    public init() {}

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    /// Runs handler now if already cancelled, otherwise registers it (removed when fired).
    public func onCancel(_ handler: @escaping @Sendable () -> Void) {
        lock.lock()
        if cancelled {
            lock.unlock()
            handler()
            return
        }
        handlers.append(handler)
        lock.unlock()
    }

    public func cancel() {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            return
        }
        cancelled = true
        let callbacks = handlers
        handlers.removeAll()
        lock.unlock()
        for callback in callbacks {
            callback()
        }
    }

    /// Creates a child token cancelled together with this one.
    public func makeChild() -> SearchCancelToken {
        let child = SearchCancelToken()
        onCancel { child.cancel() }
        return child
    }
}

/// Performs a single-site search.
///
/// Implemented by CMS / JS / JVM adapters in upper layers.
public protocol SiteSearchPerforming: Sendable {
    func search(site: Site, keyword: String, page: Int, token: SearchCancelToken) async throws -> [VodItem]
}

/// One incremental result from a completed site search.
public struct SearchBatch: Sendable {
    public var site: Site
    public var items: [VodItem]
    public var completed: Int
    public var total: Int
    public var errorMessage: String?

    public init(site: Site, items: [VodItem], completed: Int, total: Int, errorMessage: String? = nil) {
        self.site = site
        self.items = items
        self.completed = completed
        self.total = total
        self.errorMessage = errorMessage
    }
}

/// Cross-site streaming search engine.
///
/// - Emits one ``SearchBatch`` as soon as *each* site finishes; a slow or failing site never blocks
///   others, and a failing site emits a batch with an `errorMessage` instead of ending the stream.
/// - Sites that cannot be interrupted mid-call (JVM/JS spiders) are bounded by
///   ``spiderConcurrency`` concurrent calls, and queued ones are never started after cancellation.
/// - All batches are tagged with the originating site's key/name and run through ``SearchResultRanker``
///   for relevance-ordered, deduplicated presentation.
public struct SearchAggregator: Sendable {
    public var performer: any SiteSearchPerforming
    public var cmsConcurrency: Int
    public var spiderConcurrency: Int
    public var siteTimeout: TimeInterval
    public var spiderTimeout: TimeInterval

    public init(
        performer: any SiteSearchPerforming,
        cmsConcurrency: Int = 12,
        spiderConcurrency: Int = 4,
        siteTimeout: TimeInterval = 20,
        spiderTimeout: TimeInterval = 90
    ) {
        self.performer = performer
        self.cmsConcurrency = max(1, cmsConcurrency)
        self.spiderConcurrency = max(1, spiderConcurrency)
        self.siteTimeout = siteTimeout
        self.spiderTimeout = spiderTimeout
    }

    /// Whether `site` participates in search.
    public static func supportsSearch(_ site: Site) -> Bool {
        site.searchable && !site.api.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether the site runs spider code that cannot be forcibly interrupted mid-call.
    static func isSpiderSite(_ site: Site) -> Bool {
        !site.type.isCMS
    }

    /// Streams batches in completion order.
    public func search(
        sites: [Site], keyword: String, token: SearchCancelToken = SearchCancelToken()
    ) -> AsyncThrowingStream<SearchBatch, Error> {
        let query = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let targets = sites.filter(Self.supportsSearch)
        let cmsLimit = cmsConcurrency
        let spiderLimit = spiderConcurrency
        let cmsBudget = siteTimeout
        let spiderBudget = spiderTimeout
        let performer = performer

        return AsyncThrowingStream { continuation in
            let task = Task {
                guard !query.isEmpty, !targets.isEmpty, !token.isCancelled else {
                    continuation.finish()
                    return
                }
                let cmsSites = targets.filter { !Self.isSpiderSite($0) }
                let spiderSites = targets.filter(Self.isSpiderSite)

                // Bounded concurrent workers pull from a shared atomic work queue. Each worker
                // processes sites in order, so concurrency and "never start after cancel" both hold.
                let results = BatchCollector(total: targets.count, continuation: continuation)
                let queue = WorkQueue(
                    cms: cmsSites, spiders: spiderSites, token: token, collector: results)

                await withTaskGroup(of: Void.self) { group in
                    for slot in 0..<(cmsLimit + spiderLimit) {
                        let kind: WorkerKind = slot < cmsLimit ? .cms : .spider
                        group.addTask {
                            await queue.runWorker(kind) { site in
                                let budget = Self.isSpiderSite(site) ? spiderBudget : cmsBudget
                                let child = token.makeChild()
                                do {
                                    let items = try await Self.withTimeout(seconds: budget, token: child) {
                                        try await performer.search(site: site, keyword: query, page: 1, token: child)
                                    }
                                    guard !token.isCancelled else { return nil }
                                    var tagged = items
                                    for index in tagged.indices {
                                        tagged[index].siteKey = site.key
                                        if tagged[index].siteName == nil {
                                            tagged[index].siteName = site.name
                                        }
                                        if tagged[index].tag?.isEmpty != false {
                                            tagged[index].tag = site.name
                                        }
                                    }
                                    return SiteOutcome(site: site, items: tagged, errorMessage: nil)
                                } catch {
                                    guard !token.isCancelled else { return nil }
                                    return SiteOutcome(
                                        site: site, items: [], errorMessage: String(describing: error))
                                }
                            }
                        }
                    }
                    await group.waitForAll()
                    await results.finish()
                }
            }
            continuation.onTermination = { _ in
                token.cancel()
                task.cancel()
            }
        }
    }

    /// Collects all incremental batches into a single relevance-ranked, deduplicated list.
    public func searchAll(
        sites: [Site], keyword: String, token: SearchCancelToken = SearchCancelToken()
    ) async throws -> [VodItem] {
        var seen = Set<String>()
        var collected: [VodItem] = []
        for try await batch in search(sites: sites, keyword: keyword, token: token) {
            for item in batch.items {
                let key = SearchResultRanker.itemKey(item)
                if seen.insert(key).inserted {
                    collected.append(item)
                }
            }
        }
        return SearchResultRanker(query: keyword).order(collected)
    }

    private static func withTimeout<T: Sendable>(
        seconds: TimeInterval, token: SearchCancelToken, operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let work = Task { try await operation() }
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: T.self) { group in
                group.addTask { try await work.value }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(max(0.01, seconds) * 1_000_000_000))
                    token.cancel()
                    work.cancel()
                    throw SearchTimeoutError()
                }
                let value = try await group.next()!
                group.cancelAll()
                work.cancel()
                return value
            }
        } onCancel: {
            token.cancel()
            work.cancel()
        }
    }
}

private struct SearchTimeoutError: Error, CustomStringConvertible {
    var description: String { "站源搜索超时" }
}

private enum WorkerKind: Sendable {
    case cms, spider
}

private struct SiteOutcome: Sendable {
    var site: Site
    var items: [VodItem]
    var errorMessage: String?
}

private actor WorkQueue {
    private var cmsQueue: [Site]
    private var spiderQueue: [Site]
    private let token: SearchCancelToken
    private let collector: BatchCollector

    init(cms: [Site], spiders: [Site], token: SearchCancelToken, collector: BatchCollector) {
        self.cmsQueue = cms
        self.spiderQueue = spiders
        self.token = token
        self.collector = collector
    }

    private func next(for kind: WorkerKind) -> Site? {
        guard !token.isCancelled else { return nil }
        switch kind {
        case .cms:
            return cmsQueue.isEmpty ? nil : cmsQueue.removeFirst()
        case .spider:
            return spiderQueue.isEmpty ? nil : spiderQueue.removeFirst()
        }
    }

    func runWorker(
        _ kind: WorkerKind,
        body: @escaping @Sendable (Site) async -> SiteOutcome?
    ) async {
        while !token.isCancelled {
            guard let site = next(for: kind) else { return }
            guard let outcome = await body(site) else { return }
            if token.isCancelled { return }
            await collector.receive(outcome)
        }
    }
}

private actor BatchCollector {
    private var completed = 0
    private let total: Int
    private let continuation: AsyncThrowingStream<SearchBatch, Error>.Continuation
    private var finished = false

    init(total: Int, continuation: AsyncThrowingStream<SearchBatch, Error>.Continuation) {
        self.total = total
        self.continuation = continuation
    }

    func receive(_ outcome: SiteOutcome) {
        guard !finished else { return }
        completed += 1
        continuation.yield(
            SearchBatch(
                site: outcome.site, items: outcome.items, completed: completed, total: total,
                errorMessage: outcome.errorMessage))
    }

    func finish() {
        guard !finished else { return }
        finished = true
        continuation.finish()
    }
}
