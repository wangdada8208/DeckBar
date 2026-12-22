import Foundation

public enum DeckBarFeature: String, Equatable, Sendable, CaseIterable {
    // Free tier (always unlocked)
    case basicTelemetry
    case softwareDimming
    case clipboardHistory
    case bluetoothPeripheralList
    case externalVolumeEject
    case keepAwakeDisplay
    case autoUpdate

    // Pro tier (unlocked with valid Ed25519 license key)
    case agentQuota
    case bluetoothMicRouting
    case usbCDiagnostics
    case processDrilldown
    case ddcHardwareBrightness
    case clamshellKeepAwake
    case smoothMouseScroll
    case clipboardProFeatures

    public var requiresPro: Bool {
        switch self {
        case .basicTelemetry,
             .softwareDimming,
             .clipboardHistory,
             .bluetoothPeripheralList,
             .externalVolumeEject,
             .keepAwakeDisplay,
             .autoUpdate:
            false
        case .agentQuota,
             .bluetoothMicRouting,
             .usbCDiagnostics,
             .processDrilldown,
             .ddcHardwareBrightness,
             .clamshellKeepAwake,
             .smoothMouseScroll,
             .clipboardProFeatures:
            true
        }
    }

    public var displayName: String {
        switch self {
        case .basicTelemetry: CoreL10n.featureBasicTelemetry
        case .softwareDimming: CoreL10n.featureSoftwareDimming
        case .clipboardHistory: CoreL10n.featureClipboardHistory
        case .bluetoothPeripheralList: CoreL10n.featureBluetoothPeripheralList
        case .externalVolumeEject: CoreL10n.featureExternalVolumeEject
        case .keepAwakeDisplay: CoreL10n.featureKeepAwakeDisplay
        case .autoUpdate: CoreL10n.featureAutoUpdate
        case .agentQuota: CoreL10n.featureAgentQuota
        case .bluetoothMicRouting: CoreL10n.featureBluetoothMicRouting
        case .usbCDiagnostics: CoreL10n.featureUsbCDiagnostics
        case .processDrilldown: CoreL10n.featureProcessDrilldown
        case .ddcHardwareBrightness: CoreL10n.featureDDCHardwareBrightness
        case .clamshellKeepAwake: CoreL10n.featureClamshellKeepAwake
        case .smoothMouseScroll: CoreL10n.featureSmoothMouseScroll
        case .clipboardProFeatures: CoreL10n.featureClipboardProFeatures
        }
    }
}

public struct DeckBarFeatureGate: Equatable, Sendable {
    public static let freeClipboardMaxEntries = 20
    public static let proClipboardMaxEntries = ClipboardHistoryStore.defaultMaxEntries

    public let tier: LicenseTier
    public let isGateEnforced: Bool

    public init(tier: LicenseTier, isGateEnforced: Bool = true) {
        self.tier = tier
        self.isGateEnforced = isGateEnforced
    }

    public var effectiveTier: LicenseTier {
        isGateEnforced ? tier : .pro
    }

    public var isProUnlocked: Bool {
        effectiveTier == .pro
    }

    public func isUnlocked(_ feature: DeckBarFeature) -> Bool {
        if !feature.requiresPro {
            return true
        }
        return isProUnlocked
    }

    public var maxClipboardEntries: Int {
        isUnlocked(.clipboardProFeatures) ? Self.proClipboardMaxEntries : Self.freeClipboardMaxEntries
    }

    /// Official builds enforce Pro gating by default. Source builders can opt
    /// out explicitly with `DECKBAR_SOURCE_BUILD=1` unless the app is marked as
    /// `DECKBAR_DISTRIBUTION=official`.
    public static func isSourceBuildBypassEnabled(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if environment["DECKBAR_DISTRIBUTION"]?.lowercased() == "official" {
            return false
        }
        return environment["DECKBAR_SOURCE_BUILD"] == "1"
    }
}
