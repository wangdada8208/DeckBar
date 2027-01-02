import Foundation

public struct ClamshellGuideRect: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }

    public func intersects(_ other: ClamshellGuideRect) -> Bool {
        minX < other.maxX && maxX > other.minX && minY < other.maxY && maxY > other.minY
    }
}

public struct ClamshellGuideSize: Equatable, Sendable {
    public let width: Double
    public let height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

public enum ClamshellGuideDiagnostics {
    public static func installLocationBlocker(bundlePath: String) -> String? {
        let normalized = (bundlePath as NSString).standardizingPath
        if normalized == "/Volumes" || normalized.hasPrefix("/Volumes/") {
            return "当前正从磁盘映像运行，请先将 DeckBar 拖入“应用程序”目录后重新打开。"
        }
        if !normalized.hasPrefix("/Applications/") {
            return "当前 DeckBar 未位于“应用程序”目录（/Applications），系统可能会拒绝特权助手授权。请先移入“应用程序”目录后再试。"
        }
        return nil
    }

    public static func showsSeparateDiagnosticBanner(
        isReady: Bool,
        isApprovedAwaitingRuntime: Bool,
        diagnosticMessage: String?
    ) -> Bool {
        guard !isReady, !isApprovedAwaitingRuntime else { return false }
        guard let trimmed = diagnosticMessage?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        return !trimmed.isEmpty
    }

    public static func approvedRuntimeDetailMessage(
        runtimeHealth: ClamshellHelperRuntimeHealth,
        diagnosticMessage: String?
    ) -> String {
        let trimmedDiagnostic = diagnosticMessage?.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .recovering(let recoveryMessage) = runtimeHealth {
            if let trimmedDiagnostic, !trimmedDiagnostic.isEmpty {
                return trimmedDiagnostic
            }
            let trimmedRecovery = recoveryMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedRecovery.isEmpty {
                return trimmedRecovery
            }
            return "助手正在重试恢复上次合盖休眠设置，恢复完成前无法启用合盖运行。完成后本指引将自动收起。"
        }
        if let trimmedDiagnostic,
           !trimmedDiagnostic.isEmpty,
           trimmedDiagnostic != DeckBarErrorFormatter.clamshellApprovedUnresponsiveMessage {
            return trimmedDiagnostic
        }
        return "助手暂时没有响应状态查询，请稍候等待系统拉起，或点击“立即重试检测”。"
    }
}

public enum ClamshellGuideActionBarLayout: Equatable, Sendable {
    case inline
    case twoRow
    case stacked
}

public enum ClamshellGuidePresentationMode: Equatable, Sendable {
    case full
    case compactRail
}

public struct ClamshellGuidePlacement: Equatable, Sendable {
    public let frame: ClamshellGuideRect
    public let mode: ClamshellGuidePresentationMode

    public init(frame: ClamshellGuideRect, mode: ClamshellGuidePresentationMode) {
        self.frame = frame
        self.mode = mode
    }
}

public struct ClamshellGuidePlacementTracker: Equatable, Sendable {
    public private(set) var lastSettingsWindowFrame: ClamshellGuideRect?
    public private(set) var lastVisibleScreenFrame: ClamshellGuideRect?
    public private(set) var hasPositioned = false
    public private(set) var userDidDrag = false
    public private(set) var isRailExpanded = false

    public init() {}

    public mutating func resetForNewSession() {
        lastSettingsWindowFrame = nil
        lastVisibleScreenFrame = nil
        hasPositioned = false
        userDidDrag = false
        isRailExpanded = false
    }

    public mutating func recordUserDrag() {
        userDidDrag = true
    }

    public mutating func setRailExpanded(_ expanded: Bool) {
        isRailExpanded = expanded
    }

    public func shouldReposition(
        settingsWindowFrame: ClamshellGuideRect?,
        visibleScreenFrame: ClamshellGuideRect,
        force: Bool = false
    ) -> Bool {
        guard !userDidDrag else { return false }
        if !hasPositioned || force {
            return true
        }
        return settingsWindowFrame != lastSettingsWindowFrame
            || visibleScreenFrame != lastVisibleScreenFrame
    }

