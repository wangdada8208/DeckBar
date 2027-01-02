import Foundation

public struct BoundedCostLRUCache<Key: Hashable, Value> {
    fileprivate struct Entry {
        var value: Value
        var cost: Int
        var lastAccessOrder: UInt64
    }

    public let maxEntries: Int
    public let maxTotalCost: Int
    public private(set) var totalCost: Int = 0

    private var storage: [Key: Entry] = [:]
    private var accessCounter: UInt64 = 0

    public init(maxEntries: Int, maxTotalCost: Int) {
        self.maxEntries = max(0, maxEntries)
        self.maxTotalCost = max(0, maxTotalCost)
    }

    public var count: Int {
        storage.count
    }

    public var isEmpty: Bool {
        storage.isEmpty
    }

    public mutating func value(forKey key: Key) -> Value? {
        guard var entry = storage[key] else { return nil }
        accessCounter &+= 1
        entry.lastAccessOrder = accessCounter
        storage[key] = entry
        return entry.value
    }

    public mutating func insert(_ value: Value, forKey key: Key, cost: Int) {
        let normalizedCost = max(0, cost)
        guard maxEntries > 0, maxTotalCost > 0, normalizedCost <= maxTotalCost else {
            removeValue(forKey: key)
            return
        }

        if let existing = storage[key] {
            totalCost -= existing.cost
        }
        accessCounter &+= 1
        storage[key] = Entry(value: value, cost: normalizedCost, lastAccessOrder: accessCounter)
        totalCost += normalizedCost

        while storage.count > maxEntries || totalCost > maxTotalCost {
            var oldestKey: Key?
            var oldestOrder: UInt64 = .max
            for (candidateKey, candidateEntry) in storage where candidateKey != key {
                if oldestKey == nil || candidateEntry.lastAccessOrder < oldestOrder {
                    oldestKey = candidateKey
                    oldestOrder = candidateEntry.lastAccessOrder
                }
            }
            guard let lruKey = oldestKey else {
                break
            }
            if let removed = storage.removeValue(forKey: lruKey) {
                totalCost -= removed.cost
            }
        }
    }

    public mutating func removeValue(forKey key: Key) {
        if let removed = storage.removeValue(forKey: key) {
            totalCost -= removed.cost
        }
    }

    public mutating func prune(retaining validKeys: Set<Key>) {
        let staleKeys = storage.keys.filter { !validKeys.contains($0) }
        for key in staleKeys {
            removeValue(forKey: key)
        }
    }

    public mutating func removeAll() {
        storage.removeAll(keepingCapacity: false)
        totalCost = 0
    }
}

extension BoundedCostLRUCache: Sendable where Key: Sendable, Value: Sendable {}
extension BoundedCostLRUCache.Entry: Sendable where Value: Sendable {}
