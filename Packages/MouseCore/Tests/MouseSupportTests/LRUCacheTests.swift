import Foundation
@testable import MouseSupport
import Testing

/// Deterministic generator for model-based tests (`SystemRandomNumberGenerator` cannot be seeded).
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

/// Obvious, slow, obviously-correct LRU used as the oracle for ``LRUCache``.
struct ReferenceLRU {
    /// One stored value with its cost.
    struct Entry {
        var key: Int
        var value: Int
        var cost: Int
    }

    /// Most recently used first.
    private(set) var order: [Entry] = []
    let countLimit: Int
    let costLimit: Int

    init(countLimit: Int, costLimit: Int) {
        self.countLimit = countLimit
        self.costLimit = costLimit
    }

    var totalCost: Int {
        order.reduce(0) { $0 + $1.cost }
    }

    mutating func set(_ value: Int, forKey key: Int, cost: Int) -> Bool {
        order.removeAll { $0.key == key }
        guard cost <= costLimit, countLimit > 0 else { return false }
        order.insert(Entry(key: key, value: value, cost: cost), at: 0)
        evict()
        return true
    }

    mutating func evict() {
        while order.count > countLimit || totalCost > costLimit, !order.isEmpty {
            order.removeLast()
        }
    }

    mutating func value(forKey key: Int) -> Int? {
        guard let index = order.firstIndex(where: { $0.key == key }) else { return nil }
        let entry = order.remove(at: index)
        order.insert(entry, at: 0)
        return entry.value
    }

    func peek(_ key: Int) -> Int? {
        order.first { $0.key == key }?.value
    }

    mutating func remove(_ key: Int) -> Int? {
        guard let index = order.firstIndex(where: { $0.key == key }) else { return nil }
        return order.remove(at: index).value
    }
}

@Suite("LRUCache")
struct LRUCacheTests {
    @Test("Evicts the least recently used entry and reads refresh recency")
    func recency() {
        var cache = LRUCache<String, Int>(countLimit: 2)
        cache.set(1, forKey: "a")
        cache.set(2, forKey: "b")
        #expect(cache["a"] == 1, "touching a makes b the eviction candidate")
        #expect(cache.set(3, forKey: "c") == true)
        #expect(cache.contains("b") == false)
        #expect(cache.entries.map(\.key) == ["c", "a"])
    }

    @Test("Cost limit evicts from the LRU end and accounts for replacements")
    func costAccounting() {
        var cache = LRUCache<Int, String>(costLimit: 10)
        cache.set("a", forKey: 1, cost: 4)
        cache.set("b", forKey: 2, cost: 4)
        #expect(cache.totalCost == 8)
        cache.set("B", forKey: 2, cost: 3)
        #expect(cache.totalCost == 7)
        cache.set("c", forKey: 3, cost: 4)
        #expect(cache.totalCost == 7)
        #expect(cache.entries.map(\.key) == [3, 2], "the oldest entry is evicted to make room")
        #expect(cache.cost(forKey: 2) == 3)
    }

    @Test("An entry that alone exceeds the cost limit is never stored")
    func oversizedEntry() {
        var cache = LRUCache<Int, Int>(costLimit: 5)
        #expect(cache.set(1, forKey: 1, cost: 6) == false)
        #expect(cache.isEmpty)
        #expect(cache.set(1, forKey: 1, cost: 5) == true)
        #expect(cache.set(2, forKey: 1, cost: 6) == false)
        #expect(cache.isEmpty, "replacing a stored entry with an oversized one drops the entry")
    }

    @Test("A zero count limit stores nothing")
    func zeroLimit() {
        var cache = LRUCache<Int, Int>(countLimit: 0)
        #expect(cache.set(1, forKey: 1) == false)
        #expect(cache.isEmpty)
    }

    @Test("Tightening limits later takes effect on the next eviction pass")
    func retightenedLimits() {
        var cache = LRUCache<Int, Int>(countLimit: 10)
        for key in 0..<6 {
            cache.set(key, forKey: key)
        }
        cache.countLimit = 3
        #expect(cache.evictOverflow() == [0, 1, 2])
        #expect(cache.entries.map(\.key) == [5, 4, 3])
        #expect(cache.evictOverflow().isEmpty)
    }

    @Test("Copies are independent")
    func copyOnWrite() {
        var original = LRUCache<Int, Int>(countLimit: 3)
        original.set(1, forKey: 1)
        let copy = original
        original.set(2, forKey: 2)
        original.removeValue(forKey: 1)
        #expect(copy.entries.map(\.key) == [1])
        #expect(original.entries.map(\.key) == [2])
    }

    @Test("removeAll resets every counter and frees backing storage")
    func removeAll() {
        var cache = LRUCache<Int, Int>(countLimit: 3)
        cache.set(1, forKey: 1, cost: 2)
        cache.set(2, forKey: 2, cost: 3)
        cache.removeAll()
        #expect(cache.isEmpty)
        #expect(cache.totalCost == 0)
        #expect(cache.set(9, forKey: 9) == true)
        #expect(cache[9] == 9)
    }

    @Test("Removing and re-adding reuses freed slots without corrupting the list")
    func slotReuse() {
        var cache = LRUCache<Int, Int>(countLimit: 4)
        for key in 0..<4 {
            cache.set(key * 10, forKey: key)
        }
        #expect(cache.removeValue(forKey: 1) == 10)
        #expect(cache.removeValue(forKey: 5) == nil)
        #expect(cache.set(50, forKey: 5) == true)
        #expect(cache[0] == 0)
        #expect(cache.entries.map(\.key) == [0, 5, 3, 2])
    }

    @Test("Matches the naive reference model over 20 000 random operations")
    func matchesReferenceModel() {
        var rng = SplitMix64(seed: 0x5EED_1234_ABCD_0001)
        var cache = LRUCache<Int, Int>(countLimit: 8, costLimit: 40)
        var reference = ReferenceLRU(countLimit: 8, costLimit: 40)
        var firstMismatch: Int?

        for step in 0..<20_000 {
            let key = Int.random(in: 0..<12, using: &rng)
            switch Int.random(in: 0..<10, using: &rng) {
            case 0..<5:
                let cost = Int.random(in: 0...12, using: &rng)
                let stored = cache.set(key, forKey: key, cost: cost)
                let expected = reference.set(key, forKey: key, cost: cost)
                if stored != expected, firstMismatch == nil { firstMismatch = step }
            case 5..<7:
                let value = cache[key]
                if value != reference.value(forKey: key), firstMismatch == nil { firstMismatch = step }
            case 7:
                let removed = cache.removeValue(forKey: key)
                if removed != reference.remove(key), firstMismatch == nil { firstMismatch = step }
            case 8:
                if cache.peek(key) != reference.peek(key), firstMismatch == nil { firstMismatch = step }
            default:
                let expectedContains = reference.order.contains { $0.key == key }
                if cache.contains(key) != expectedContains, firstMismatch == nil { firstMismatch = step }
            }
            let consistent =
                zip(cache.entries, reference.order).allSatisfy {
                    $0.key == $1.key && $0.value == $1.value && $0.cost == $1.cost
                }
                && cache.entries.count == reference.order.count
                && cache.count == reference.order.count
                && cache.totalCost == reference.totalCost
                && cache.isEmpty == reference.order.isEmpty
            if !consistent, firstMismatch == nil {
                firstMismatch = step
            }
        }
        #expect(
            firstMismatch == nil,
            "cache diverged from the reference model at step \(firstMismatch.map(String.init) ?? "-")")
    }
}
