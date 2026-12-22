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

    public var benefitDescription: String {
        switch self {
        case .basicTelemetry: "实时展示 CPU、内存、网络与温度等基础系统指标。"
        case .softwareDimming: "使用软件遮罩快速调节内置与外接显示器亮度。"
        case .clipboardHistory: "自动记录最近 20 条剪贴板历史并跳过密码应用。"
        case .bluetoothPeripheralList: "快速查看已连接的蓝牙外设电量与充电状态。"
        case .externalVolumeEject: "一键安全推出外接硬盘、U 盘与磁盘镜像。"
        case .keepAwakeDisplay: "灵活保持 Mac 亮屏不休眠，支持定时与电量阈值。"
        case .autoUpdate: "在应用内直接检测、校验并安装最新版本。"
        case .agentQuota: "聚合 Claude Code、Codex、Cursor、Devin 与 Antigravity 的实时额度与低额提醒。"
        case .bluetoothMicRouting: "保护蓝牙耳机高音质播放，并支持跟随系统、电脑麦与耳机麦三档调度。"
        case .usbCDiagnostics: "查看 USB-C / 雷雳端口当前协商速率、PD 供电功率与 DP 视频通道瓶颈诊断。"
        case .processDrilldown: "查看各进程 CPU 与内存占用，支持一键结束异常进程。"
        case .ddcHardwareBrightness: "通过 DDC/CI 直接同步调节外接显示器硬件亮度与音量。"
        case .clamshellKeepAwake: "合上笔记本屏幕盖后保持系统持续运行，支持低电量与过热自动保护。"
        case .smoothMouseScroll: "将外接鼠标离散滚轮刻度转为流畅的逐帧滚动，支持自定义顺滑度。"
        case .clipboardProFeatures: "解锁剪贴板条目的置顶收藏、更多历史保留、大图预览与点击直接粘贴。"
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
