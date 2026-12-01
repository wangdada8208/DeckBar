#if os(macOS)
import AppKit
import SwiftUI

enum DeckBarTheme {
    static let windowWidth: CGFloat = 396
    static let windowHeight: CGFloat = 580
    static let outerPadding: CGFloat = 14
    static let cardSpacing: CGFloat = 10
    static let cardCornerRadius: CGFloat = 14
    static let tileCornerRadius: CGFloat = 15

    static let accent = Color(red: 0.36, green: 0.61, blue: 1.0)
    static let cyan = Color(red: 0.26, green: 0.78, blue: 0.88)
    static let violet = Color(red: 0.57, green: 0.45, blue: 1.0)
    static let green = Color(red: 0.27, green: 0.82, blue: 0.48)
    static let amber = Color(red: 1.0, green: 0.68, blue: 0.24)
    static let red = Color(red: 1.0, green: 0.36, blue: 0.34)

    static let cardFill = Color.primary.opacity(0.048)
    static let cardStroke = Color.primary.opacity(0.08)
    static let quietFill = Color.primary.opacity(0.075)
}

struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.state = .active
        view.blendingMode = .behindWindow
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.state = .active
    }
}

struct DeckBarCard<Content: View>: View {
    private let padding: CGFloat
    private let content: Content

    init(padding: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DeckBarTheme.cardCornerRadius, style: .continuous)
                    .fill(DeckBarTheme.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DeckBarTheme.cardCornerRadius, style: .continuous)
                    .strokeBorder(DeckBarTheme.cardStroke, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.08), radius: 8, x: 0, y: 3)
    }
}

struct DeckBarPill: View {
    let text: String
    var systemImage: String? = nil
    var color: Color = DeckBarTheme.accent

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 9, weight: .semibold))
            }
            Text(text)
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .foregroundStyle(color)
        .background(color.opacity(0.14), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(color.opacity(0.16), lineWidth: 0.7)
        )
    }
}

struct DeckBarMiniBadge: View {
    var size: CGFloat = 27

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.12, green: 0.24, blue: 0.48), Color(red: 0.04, green: 0.08, blue: 0.16)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .strokeBorder(.white.opacity(0.25), lineWidth: 0.8)
                )
            HStack(spacing: 2) {
                Image(systemName: "sun.max.fill")
                    .font(.system(size: size * 0.28, weight: .bold))
                    .foregroundStyle(Color(red: 1.0, green: 0.77, blue: 0.28))
                Image(systemName: "bolt.fill")
                    .font(.system(size: size * 0.27, weight: .bold))
                    .foregroundStyle(Color(red: 0.25, green: 0.82, blue: 1.0))
            }
        }
        .frame(width: size, height: size)
        .shadow(color: DeckBarTheme.accent.opacity(0.3), radius: 5, x: 0, y: 2)
    }
}

struct DeckBarIconButton: View {
    let systemImage: String
    let helpText: String
    let action: () -> Void

    init(systemImage: String, helpText: String, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.helpText = helpText
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.78))
                .frame(width: 27, height: 27)
                .background(DeckBarTheme.quietFill, in: Circle())
                .overlay(
                    Circle()
                        .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.8)
                )
        }
        .buttonStyle(.plain)
        .help(helpText)
    }
}

struct DeckBarSmallActionButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    init(title: String, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.caption.weight(.medium))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(DeckBarTheme.quietFill, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
    }
}

struct ControlCenterSlider: View {
    let systemImage: String
    let level: Double
    var tint: Color = .white
    var minimumLabel: String? = nil
    let onLiveChange: (Double) -> Void
    let onCommit: (Double) -> Void

    @State private var dragValue: Double?

    init(
        systemImage: String,
        level: Double,
        tint: Color = .white,
        minimumLabel: String? = nil,
        onLiveChange: @escaping (Double) -> Void,
        onCommit: @escaping (Double) -> Void
    ) {
        self.systemImage = systemImage
        self.level = level
        self.tint = tint
        self.minimumLabel = minimumLabel
        self.onLiveChange = onLiveChange
        self.onCommit = onCommit
    }

