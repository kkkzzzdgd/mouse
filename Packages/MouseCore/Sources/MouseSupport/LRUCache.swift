/// One entry of an ``LRUCache``.
public struct LRUCacheEntry<Key: Hashable, Value> {
    public let key: Key
    public let value: Value
    public let cost: Int
}

extension LRUCacheEntry: Sendable where Key: Sendable, Value: Sendable {}

/// Slot sentinel shared by every cache.
private enum LRUCacheSlot {
    static let empty = -1
}

/// A bounded least-recently-used cache with value semantics.
///
/// - Pure value type: copies are independent (copy-on-write), so the owner decides the isolation —
///   store it in an actor, on the main actor, or inside another `Sendable` value.
/// - Both ``countLimit`` and ``costLimit`` are enforced. An entry whose own cost exceeds ``costLimit``
///   is not stored.
/// - Every operation is O(1) amortised: recency is an intrusive doubly-linked list over parallel
///   slot arrays (structure of arrays), with no per-hit heap allocation.
/// - Freed slots are reused and keep referencing their old value until the next insert or a full
///   drain; the retention is bounded by the cache's limits.
public struct LRUCache<Key: Hashable, Value> {
    public typealias Entry = LRUCacheEntry<Key, Value>

    private var keys: [Key] = []
    private var values: [Value] = []
    private var costs: [Int] = []
    private var previous: [Int] = []
    private var next: [Int] = []
    private var slotByKey: [Key: Int] = [:]
    private var freeSlots: [Int] = []
    private var mostRecent = LRUCacheSlot.empty
    private var leastRecent = LRUCacheSlot.empty

    public private(set) var count = 0
    public private(set) var totalCost = 0
    public var countLimit: Int
    public var costLimit: Int

    public init(countLimit: Int = .max, costLimit: Int = .max) {
        precondition(countLimit >= 0, "countLimit must be non-negative")
        precondition(costLimit >= 0, "costLimit must be non-negative")
        self.countLimit = countLimit
        self.costLimit = costLimit
    }

    public var isEmpty: Bool {
        slotByKey.isEmpty
    }

    /// Reading refreshes recency; a miss leaves the cache untouched.
    public subscript(key: Key) -> Value? {
        mutating get {
            guard let slot = slotByKey[key] else { return nil }
            let value = values[slot]
            moveToHead(slot)
            return value
        }
    }

    /// Reads without refreshing recency.
    public func peek(_ key: Key) -> Value? {
        slotByKey[key].map { values[$0] }
    }

    public func cost(forKey key: Key) -> Int? {
        slotByKey[key].map { costs[$0] }
    }

    public func contains(_ key: Key) -> Bool {
        slotByKey[key] != nil
    }

    /// All entries, most recently used first.
    public var entries: [Entry] {
        var result: [Entry] = []
        result.reserveCapacity(count)
        var slot = mostRecent
        while slot != LRUCacheSlot.empty {
            result.append(Entry(key: keys[slot], value: values[slot], cost: costs[slot]))
            slot = previous[slot]
        }
        return result
    }

    /// Inserts or replaces `key`.
    ///
    /// Returns `false` when the entry is not stored because its cost alone exceeds ``costLimit`` or
    /// the cache has a zero count limit; a previously stored value for `key` is then dropped.
    @discardableResult
    public mutating func set(_ value: Value, forKey key: Key, cost: Int = 1) -> Bool {
        precondition(cost >= 0, "cost must be non-negative")
        guard cost <= costLimit, countLimit > 0 else {
            if let slot = slotByKey[key] {
                _ = removeSlot(slot)
            }
            return false
        }
        if let slot = slotByKey[key] {
            totalCost += cost - costs[slot]
            values[slot] = value
            costs[slot] = cost
            moveToHead(slot)
        } else {
            let slot = store(key: key, value: value, cost: cost)
            slotByKey[key] = slot
            totalCost += cost
            count += 1
            insertAtHead(slot)
        }
        evictOverflow()
        return true
    }

    @discardableResult
    public mutating func removeValue(forKey key: Key) -> Value? {
        guard let slot = slotByKey[key] else { return nil }
        return removeSlot(slot).value
    }

    /// Evicts from the least-recently-used end until both limits hold.
    ///
    /// Returns the evicted keys.
    @discardableResult
    public mutating func evictOverflow() -> [Key] {
        var evicted: [Key] = []
        while count > countLimit || totalCost > costLimit, leastRecent != LRUCacheSlot.empty {
            evicted.append(removeSlot(leastRecent).key)
        }
        return evicted
    }

    public mutating func removeAll() {
        keys.removeAll()
        values.removeAll()
        costs.removeAll()
        previous.removeAll()
        next.removeAll()
        slotByKey.removeAll()
        freeSlots.removeAll()
        mostRecent = LRUCacheSlot.empty
        leastRecent = LRUCacheSlot.empty
        count = 0
        totalCost = 0
    }

    // MARK: - Slot and intrusive-list plumbing

    /// Writes a new entry into a freed slot or appends one, and returns its slot index.
    private mutating func store(key: Key, value: Value, cost: Int) -> Int {
        if let slot = freeSlots.popLast() {
            keys[slot] = key
            values[slot] = value
            costs[slot] = cost
            previous[slot] = LRUCacheSlot.empty
            next[slot] = LRUCacheSlot.empty
            return slot
        }
        let slot = keys.count
        keys.append(key)
        values.append(value)
        costs.append(cost)
        previous.append(LRUCacheSlot.empty)
        next.append(LRUCacheSlot.empty)
        return slot
    }

    private mutating func unlink(_ slot: Int) {
        let previousSlot = previous[slot]
        let nextSlot = next[slot]
        if previousSlot != LRUCacheSlot.empty {
            next[previousSlot] = nextSlot
        } else {
            leastRecent = nextSlot
        }
        if nextSlot != LRUCacheSlot.empty {
            previous[nextSlot] = previousSlot
        } else {
            mostRecent = previousSlot
        }
        previous[slot] = LRUCacheSlot.empty
        next[slot] = LRUCacheSlot.empty
    }

    private mutating func insertAtHead(_ slot: Int) {
        next[slot] = LRUCacheSlot.empty
        previous[slot] = mostRecent
        if mostRecent != LRUCacheSlot.empty {
            next[mostRecent] = slot
        } else {
            leastRecent = slot
        }
        mostRecent = slot
    }

    private mutating func moveToHead(_ slot: Int) {
        guard mostRecent != slot else { return }
        unlink(slot)
        insertAtHead(slot)
    }

    private mutating func removeSlot(_ slot: Int) -> Entry {
        let entry = Entry(key: keys[slot], value: values[slot], cost: costs[slot])
        unlink(slot)
        slotByKey.removeValue(forKey: entry.key)
        totalCost -= entry.cost
        count -= 1
        freeSlots.append(slot)
        if isEmpty {
            // Fully drained: drop the backing arrays so a cache that shrank to nothing does not
            // keep its high-water capacity (or the last values) forever.
            removeAll()
        }
        return entry
    }
}

extension LRUCache: Sendable where Key: Sendable, Value: Sendable {}
