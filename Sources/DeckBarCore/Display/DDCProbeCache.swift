import Foundation

/// Tracks optional VCP codes known to be unsupported for each online display
/// so subsequent refreshes skip retrying them until display topology changes.
public struct DDCUnsupportedVCPCache: Equatable, Sendable {
    private var unsupportedCodesByDisplay: [DisplayID: Set<UInt8>] = [:]

    public init() {}

    public func isUnsupported(_ code: VCPCode, for displayID: DisplayID) -> Bool {
        isUnsupported(code.rawValue, for: displayID)
    }

    public func isUnsupported(_ code: UInt8, for displayID: DisplayID) -> Bool {
        unsupportedCodesByDisplay[displayID]?.contains(code) ?? false
    }

    public mutating func markUnsupported(_ code: VCPCode, for displayID: DisplayID) {
        markUnsupported(code.rawValue, for: displayID)
    }

    public mutating func markUnsupported(_ code: UInt8, for displayID: DisplayID) {
        unsupportedCodesByDisplay[displayID, default: []].insert(code)
    }

    public mutating func clearAll() {
        unsupportedCodesByDisplay.removeAll()
    }

    public mutating func prune(retaining onlineDisplayIDs: Set<DisplayID>) {
        unsupportedCodesByDisplay = unsupportedCodesByDisplay.filter { onlineDisplayIDs.contains($0.key) }
    }

    public mutating func reconcileTopology(
        previousDisplayIDs: Set<DisplayID>,
        currentDisplayIDs: Set<DisplayID>
    ) {
        if previousDisplayIDs != currentDisplayIDs {
            clearAll()
        } else {
            prune(retaining: currentDisplayIDs)
        }
    }

    /// Marks an optional VCP code unsupported when the display explicitly
    /// reports `unsupportedVCPCode` or when the read fails after a healthy
    /// brightness read on the same display during the same refresh.
    public static func shouldMarkUnsupported(
        reply: DDCVCPFeatureReply?,
        errorOccurred: Bool,
        brightnessReadSucceeded: Bool
    ) -> Bool {
        if reply?.result == .unsupportedVCPCode {
            return true
        }
        return errorOccurred && brightnessReadSucceeded
    }
}

/// Manages per-display DDC service handles with scoped invalidation so a
/// transport failure on one display does not force IORegistry re-enumeration
/// for other healthy cached displays.
public struct DDCServiceCache<Handle> {
    private var cachedServices: [UInt32: Handle] = [:]
    private var didEnumerateServices = false
    private var displaysNeedingRecovery: Set<UInt32> = []

    public init() {}

    public var hasEnumerated: Bool {
        didEnumerateServices
    }

    public var cachedDisplayIDs: Set<UInt32> {
        Set(cachedServices.keys)
    }

    public func needsRecovery(for displayID: UInt32) -> Bool {
        displaysNeedingRecovery.contains(displayID)
    }

    public mutating func service(
        for displayID: UInt32,
        enumerate: () -> [UInt32: Handle],
        release: (Handle) -> Void
    ) -> Handle? {
        if !didEnumerateServices {
            releaseAll(release: release)
            displaysNeedingRecovery.removeAll()
            cachedServices = enumerate()
            didEnumerateServices = true
            return cachedServices[displayID]
        }

        if displaysNeedingRecovery.remove(displayID) != nil {
            let enumerated = enumerate()
            for (enumeratedID, handle) in enumerated {
                if enumeratedID == displayID {
                    if let existing = cachedServices.updateValue(handle, forKey: enumeratedID) {
                        release(existing)
                    }
                } else if displaysNeedingRecovery.remove(enumeratedID) != nil {
                    if let existing = cachedServices.updateValue(handle, forKey: enumeratedID) {
                        release(existing)
                    }
                } else {
                    // Preserve healthy cached handles for other displays and
                    // release the newly enumerated duplicate handle.
                    release(handle)
                }
            }
        }

        return cachedServices[displayID]
    }

    public mutating func dropService(for displayID: UInt32, release: (Handle) -> Void) {
        if let existing = cachedServices.removeValue(forKey: displayID) {
            release(existing)
        }
        displaysNeedingRecovery.insert(displayID)
    }

    public mutating func invalidate(release: (Handle) -> Void) {
        didEnumerateServices = false
        displaysNeedingRecovery.removeAll()
        releaseAll(release: release)
    }

    public mutating func releaseAll(release: (Handle) -> Void) {
        for handle in cachedServices.values {
            release(handle)
        }
        cachedServices.removeAll()
    }
}

extension DDCServiceCache: Sendable where Handle: Sendable {}
