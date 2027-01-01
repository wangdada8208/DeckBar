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
}

public enum ClamshellGuideActionBarLayout: Equatable, Sendable {
    case inline
    case twoRow
    case stacked
}

public enum ClamshellGuideWindowLayout {
    public static let minimumPanelWidth: Double = 260
    public static let minimumNarrowPanelWidth: Double = 180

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
        let maxUsableWidth = max(1, visibleFrame.width - margin * 2)
        let preferredWidth = min(panelSize.width, maxUsableWidth)
        let minAllowedWidth = min(preferredWidth, max(1, minimumWidth))
        let height = min(panelSize.height, max(1, visibleFrame.height - margin * 2))

        func clampedX(_ proposedX: Double, width: Double) -> Double {
            min(visibleFrame.maxX - margin - width, max(visibleFrame.minX + margin, proposedX))
        }

        func clampedY(_ proposedY: Double) -> Double {
            min(visibleFrame.maxY - margin - height, max(visibleFrame.minY + margin, proposedY))
        }

        if let settings = settingsWindowFrame {
            let alignedY = clampedY(settings.maxY - height)
            let rightX = max(visibleFrame.minX + margin, settings.maxX + gap)
            let rightAvailable = (visibleFrame.maxX - margin) - rightX
            let leftLimitX = min(visibleFrame.maxX - margin, settings.minX - gap)
            let leftAvailable = leftLimitX - (visibleFrame.minX + margin)

            if rightAvailable >= preferredWidth {
                return ClamshellGuideRect(x: rightX, y: alignedY, width: preferredWidth, height: height)
            }
            if leftAvailable >= preferredWidth {
                return ClamshellGuideRect(
                    x: leftLimitX - preferredWidth,
                    y: alignedY,
                    width: preferredWidth,
                    height: height
                )
            }
            if rightAvailable >= minAllowedWidth || leftAvailable >= minAllowedWidth {
                if rightAvailable >= leftAvailable {
                    let compactWidth = min(preferredWidth, floor(rightAvailable))
                    return ClamshellGuideRect(x: rightX, y: alignedY, width: compactWidth, height: height)
                }
                let compactWidth = min(preferredWidth, floor(leftAvailable))
                return ClamshellGuideRect(
                    x: leftLimitX - compactWidth,
                    y: alignedY,
                    width: compactWidth,
                    height: height
                )
            }
            let aboveY = max(visibleFrame.minY + margin, settings.maxY + gap)
            if aboveY + height <= visibleFrame.maxY - margin {
                return ClamshellGuideRect(
                    x: clampedX(settings.minX, width: preferredWidth),
                    y: aboveY,
                    width: preferredWidth,
                    height: height
                )
            }
            let belowTopY = min(visibleFrame.maxY - margin, settings.minY - gap)
            let belowY = belowTopY - height
            if belowY >= visibleFrame.minY + margin {
                return ClamshellGuideRect(
                    x: clampedX(settings.minX, width: preferredWidth),
                    y: belowY,
                    width: preferredWidth,
                    height: height
                )
            }

            let leftEdgeX = visibleFrame.minX + margin
            let actionZone = settingsActionZone(for: settings)
            let clearanceBeforeActionZone = floor(min(visibleFrame.maxX - margin, actionZone.minX) - leftEdgeX)
            if clearanceBeforeActionZone >= preferredWidth {
                return ClamshellGuideRect(x: leftEdgeX, y: alignedY, width: preferredWidth, height: height)
            }
            if clearanceBeforeActionZone >= minAllowedWidth {
                return ClamshellGuideRect(x: leftEdgeX, y: alignedY, width: clearanceBeforeActionZone, height: height)
            }

            let rightFallbackWidth = floor(rightAvailable)
            let leftFallbackWidth = floor(leftAvailable)
            if rightFallbackWidth > clearanceBeforeActionZone, rightFallbackWidth >= 1 {
                let width = min(preferredWidth, rightFallbackWidth)
                return ClamshellGuideRect(x: rightX, y: alignedY, width: width, height: height)
            }
            if leftFallbackWidth > clearanceBeforeActionZone, leftFallbackWidth >= 1 {
                let width = min(preferredWidth, leftFallbackWidth)
                return ClamshellGuideRect(x: leftLimitX - width, y: alignedY, width: width, height: height)
            }
            if clearanceBeforeActionZone >= minimumNarrowPanelWidth {
                let width = min(preferredWidth, clearanceBeforeActionZone)
                return ClamshellGuideRect(x: leftEdgeX, y: alignedY, width: width, height: height)
            }

            let relaxedLeftClearance = floor(min(visibleFrame.maxX, actionZone.minX) - visibleFrame.minX)
            if relaxedLeftClearance > clearanceBeforeActionZone, relaxedLeftClearance >= 1 {
                let width = min(preferredWidth, relaxedLeftClearance)
                return ClamshellGuideRect(x: visibleFrame.minX, y: alignedY, width: width, height: height)
            }
            if clearanceBeforeActionZone >= 1 {
                let width = min(preferredWidth, clearanceBeforeActionZone)
                return ClamshellGuideRect(x: leftEdgeX, y: alignedY, width: width, height: height)
            }

            let relaxedRightX = max(visibleFrame.minX, actionZone.maxX)
            let relaxedRightClearance = floor(visibleFrame.maxX - relaxedRightX)
            if relaxedRightClearance >= 1 {
                let width = min(preferredWidth, relaxedRightClearance)
                return ClamshellGuideRect(x: relaxedRightX, y: alignedY, width: width, height: height)
            }
            return ClamshellGuideRect(x: leftEdgeX, y: alignedY, width: minAllowedWidth, height: height)
        }

        let fallbackX = max(visibleFrame.minX + margin, visibleFrame.maxX - margin - preferredWidth)
        let fallbackY = clampedY(visibleFrame.maxY - margin - height - 24)
        return ClamshellGuideRect(x: fallbackX, y: fallbackY, width: preferredWidth, height: height)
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