    private var shownLevel: Double {
        min(1, max(0, dragValue ?? level))
    }

    var body: some View {
        VStack(spacing: 3) {
            GeometryReader { geometry in
                let width = max(geometry.size.width, 1)
                let fillWidth = max(28, width * CGFloat(shownLevel))

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.12))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [tint.opacity(0.88), tint],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: fillWidth)
                        .shadow(color: tint.opacity(0.18), radius: 3, x: 0, y: 1)
                    HStack {
                        Image(systemName: systemImage)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Color(red: 0.12, green: 0.18, blue: 0.28))
                            .frame(width: 22, height: 22)
                            .background(.white.opacity(0.92), in: Circle())
                            .padding(.leading, 3)
                        Spacer()
                        Text("\(Int((shownLevel * 100).rounded()))%")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Color.primary.opacity(0.72))
                            .padding(.trailing, 11)
                    }
                }
                .frame(height: 28)
                .contentShape(Capsule())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let nextLevel = min(1, max(0, Double(value.location.x / width)))
                            dragValue = nextLevel
                            onLiveChange(nextLevel)
                        }
                        .onEnded { value in
                            let nextLevel = min(1, max(0, Double(value.location.x / width)))
                            dragValue = nextLevel
                            onCommit(nextLevel)
                            dragValue = nil
                        }
                )
            }
            .frame(height: 28)

            if let minimumLabel {
                HStack {
                    Text("\(minimumLabel) 0%")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("100%")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 3)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(systemImage.contains("speaker") ? "音量" : "亮度")
        .accessibilityValue(Text("\(Int((shownLevel * 100).rounded()))%"))
    }
}

struct LiveAreaChart: View {
    let values: [Double]
    let color: Color
    var height: CGFloat = 34

    var body: some View {
        Canvas { context, size in
            guard values.count > 1, size.width > 2, size.height > 2 else { return }
            let minimum = values.min() ?? 0
            let maximum = values.max() ?? 1
            let spread = maximum - minimum
            var linePath = Path()

            for (index, rawValue) in values.enumerated() {
                let x = size.width * CGFloat(index) / CGFloat(values.count - 1)
                let normalized: Double
                if spread > 0.000_001 {
                    normalized = min(1, max(0, (rawValue - minimum) / spread))
                } else {
                    normalized = 0.5
                }
                let y = size.height - (CGFloat(normalized) * (size.height - 4)) - 2
                let point = CGPoint(x: x, y: y)
                if index == 0 {
                    linePath.move(to: point)
                } else {
                    linePath.addLine(to: point)
                }
            }

            var areaPath = linePath
            areaPath.addLine(to: CGPoint(x: size.width, y: size.height))
            areaPath.addLine(to: CGPoint(x: 0, y: size.height))
            areaPath.closeSubpath()

            context.fill(
                areaPath,
                with: .linearGradient(
                    Gradient(colors: [color.opacity(0.28), color.opacity(0.02)]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            context.stroke(linePath, with: .color(color.opacity(0.95)), lineWidth: 1.7)
        }
        .frame(height: height)
        .background(color.opacity(0.055), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

struct DeckBarProgressBar: View {
    let value: Double
    let color: Color
    var height: CGFloat = 7

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.10))
                Capsule()
                    .fill(color)
                    .frame(width: geometry.size.width * CGFloat(min(1, max(0, value))))
            }
        }
        .frame(height: height)
    }
}

struct InfoBanner: View {
    let text: String
    var systemImage: String = "info.circle"
    var color: Color = DeckBarTheme.accent

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(color.opacity(0.13), lineWidth: 0.8)
        )
    }
}

struct EmptyStateCard: View {
    let title: String
    let message: String
    let systemImage: String
    var buttonTitle: String? = nil
    var buttonAction: (() -> Void)? = nil

    var body: some View {
        DeckBarCard {
            VStack(spacing: 9) {
                Image(systemName: systemImage)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(.secondary)
                    .symbolRenderingMode(.hierarchical)
                Text(title)
                    .font(.headline)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if let buttonTitle, let buttonAction {
                    Button(buttonTitle, action: buttonAction)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }
}
#endif
