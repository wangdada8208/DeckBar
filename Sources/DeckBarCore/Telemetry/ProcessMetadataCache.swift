import Foundation

/// App-level metadata resolved for a visible process row (display name,
/// bundle identifier, and platform icon type such as `NSImage` on macOS).
public struct ProcessAppMetadata<Icon> {
    public let localizedName: String?
    public let bundleIdentifier: String?
    public let icon: Icon?

    public init(
        localizedName: String? = nil,
        bundleIdentifier: String? = nil,
        icon: Icon? = nil
    ) {
        self.localizedName = localizedName
        self.bundleIdentifier = bundleIdentifier
        self.icon = icon
    }
}

/// Bounded LRU + TTL cache for process metadata, keyed by PID and validated
/// against `(pid, rawName, startAbsTime)` so reused PIDs never display stale
/// names or icons across popover close/reopen cycles.
public struct ProcessMetadataCache<Icon> {
    public static var defaultCapacity: Int { 128 }
    public static var defaultTTL: Duration { .seconds(300) }

    private struct CacheEntry {
        let rawName: String
        let startAbsTime: UInt64?
        let metadata: ProcessAppMetadata<Icon>
        let cachedAt: ContinuousClock.Instant
        var lastAccessOrder: UInt64
    }

    public let capacity: Int
    public let ttl: Duration

    private var storage: [Int32: CacheEntry] = [:]
    private var accessCounter: UInt64 = 0

    public init(
        capacity: Int = Self.defaultCapacity,
        ttl: Duration = Self.defaultTTL
    ) {
        self.capacity = max(0, capacity)
        self.ttl = ttl
    }

    public var count: Int {
        storage.count
    }

    public var isEmpty: Bool {
        storage.isEmpty
    }

    /// Looks up cached metadata for `(pid, rawName, startAbsTime)`.
    /// Evicts and returns `nil` if the entry has expired or the process
    /// identity no longer matches (PID reuse).
    public mutating func lookup(
        pid: Int32,
        rawName: String,
        startAbsTime: UInt64?,
        now: ContinuousClock.Instant = .now
    ) -> ProcessAppMetadata<Icon>? {
        guard var entry = storage[pid] else { return nil }
        guard !isExpired(entry, now: now),
              entry.rawName == rawName,
              entry.startAbsTime == startAbsTime else {
            storage.removeValue(forKey: pid)
            return nil
        }

        accessCounter &+= 1
        entry.lastAccessOrder = accessCounter
        storage[pid] = entry
        return entry.metadata
    }

    /// Stores metadata for `(pid, rawName, startAbsTime)`, pruning expired
    /// entries first and evicting the least-recently-used entry if at capacity.
    public mutating func store(
        _ metadata: ProcessAppMetadata<Icon>,
        pid: Int32,
        rawName: String,
        startAbsTime: UInt64?,
        now: ContinuousClock.Instant = .now
    ) {
        guard capacity > 0, ttl > .zero else { return }

        if storage[pid] == nil, storage.count >= capacity {
            pruneExpired(now: now)
            while storage.count >= capacity {
                evictLeastRecentlyUsed()
            }
        }

        accessCounter &+= 1
        storage[pid] = CacheEntry(
            rawName: rawName,
            startAbsTime: startAbsTime,
            metadata: metadata,
            cachedAt: now,
            lastAccessOrder: accessCounter
        )
    }

    /// Returns the cached icon for `pid` if present and not expired.
    public func icon(for pid: Int32, now: ContinuousClock.Instant = .now) -> Icon? {
        guard let entry = storage[pid], !isExpired(entry, now: now) else {
            return nil
        }
        return entry.metadata.icon
    }

    /// Removes all entries whose age has reached or exceeded `ttl`.
    public mutating func pruneExpired(now: ContinuousClock.Instant = .now) {
        let expiredPIDs = storage.compactMap { pid, entry in
            isExpired(entry, now: now) ? pid : nil
        }
        for pid in expiredPIDs {
            storage.removeValue(forKey: pid)
        }
    }

    public mutating func removeAll() {
        storage.removeAll()
    }

    private func isExpired(_ entry: CacheEntry, now: ContinuousClock.Instant) -> Bool {
        guard ttl > .zero else { return true }
        return entry.cachedAt.duration(to: now) >= ttl
    }

    private mutating func evictLeastRecentlyUsed() {
        guard let lruPID = storage.min(by: { $0.value.lastAccessOrder < $1.value.lastAccessOrder })?.key else {
            return
        }
        storage.removeValue(forKey: lruPID)
    }
}

extension ProcessMetricsCalculator {
    /// Ranks `entries` to `limit` first, then enriches only those visible rows
    /// via `cache` / `lookup`. If any localized display name differs from its
    /// raw executable name, re-sorts the enriched top slice with
    /// `rankedEntries` to preserve deterministic tie-breaking.
    public static func rankAndEnrich<Icon>(
        from entries: [ProcessUsageEntry],
        category: SystemMetricCategory,
        limit: Int = defaultTopLimit,
        cache: inout ProcessMetadataCache<Icon>,
        now: ContinuousClock.Instant = .now,
        lookup: (ProcessUsageEntry) -> ProcessAppMetadata<Icon>
    ) -> (entries: [ProcessUsageEntry], rawNamesByPID: [Int32: String]) {
        let rankedRaw = rankedEntries(from: entries, category: category, limit: limit)
        guard !rankedRaw.isEmpty else {
            return ([], [:])
        }

        var rawNamesByPID: [Int32: String] = [:]
        rawNamesByPID.reserveCapacity(rankedRaw.count)

        var enriched: [ProcessUsageEntry] = []
        enriched.reserveCapacity(rankedRaw.count)
        var anyNameChanged = false

        for entry in rankedRaw {
            rawNamesByPID[entry.pid] = entry.name

            let metadata: ProcessAppMetadata<Icon>
            if let cached = cache.lookup(
                pid: entry.pid,
                rawName: entry.name,
                startAbsTime: entry.startAbsTime,
                now: now
            ) {
                metadata = cached
            } else {
                let resolved = lookup(entry)
                cache.store(
                    resolved,
                    pid: entry.pid,
                    rawName: entry.name,
                    startAbsTime: entry.startAbsTime,
                    now: now
                )
                metadata = resolved
            }

            let displayName = metadata.localizedName.flatMap { $0.isEmpty ? nil : $0 } ?? entry.name
            let bundleID = metadata.bundleIdentifier ?? entry.bundleIdentifier
            if displayName != entry.name {
                anyNameChanged = true
            }
            if displayName != entry.name || bundleID != entry.bundleIdentifier {
                enriched.append(entry.replacingMetadata(name: displayName, bundleIdentifier: bundleID))
            } else {
                enriched.append(entry)
            }
        }

        if anyNameChanged {
            enriched = rankedEntries(from: enriched, category: category, limit: limit)
        }

        return (enriched, rawNamesByPID)
    }
}
