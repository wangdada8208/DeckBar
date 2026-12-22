#if os(macOS)
import AppKit
import DeckBarCore

struct MenuBarVisualSnapshot: Equatable {
    let metrics: Set<MenuBarMetric>
    let showsIcon: Bool
    let cpu: Int?
    let upload: MenuBarSummaryFormatter.NetworkRate?
    let download: MenuBarSummaryFormatter.NetworkRate?
    let memory: Int?
    let temperature: Int?
    let quota: Int?

    init(metrics: Set<MenuBarMetric>, telemetry: SystemSnapshot?, quotaRemaining: Double?, showsIcon: Bool = false) {
        self.metrics = metrics
        self.showsIcon = metrics.isEmpty || showsIcon
        cpu = metrics.contains(.cpu) ? Self.rounded(telemetry.map { $0.cpuTotal * 100 }) : nil
        upload = metrics.contains(.network) ? telemetry.map { .init($0.netUpBytesPerSec) } : nil
        download = metrics.contains(.network) ? telemetry.map { .init($0.netDownBytesPerSec) } : nil
        memory =
            metrics.contains(.memory)
            ? Self.rounded(
                telemetry.flatMap { sample in
                    guard sample.memoryTotalBytes > 0 else { return nil }
                    return Double(sample.memoryUsedBytes) / Double(sample.memoryTotalBytes) * 100
                }) : nil
        temperature = metrics.contains(.temperature) ? Self.rounded(telemetry?.cpuTempCelsius, maximum: 999) : nil
        quota = metrics.contains(.quota) ? Self.rounded(quotaRemaining) : nil
    }

    private static func rounded(_ value: Double?, maximum: Double = 100) -> Int? {
        guard let value, value.isFinite else { return nil }
        return Int(min(maximum, max(0, value)).rounded())
    }

}

