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

public enum ClamshellGuideWindowLayout {
    public static func frame(
        panelSize: ClamshellGuideSize,
        visibleFrame: ClamshellGuideRect,
        settingsWindowFrame: ClamshellGuideRect?,
        margin: Double = 16,
        gap: Double = 14
    ) -> ClamshellGuideRect {
        let width = min(panelSize.width, max(1, visibleFrame.width - margin * 2))
        let height = min(panelSize.height, max(1, visibleFrame.height - margin * 2))

        func clampedY(_ proposedY: Double) -> Double {
            min(visibleFrame.maxY - margin - height, max(visibleFrame.minY + margin, proposedY))
        }

        if let settings = settingsWindowFrame {
            let alignedY = clampedY(settings.maxY - height)
            let rightX = settings.maxX + gap
            if rightX + width <= visibleFrame.maxX - margin {
                return ClamshellGuideRect(x: rightX, y: alignedY, width: width, height: height)
            }
            let leftX = settings.minX - gap - width
            if leftX >= visibleFrame.minX + margin {
                return ClamshellGuideRect(x: leftX, y: alignedY, width: width, height: height)
            }
        }

        let fallbackX = max(visibleFrame.minX + margin, visibleFrame.maxX - margin - width)
        let fallbackY = clampedY(visibleFrame.maxY - margin - height - 24)
        return ClamshellGuideRect(x: fallbackX, y: fallbackY, width: width, height: height)
    }
}