    public mutating func recordAppliedPlacement(
        settingsWindowFrame: ClamshellGuideRect?,
        visibleScreenFrame: ClamshellGuideRect,
        naturalMode: ClamshellGuidePresentationMode
    ) {
        lastSettingsWindowFrame = settingsWindowFrame
        lastVisibleScreenFrame = visibleScreenFrame
        hasPositioned = true
        if naturalMode == .full {
            isRailExpanded = false
        }
    }
}

public enum ClamshellGuideWindowLayout {
    public static let minimumPanelWidth: Double = 260
    public static let minimumNarrowPanelWidth: Double = 180
    public static let compactRailWidth: Double = 48
    public static let defaultCompactRailHeight: Double = 200

    public static func actionBarLayout(forWidth width: Double) -> ClamshellGuideActionBarLayout {
        if width >= 300 { return .inline }
        if width >= 200 { return .twoRow }
        return .stacked
    }

    public static func shouldScrollBody(naturalHeight: Double, frameHeight: Double) -> Bool {
        naturalHeight > frameHeight + 0.5
    }

    public static func settingsActionZone(for settingsWindowFrame: ClamshellGuideRect) -> ClamshellGuideRect {
        let sidebarWidth = min(240.0, settingsWindowFrame.width * 0.32)
        let actionMinX = settingsWindowFrame.minX + sidebarWidth
        return ClamshellGuideRect(
            x: actionMinX,
            y: settingsWindowFrame.minY,
            width: max(0, settingsWindowFrame.maxX - actionMinX),
            height: settingsWindowFrame.height
        )
    }

    public static func frame(
        panelSize: ClamshellGuideSize,
        visibleFrame: ClamshellGuideRect,
        settingsWindowFrame: ClamshellGuideRect?,
        margin: Double = 16,
        gap: Double = 14,
        minimumWidth: Double = minimumPanelWidth
    ) -> ClamshellGuideRect {
        placement(
            panelSize: panelSize,
            visibleFrame: visibleFrame,
            settingsWindowFrame: settingsWindowFrame,
            margin: margin,
            gap: gap,
            minimumWidth: minimumWidth
        ).frame
    }