@MainActor
final class MenuBarStatusView: NSView {
    private static let labelFont = NSFont.systemFont(ofSize: 7, weight: .medium)
    private static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .bold)
    private static let networkFont = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .semibold)
    private static let icon = NSImage(systemSymbolName: DeckBarSymbols.appMenuBar, accessibilityDescription: "DeckBar")?
        .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))

    private var snapshot: MenuBarVisualSnapshot?
    private(set) var moduleFrames: [(metric: MenuBarMetric, rect: NSRect)] = []
    private(set) var preferredWidth: CGFloat = 34

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    @discardableResult
    func apply(_ newSnapshot: MenuBarVisualSnapshot) -> Bool {
        guard newSnapshot != snapshot else { return false }
        if snapshot?.metrics != newSnapshot.metrics || snapshot?.showsIcon != newSnapshot.showsIcon {
            var x: CGFloat = newSnapshot.showsIcon ? 24 : 5
            moduleFrames = MenuBarMetric.allCases.filter(newSnapshot.metrics.contains).map { metric in
                let width: CGFloat
                switch metric {
                case .cpu, .memory: width = 34
                case .network: width = 42
                case .temperature: width = 31
                case .quota: width = 44
                }
                defer { x += width + 5 }
                return (metric, NSRect(x: x, y: 0, width: width, height: 22))
            }
            preferredWidth = moduleFrames.isEmpty ? 34 : x
        }
        snapshot = newSnapshot
        setAccessibilityLabel(accessibilitySummary(newSnapshot))
        needsDisplay = true
        return true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let snapshot else { return }
        let ink = NSColor.labelColor
        let muted = NSColor.secondaryLabelColor
        let midY = (bounds.midY * 2).rounded() / 2

        if snapshot.showsIcon, let icon = Self.icon {
            let symbol = NSImage(size: icon.size, flipped: false) { rect in
                icon.draw(in: rect)
                NSColor.labelColor.setFill()
                rect.fill(using: .sourceIn)
                return true
            }
            let centerX = moduleFrames.isEmpty ? bounds.midX : 11
            symbol.draw(
                at: NSPoint(
                    x: (centerX - icon.size.width / 2).rounded(),
                    y: (midY - icon.size.height / 2).rounded()), from: .zero, operation: .sourceOver, fraction: 1)
        }

        for (metric, rect) in moduleFrames {
            let x = rect.minX
            if x > 5 {
                muted.withAlphaComponent(0.23).setFill()
                NSRect(x: x - 3, y: midY - 6, width: 0.5, height: 12).fill()
            }
            switch metric {
            case .cpu:
                load("CPU", snapshot.cpu, amber: 75, x: x, midY: midY)
            case .memory:
                load("MEM", snapshot.memory, amber: 80, x: x, midY: midY)
            case .network:
                func drawRate(_ arrow: String, _ rate: MenuBarSummaryFormatter.NetworkRate?, y: CGFloat) {
                    let color = rate?.isZero == false ? ink : muted
                    text(arrow, font: Self.networkFont, color: color, x: x + 1, y: y)
                    text(
                        rate?.description ?? "—", font: Self.networkFont, color: color, x: rect.maxX - 2, y: y,
                        rightAligned: true)
                }
                drawRate("↑", snapshot.upload, y: midY)
                drawRate("↓", snapshot.download, y: midY - 9)
            case .temperature:
                text("TMP", font: Self.labelFont, color: muted, x: x + 2, y: midY + 1)
                text(
                    snapshot.temperature.map { "\($0)°" } ?? "—", font: Self.valueFont,
                    color: warningColor(snapshot.temperature, amber: 75, red: 88), x: x + 2, y: midY - 10)
            case .quota:
                let percent = snapshot.quota
                let color =
                    percent.map { $0 <= 5 ? NSColor.systemRed : $0 <= 20 ? .systemOrange : .systemTeal } ?? muted
                let center = NSPoint(x: x + 7.5, y: midY)
                let track = NSBezierPath(ovalIn: NSRect(x: center.x - 6, y: midY - 6, width: 12, height: 12))
                track.lineWidth = 1.5
                muted.withAlphaComponent(0.32).setStroke()
                track.stroke()
                if let percent, percent > 0 {
                    let arc = NSBezierPath()
                    arc.appendArc(
                        withCenter: center, radius: 6, startAngle: 90,
                        endAngle: 90 - 360 * CGFloat(percent) / 100, clockwise: true)
                    arc.lineWidth = 1.5
                    arc.lineCapStyle = .round
                    color.setStroke()
                    arc.stroke()
                }
                text("AI", font: Self.labelFont, color: muted, x: x + 16, y: midY + 1)
                text(percentText(percent), font: Self.valueFont, color: ink, x: x + 16, y: midY - 10)
            }
        }
    }

    private func load(_ label: String, _ value: Int?, amber: Int, x: CGFloat, midY: CGFloat) {
        let color = warningColor(value, amber: amber, red: 90)
        let track = NSRect(x: x + 1, y: midY - 7, width: 2.5, height: 14)
        NSColor.secondaryLabelColor.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: track, xRadius: 1.25, yRadius: 1.25).fill()
        if let value, value > 0 {
            color.setFill()
            var fill = track
            fill.size.height *= CGFloat(value) / 100
            NSBezierPath(roundedRect: fill, xRadius: 1.25, yRadius: min(1.25, fill.height / 2)).fill()
        }
        text(label, font: Self.labelFont, color: .secondaryLabelColor, x: x + 6, y: midY + 1)
        text(percentText(value), font: Self.valueFont, color: color, x: x + 6, y: midY - 10)
    }

    private func warningColor(_ value: Int?, amber: Int, red: Int) -> NSColor {
        guard let value else { return .secondaryLabelColor }
        if value >= red { return .systemRed }
        if value >= amber { return .systemOrange }
        return .labelColor
    }

    private func percentText(_ value: Int?) -> String {
        value.map { "\($0)%" } ?? "—"
    }

    private func text(_ value: String, font: NSFont, color: NSColor, x: CGFloat, y: CGFloat, rightAligned: Bool = false)
    {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let left = rightAligned ? x - value.size(withAttributes: attributes).width : x
        value.draw(at: NSPoint(x: left, y: y), withAttributes: attributes)
    }

    private func accessibilitySummary(_ snapshot: MenuBarVisualSnapshot) -> String {
        var parts = ["DeckBar"]
        if snapshot.metrics.contains(.cpu) { parts.append("CPU \(percentText(snapshot.cpu))") }
        if snapshot.metrics.contains(.network) {
            parts.append("上传 \(snapshot.upload?.description ?? "—")，下载 \(snapshot.download?.description ?? "—")")
        }
        if snapshot.metrics.contains(.memory) { parts.append("内存 \(percentText(snapshot.memory))") }
        if snapshot.metrics.contains(.temperature) {
            parts.append("温度 \(snapshot.temperature.map { "\($0)°" } ?? "—")")
        }
        if snapshot.metrics.contains(.quota) { parts.append("AI 额度 \(percentText(snapshot.quota))") }
        return parts.joined(separator: "，")
    }
}
#endif
