import Foundation

public enum DeckBarPopoverSurfaceKind: String, CaseIterable, Hashable, Sendable, Codable {
    case main
    case settings
    case onboarding
}

public enum DeckBarPopoverTabKind: String, CaseIterable, Hashable, Sendable, Codable {
    case display
    case system
    case ports
    case quota
}

public enum DeckBarQuickPanelKind: String, CaseIterable, Hashable, Sendable, Codable {
    case none
    case keepAwake
    case clamshell
}

public struct DeckBarPopoverLayoutInput: Equatable, Sendable {
    public var surface: DeckBarPopoverSurfaceKind
    public var selectedTab: DeckBarPopoverTabKind
    public var showsUpdateBanner: Bool
    public var quickPanel: DeckBarQuickPanelKind
    public var displayCount: Int
    public var displayVolumeControlCount: Int
    public var hasDisplayError: Bool
    public var telemetryIsAvailable: Bool
    public var hasTelemetryError: Bool
    public var usbCPortCount: Int
    public var usbCIsRefreshing: Bool
    public var hasUSBError: Bool
    public var quotaSnapshotCount: Int
    public var hasQuotaError: Bool

    public init(
        surface: DeckBarPopoverSurfaceKind = .main,
        selectedTab: DeckBarPopoverTabKind = .display,
        showsUpdateBanner: Bool = false,
        quickPanel: DeckBarQuickPanelKind = .none,
        displayCount: Int = 1,
        displayVolumeControlCount: Int = 0,
        hasDisplayError: Bool = false,
        telemetryIsAvailable: Bool = true,
        hasTelemetryError: Bool = false,
        usbCPortCount: Int = 0,
        usbCIsRefreshing: Bool = false,
        hasUSBError: Bool = false,
        quotaSnapshotCount: Int = 0,
        hasQuotaError: Bool = false
    ) {
        self.surface = surface
        self.selectedTab = selectedTab
        self.showsUpdateBanner = showsUpdateBanner
        self.quickPanel = quickPanel
        self.displayCount = max(0, displayCount)
        self.displayVolumeControlCount = max(0, displayVolumeControlCount)
        self.hasDisplayError = hasDisplayError
        self.telemetryIsAvailable = telemetryIsAvailable
        self.hasTelemetryError = hasTelemetryError
        self.usbCPortCount = max(0, usbCPortCount)
        self.usbCIsRefreshing = usbCIsRefreshing
        self.hasUSBError = hasUSBError
        self.quotaSnapshotCount = max(0, quotaSnapshotCount)
        self.hasQuotaError = hasQuotaError
    }
}

public enum DeckBarPopoverHeightPlanner {
    public static let minimumHeight: Double = 340
    public static let maximumHeight: Double = 520
    public static let keepAwakePanelHeight: Double = 48
    public static let clamshellPanelHeight: Double = 116

    private static let outerVerticalPadding: Double = 28
    private static let mainChromeHeight: Double = outerVerticalPadding + 30 + 10 + 64 + 10 + 32 + 10
    private static let updateBannerHeight: Double = 56
    private static let contentSafetyCap: Double = 330

    public static func preferredHeight(for input: DeckBarPopoverLayoutInput) -> Double {
        switch input.surface {
        case .onboarding:
            return clamp(500)
        case .settings:
            return clamp(500)
        case .main:
            var height = mainChromeHeight + contentHeight(for: input)
            if input.showsUpdateBanner {
                height += updateBannerHeight
            }
            switch input.quickPanel {
            case .none:
                break
            case .keepAwake:
                height += keepAwakePanelHeight + 8
            case .clamshell:
                height += clamshellPanelHeight + 8
            }
            return clamp(height.rounded(.up))
        }
    }

    public static func clamp(_ height: Double) -> Double {
        min(maximumHeight, max(minimumHeight, height))
    }

    private static func contentHeight(for input: DeckBarPopoverLayoutInput) -> Double {
        switch input.selectedTab {
        case .display:
            return displayContentHeight(for: input)
        case .system:
            return systemContentHeight(for: input)
        case .ports:
            return portsContentHeight(for: input)
        case .quota:
            return quotaContentHeight(for: input)
        }
    }

    private static func displayContentHeight(for input: DeckBarPopoverLayoutInput) -> Double {
        var height: Double = 4 + 30 + 10 + 86
        if input.displayCount == 0 {
            height += 150
        } else {
            height += Double(input.displayCount) * 118
            height += Double(min(input.displayVolumeControlCount, input.displayCount)) * 38
            height += Double(max(0, input.displayCount - 1)) * 10
        }
        if input.hasDisplayError {
            height += 42
        }
        return min(contentSafetyCap, height)
    }

    private static func systemContentHeight(for input: DeckBarPopoverLayoutInput) -> Double {
        var height = input.telemetryIsAvailable ? 280.0 : 170.0
        if input.hasTelemetryError {
            height += 42
        }
        return min(contentSafetyCap, height)
    }

    private static func portsContentHeight(for input: DeckBarPopoverLayoutInput) -> Double {
        var height: Double = 4 + 32 + 10 + 48
        if input.hasUSBError {
            height += 42
        }
        if input.usbCIsRefreshing && input.usbCPortCount == 0 {
            height += 82
        } else if input.usbCPortCount == 0 {
            height += 150
        } else {
            height += Double(input.usbCPortCount) * 170
            height += Double(max(0, input.usbCPortCount - 1)) * 10
        }
        return min(contentSafetyCap, height)
    }

    private static func quotaContentHeight(for input: DeckBarPopoverLayoutInput) -> Double {
        var height: Double = 4 + 32 + 10
        if input.hasQuotaError {
            height += 42
        }
        if input.quotaSnapshotCount == 0 {
            height += 150
        } else {
            height += Double(input.quotaSnapshotCount) * 126
            height += Double(max(0, input.quotaSnapshotCount - 1)) * 10
        }
        return min(contentSafetyCap, height)
    }
}
