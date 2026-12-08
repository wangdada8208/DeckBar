#if os(macOS)
import os

enum PowerMeasurementCounters {
    private static let counts = OSAllocatedUnfairLock(initialState: [String: Int]())
    private static let lowPower = OSAllocatedUnfairLock(initialState: false)

    static var simulatedLowPower: Bool {
        get { lowPower.withLock { $0 } }
        set { lowPower.withLock { $0 = newValue } }
    }

    static func increment(_ metric: String) {
        counts.withLock { $0[metric, default: 0] += 1 }
    }

    static func reset() {
        counts.withLock { $0.removeAll(keepingCapacity: true) }
    }

    static func snapshot() -> [String: Int] {
        counts.withLock { $0 }
    }
}
#endif