    public static func placement(
        panelSize: ClamshellGuideSize,
        railHeight: Double = defaultCompactRailHeight,
        visibleFrame: ClamshellGuideRect,
        settingsWindowFrame: ClamshellGuideRect?,
        preferExpandedWhenCompact: Bool = false,
        margin: Double = 16,
        gap: Double = 14,
        minimumWidth: Double = minimumPanelWidth
    ) -> ClamshellGuidePlacement {
        let maxUsableWidth = max(1, visibleFrame.width - margin * 2)
        let preferredWidth = min(panelSize.width, maxUsableWidth)
        let minAllowedWidth = min(preferredWidth, max(1, minimumWidth))
        let minNarrowWidth = min(preferredWidth, max(1, minimumNarrowPanelWidth))
        let height = min(panelSize.height, max(1, visibleFrame.height - margin * 2))

        func clampedX(_ proposedX: Double, width: Double) -> Double {
            min(visibleFrame.maxX - margin - width, max(visibleFrame.minX + margin, proposedX))
        }

        func clampedY(_ proposedY: Double, targetHeight: Double) -> Double {
            min(visibleFrame.maxY - margin - targetHeight, max(visibleFrame.minY + margin, proposedY))
        }

        if let settings = settingsWindowFrame {
            let alignedY = clampedY(settings.maxY - height, targetHeight: height)
            let rightX = max(visibleFrame.minX + margin, settings.maxX + gap)
            let rightAvailable = (visibleFrame.maxX - margin) - rightX
            let leftLimitX = min(visibleFrame.maxX - margin, settings.minX - gap)
            let leftAvailable = leftLimitX - (visibleFrame.minX + margin)

            if rightAvailable >= preferredWidth {
                return ClamshellGuidePlacement(
                    frame: ClamshellGuideRect(x: rightX, y: alignedY, width: preferredWidth, height: height),
                    mode: .full
                )
            }
            if leftAvailable >= preferredWidth {
                return ClamshellGuidePlacement(
                    frame: ClamshellGuideRect(
                        x: leftLimitX - preferredWidth,
                        y: alignedY,
                        width: preferredWidth,
                        height: height
                    ),
                    mode: .full
                )
            }
            if rightAvailable >= minAllowedWidth || leftAvailable >= minAllowedWidth {
                if rightAvailable >= leftAvailable {
                    let compactWidth = min(preferredWidth, floor(rightAvailable))
                    return ClamshellGuidePlacement(
                        frame: ClamshellGuideRect(x: rightX, y: alignedY, width: compactWidth, height: height),
                        mode: .full
                    )
                }
                let compactWidth = min(preferredWidth, floor(leftAvailable))
                return ClamshellGuidePlacement(
                    frame: ClamshellGuideRect(
                        x: leftLimitX - compactWidth,
                        y: alignedY,
                        width: compactWidth,
                        height: height
                    ),
                    mode: .full
                )
            }
            let aboveY = max(visibleFrame.minY + margin, settings.maxY + gap)
            if aboveY + height <= visibleFrame.maxY - margin {
                return ClamshellGuidePlacement(
                    frame: ClamshellGuideRect(
                        x: clampedX(settings.minX, width: preferredWidth),
                        y: aboveY,
                        width: preferredWidth,
                        height: height
                    ),
                    mode: .full
                )
            }
            let belowTopY = min(visibleFrame.maxY - margin, settings.minY - gap)
            let belowY = belowTopY - height
            if belowY >= visibleFrame.minY + margin {
                return ClamshellGuidePlacement(
                    frame: ClamshellGuideRect(
                        x: clampedX(settings.minX, width: preferredWidth),
                        y: belowY,
                        width: preferredWidth,
                        height: height
                    ),
                    mode: .full
                )
            }

            let leftEdgeX = visibleFrame.minX + margin
            let actionZone = settingsActionZone(for: settings)
            let clearanceBeforeActionZone = floor(min(visibleFrame.maxX - margin, actionZone.minX) - leftEdgeX)
            if clearanceBeforeActionZone >= preferredWidth {
                return ClamshellGuidePlacement(
                    frame: ClamshellGuideRect(x: leftEdgeX, y: alignedY, width: preferredWidth, height: height),
                    mode: .full
                )
            }
            if clearanceBeforeActionZone >= minAllowedWidth {
                return ClamshellGuidePlacement(
                    frame: ClamshellGuideRect(x: leftEdgeX, y: alignedY, width: clearanceBeforeActionZone, height: height),
                    mode: .full
                )
            }

            let rightFallbackWidth = floor(rightAvailable)
            let leftFallbackWidth = floor(leftAvailable)
            if rightFallbackWidth > clearanceBeforeActionZone, rightFallbackWidth >= minNarrowWidth {
                let width = min(preferredWidth, rightFallbackWidth)
                return ClamshellGuidePlacement(
                    frame: ClamshellGuideRect(x: rightX, y: alignedY, width: width, height: height),
                    mode: .full
                )
            }
            if leftFallbackWidth > clearanceBeforeActionZone, leftFallbackWidth >= minNarrowWidth {
                let width = min(preferredWidth, leftFallbackWidth)
                return ClamshellGuidePlacement(
                    frame: ClamshellGuideRect(x: leftLimitX - width, y: alignedY, width: width, height: height),
                    mode: .full
                )
            }
            if clearanceBeforeActionZone >= minNarrowWidth {
                let width = min(preferredWidth, clearanceBeforeActionZone)
                return ClamshellGuidePlacement(
                    frame: ClamshellGuideRect(x: leftEdgeX, y: alignedY, width: width, height: height),
                    mode: .full
                )
            }

            let relaxedLeftClearance = floor(min(visibleFrame.maxX, actionZone.minX) - visibleFrame.minX)
            if relaxedLeftClearance >= minNarrowWidth {
                let width = min(preferredWidth, relaxedLeftClearance)
                return ClamshellGuidePlacement(
                    frame: ClamshellGuideRect(x: visibleFrame.minX, y: alignedY, width: width, height: height),
                    mode: .full
                )
            }

            let relaxedRightX = max(visibleFrame.minX, actionZone.maxX)
            let relaxedRightClearance = floor(visibleFrame.maxX - relaxedRightX)
            if relaxedRightClearance >= minNarrowWidth {
                let width = min(preferredWidth, relaxedRightClearance)
                return ClamshellGuidePlacement(
                    frame: ClamshellGuideRect(x: relaxedRightX, y: alignedY, width: width, height: height),
                    mode: .full
                )
            }

            if preferExpandedWhenCompact {
                let expandedX = relaxedRightClearance > relaxedLeftClearance
                    ? visibleFrame.maxX - margin - preferredWidth
                    : leftEdgeX
                return ClamshellGuidePlacement(
                    frame: ClamshellGuideRect(x: expandedX, y: alignedY, width: preferredWidth, height: height),
                    mode: .full
                )
            }

            let railW = min(compactRailWidth, max(1, visibleFrame.width))
            let railH = min(railHeight, max(1, visibleFrame.height - margin * 2))
            let railY = clampedY(settings.maxY - railH, targetHeight: railH)
            let railX: Double
            if rightAvailable >= railW {
                railX = visibleFrame.maxX - margin - railW
            } else if leftAvailable >= railW {
                railX = leftEdgeX
            } else if clearanceBeforeActionZone >= railW {
                railX = leftEdgeX
            } else if relaxedLeftClearance >= railW {
                railX = visibleFrame.minX
            } else if relaxedRightClearance >= railW {
                railX = visibleFrame.maxX - railW
            } else {
                railX = visibleFrame.minX
            }
            return ClamshellGuidePlacement(
                frame: ClamshellGuideRect(x: railX, y: railY, width: railW, height: railH),
                mode: .compactRail
            )
        }

        let fallbackX = max(visibleFrame.minX + margin, visibleFrame.maxX - margin - preferredWidth)
        let fallbackY = clampedY(visibleFrame.maxY - margin - height - 24, targetHeight: height)
        return ClamshellGuidePlacement(
            frame: ClamshellGuideRect(x: fallbackX, y: fallbackY, width: preferredWidth, height: height),
            mode: .full
        )
    }
}

public enum ClamshellHelperRuntimeHealth: Equatable, Sendable {
    case notApplicable
    case unresponsive
    case recovering(message: String)
    case healthy
}

public struct ClamshellAuthGuideCheckResult: Equatable, Sendable {
    public let registrationStatus: ClamshellHelperStatus
    public let runtimeHealth: ClamshellHelperRuntimeHealth
    public let diagnosticMessage: String?

