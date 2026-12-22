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
        case .basicTelemetry: "菜单栏基础监控"
        case .softwareDimming: "软件亮度调节"
        case .clipboardHistory: "剪贴板历史（20 条）"
        case .bluetoothPeripheralList: "蓝牙外设查看"
        case .externalVolumeEject: "外接硬盘安全推出"
        case .keepAwakeDisplay: "亮屏防休眠"
        case .autoUpdate: "应用内一键自动更新"
        case .agentQuota: "AI 编程额度聚合与提醒"
        case .bluetoothMicRouting: "耳机高音质保护与麦克风调度"
        case .usbCDiagnostics: "USB-C 线缆与端口瓶颈诊断"
        case .processDrilldown: "系统进程占用下钻与管理"
        case .ddcHardwareBrightness: "外接屏 DDC 硬件亮度同步"
        case .clamshellKeepAwake: "合盖防休眠"
        case .smoothMouseScroll: "鼠标平滑滚动"
        case .clipboardProFeatures: "剪贴板置顶 / 大图 / 自动粘贴"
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

    /// Official builds (compiled with `-DDECKBAR_OFFICIAL_DISTRIBUTION`) always
    /// enforce Pro gating and compile out the source-build bypass. Source
    /// builders can opt out explicitly with `DECKBAR_SOURCE_BUILD=1` unless
    /// `DECKBAR_DISTRIBUTION=official` is set.
    public static func isSourceBuildBypassEnabled(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        #if DECKBAR_OFFICIAL_DISTRIBUTION
        return false
        #else
        if environment["DECKBAR_DISTRIBUTION"]?.lowercased() == "official" {
            return false
        }
        return environment["DECKBAR_SOURCE_BUILD"] == "1"
        #endif
    }
}