    public init(
        registrationStatus: ClamshellHelperStatus,
        runtimeHealth: ClamshellHelperRuntimeHealth,
        diagnosticMessage: String? = nil
    ) {
        self.registrationStatus = registrationStatus
        self.runtimeHealth = runtimeHealth
        self.diagnosticMessage = diagnosticMessage
    }

    public var isReady: Bool {
        registrationStatus == .ready && runtimeHealth == .healthy
    }

    public var isApprovedAwaitingRuntime: Bool {
        registrationStatus == .ready && !isReady
    }

    public static func evaluate(
        registrationStatus: ClamshellHelperStatus,
        runtimeStatus: ClamshellHelperRuntimeStatus?,
        clamshellError: String?
    ) -> ClamshellAuthGuideCheckResult {
        guard registrationStatus == .ready else {
            let diagnostic: String?
            if case .unavailable(let message) = registrationStatus {
                diagnostic = message
            } else {
                diagnostic = nil
            }
            return ClamshellAuthGuideCheckResult(
                registrationStatus: registrationStatus,
                runtimeHealth: .notApplicable,
                diagnosticMessage: diagnostic
            )
        }

        guard let runtimeStatus else {
            return ClamshellAuthGuideCheckResult(
                registrationStatus: .ready,
                runtimeHealth: .unresponsive,
                diagnosticMessage: clamshellError ?? DeckBarErrorFormatter.clamshellApprovedUnresponsiveMessage
            )
        }

        if runtimeStatus.recoveryPending {
            let message = clamshellError
                ?? DeckBarErrorFormatter.clamshellFailureMessage(runtimeStatus.recoveryErrorMessage, arming: false)
            return ClamshellAuthGuideCheckResult(
                registrationStatus: .ready,
                runtimeHealth: .recovering(message: message),
                diagnosticMessage: message
            )
        }

        return ClamshellAuthGuideCheckResult(
            registrationStatus: .ready,
            runtimeHealth: .healthy,
            diagnosticMessage: nil
        )
    }
}
