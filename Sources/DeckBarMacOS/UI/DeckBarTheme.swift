#if os(macOS)
import AppKit
import DeckBarCore
import SwiftUI

enum DeckBarTheme {
    static let windowWidth: CGFloat = 396
    static let defaultWindowHeight: CGFloat = 452
    static let maximumWindowHeight: CGFloat = 520
    static let outerPadding: CGFloat = 14
    static let cardSpacing: CGFloat = 10
    static let cardCornerRadius: CGFloat = 16
    static let tileCornerRadius: CGFloat = 17

    static let accent = Color(red: 0.36, green: 0.61, blue: 1.0)
    static let cyan = Color(red: 0.26, green: 0.78, blue: 0.88)
    static let violet = Color(red: 0.57, green: 0.45, blue: 1.0)
    static let green = Color(red: 0.27, green: 0.82, blue: 0.48)
    static let amber = Color(red: 1.0, green: 0.68, blue: 0.24)
    static let red = Color(red: 1.0, green: 0.36, blue: 0.34)

    static let cardFill = Color.primary.opacity(0.048)

    static let spring = Animation.spring(response: 0.34, dampingFraction: 0.72)
    static let quickSpring = Animation.spring(response: 0.28, dampingFraction: 0.76)
}

struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.state = .active
        view.blendingMode = .behindWindow
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .popover
        nsView.state = .active
    }
}

private struct DeckBarGlassFill<ShapeType: InsettableShape>: View {
    let shape: ShapeType
    let tint: Color?
    let interactive: Bool

    var body: some View {
        ZStack {
            shape.fill(DeckBarTheme.cardFill)
            shape.fill(
                LinearGradient(
                    colors: [
                        .white.opacity(interactive ? 0.20 : 0.15),
                        .white.opacity(0.035),
                        .black.opacity(0.035)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            if let tint {
                shape.fill(tint.opacity(0.10))
            }
            shape.strokeBorder(
                LinearGradient(
                    colors: [
                        .white.opacity(0.32),
                        .white.opacity(0.06),
                        .white.opacity(0.14)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 1
            )
        }
    }
}

extension View {
    func deckBarGlass<ShapeType: InsettableShape>(
        in shape: ShapeType,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        background(DeckBarGlassFill(shape: shape, tint: tint, interactive: interactive))
    }

    @ViewBuilder
    func deckBarNativeGlass<ShapeType: InsettableShape>(
        in shape: ShapeType,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            if interactive, let tint {
                self.glassEffect(.regular.tint(tint).interactive(), in: shape)
            } else if interactive {
                self.glassEffect(.regular.interactive(), in: shape)
            } else if let tint {
                self.glassEffect(.regular.tint(tint), in: shape)
            } else {
                self.glassEffect(.regular, in: shape)
            }
        } else {
            self.background(DeckBarGlassFill(shape: shape, tint: tint, interactive: interactive))
        }
        #else
        self.background(DeckBarGlassFill(shape: shape, tint: tint, interactive: interactive))
        #endif
    }
}

struct DeckBarGlassEffectContainer<Content: View>: View {
    let spacing: CGFloat?
    @ViewBuilder let content: Content

    init(spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

struct DeckBarPressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.965 : 1)
            .opacity(configuration.isPressed ? 0.86 : 1)
            .animation(reduceMotion ? nil : DeckBarTheme.quickSpring, value: configuration.isPressed)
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
            .deckBarGlass(in: RoundedRectangle(cornerRadius: DeckBarTheme.cardCornerRadius, style: .continuous))
    }
}

struct DeckBarSwitch: View {
    let isOn: Binding<Bool>

    var body: some View {
        Toggle("", isOn: isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
    }
}

struct DeckBarSettingToggle: View {
    let title: String
    let detail: String
    let isOn: Binding<Bool>
    /// Compact rows use the smaller caption pair + tighter spacing
    /// (formerly `DeckBarCompactToggle`, used by the peripherals tab).
    var compact = false

    var body: some View {
        HStack(spacing: compact ? 8 : 10) {
            if compact {
                DeckBarTextPair(title: title, detail: detail)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: compact ? 4 : 0)
            DeckBarSwitch(isOn: isOn)
        }
    }
}

struct DeckBarCapsuleToggleStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 5) {
                configuration.label
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(configuration.isOn ? .primary : .secondary)
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(configuration.isOn ? DeckBarTheme.accent.opacity(0.75) : Color.primary.opacity(0.14))
                        .frame(width: 26, height: 16)
                    Circle()
                        .fill(.white)
                        .frame(width: 12, height: 12)
                        .padding(2)
                        .shadow(color: .black.opacity(0.15), radius: 1, x: 0, y: 0.5)
                }
                .accessibilityHidden(true)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .contentShape(Capsule())
            .deckBarGlass(in: Capsule(), interactive: true)
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: configuration.isOn)
        .accessibilityRemoveTraits(.isButton)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? "开" : "关")
    }
}

struct CompactCapsuleToggle: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(title, isOn: $isOn)
            .toggleStyle(DeckBarCapsuleToggleStyle())
    }
}

struct DeckBarSegmentedControl<Option: Hashable>: View {
    let options: [Option]
    let selection: Option
    let namespaceID: Namespace.ID
    let matchedGeometryID: String
    let height: CGFloat
    let itemSpacing: CGFloat
    let iconSize: CGFloat
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    let unselectedOpacity: Double
    let title: (Option) -> String
    let systemImage: (Option) -> String
    let selectedTint: (Option) -> Color?
    let iconColor: (Option, Bool) -> Color?
    let onSelect: (Option) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        options: [Option],
        selection: Option,
        namespaceID: Namespace.ID,
        matchedGeometryID: String,
        height: CGFloat = 32,
        itemSpacing: CGFloat = 3,
        iconSize: CGFloat = 10.5,
        horizontalPadding: CGFloat = 4,
        verticalPadding: CGFloat = 6,
        unselectedOpacity: Double = 0.62,
        title: @escaping (Option) -> String,
        systemImage: @escaping (Option) -> String,
        selectedTint: @escaping (Option) -> Color? = { _ in nil },
        iconColor: @escaping (Option, Bool) -> Color? = { _, _ in nil },
        onSelect: @escaping (Option) -> Void
    ) {
        self.options = options
        self.selection = selection
        self.namespaceID = namespaceID
        self.matchedGeometryID = matchedGeometryID
        self.height = height
        self.itemSpacing = itemSpacing
        self.iconSize = iconSize
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.unselectedOpacity = unselectedOpacity
        self.title = title
        self.systemImage = systemImage
        self.selectedTint = selectedTint
        self.iconColor = iconColor
        self.onSelect = onSelect
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isSelected = selection == option
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.88)) {
                        onSelect(option)
                    }
                } label: {
                    ZStack {
                        if isSelected {
                            Capsule()
                                .fill(Color.primary.opacity(0.14))
                                .overlay(
                                    Capsule()
                                        .strokeBorder(
                                            LinearGradient(
                                                colors: [.white.opacity(0.30), .white.opacity(0.07)],
                                                startPoint: .top,
                                                endPoint: .bottom
                                            ),
                                            lineWidth: 0.8
                                        )
                                )
                                .deckBarNativeGlass(in: Capsule(), tint: selectedTint(option))
                                .matchedGeometryEffect(id: matchedGeometryID, in: namespaceID)
                        }
                        HStack(spacing: itemSpacing) {
                            segmentIcon(for: option, isSelected: isSelected)
                            Text(title(option))
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(unselectedOpacity))
                        .padding(.horizontal, horizontalPadding)
                        .padding(.vertical, verticalPadding)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Capsule())
                }
                .buttonStyle(DeckBarPressButtonStyle())
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityRemoveTraits(isSelected ? [] : .isSelected)
            }
        }
        .padding(3)
        .deckBarGlass(in: Capsule())
        .frame(height: height)
    }

    @ViewBuilder
    private func segmentIcon(for option: Option, isSelected: Bool) -> some View {
        if let tint = iconColor(option, isSelected) {
            Image(systemName: systemImage(option))
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
        } else {
            Image(systemName: systemImage(option))
                .font(.system(size: iconSize, weight: .semibold))
                .accessibilityHidden(true)
        }
    }
}


struct DeckBarTextPair: View {
    let title: String
    let detail: String
    var prominent: Bool = false
    var monospacedDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(prominent ? .subheadline.weight(.semibold) : .caption.weight(.semibold))
            detailText
                .font(prominent ? .caption : .caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var detailText: some View {
        if monospacedDetail {
            Text(detail).monospacedDigit()
        } else {
            Text(detail)
        }
    }
}

struct DeckBarIconBadge: View {
    let systemImage: String
    var color: Color = .secondary
    var size: CGFloat = 28
    var iconSize: CGFloat = 14

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: iconSize, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    }
}

struct DeckBarSectionTitle: View {
    let title: String
    let systemImage: String
    let tint: Color

    var body: some View {
        HStack(spacing: 5) {
            DeckBarIconBadge(systemImage: systemImage, color: tint, size: 19, iconSize: 10)
                .accessibilityHidden(true)
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
        }
    }
}

struct DeckBarCompactEmptyRow: View {
    let systemImage: String
    let title: String
    let detail: String

    var body: some View {
        DeckBarCard(padding: 10) {
            HStack(spacing: 9) {
                DeckBarIconBadge(systemImage: systemImage, color: .secondary)
                DeckBarTextPair(title: title, detail: detail)
                Spacer(minLength: 0)
            }
        }
    }
}

struct DeckBarGlassTextButton: View {
    let title: String
    let systemImage: String?
    var busy = false
    var disabled = false
    var helpText: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if busy {
                    ProgressView().controlSize(.mini)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 9, weight: .bold))
                }
                Text(title)
                    .font(.caption2.weight(.semibold))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .contentShape(Capsule())
            .deckBarGlass(in: Capsule(), interactive: true)
        }
        .buttonStyle(DeckBarPressButtonStyle())
        .disabled(disabled)
        .help(helpText ?? "")
    }
}

struct MenuBarMetricToggles: View {
    let model: DeckBarAppModel

    var body: some View {
        ForEach(MenuBarMetric.allCases, id: \.self) { metric in
            Toggle(metric.title, isOn: Binding(
                get: { model.enabledMenuBarMetrics.contains(metric) },
                set: { model.setMenuBarItem(metric, enabled: $0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .font(.subheadline)
            .disabled(!model.showsMenuBarSummary)
        }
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
        .foregroundStyle(.primary)
        .background(color.opacity(0.16), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(color.opacity(0.22), lineWidth: 0.7)
        )
        .overlay(alignment: .top) {
            Capsule()
                .fill(.white.opacity(0.14))
                .frame(height: 1)
                .padding(.horizontal, 8)
        }
    }
}

struct DeckBarMiniBadge: View {
    var size: CGFloat = 27

    @MainActor
    private static let bundledImage: NSImage? = {
        if let icnsURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: icnsURL) {
            return image
        }
        if Bundle.main.bundleURL.pathExtension == "app" {
            return NSApp.applicationIconImage
        }
        return nil
    }()

    var body: some View {
        Group {
            if let image = Self.bundledImage {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(1, contentMode: .fit)
            } else {
                prismDeckFallback
            }
        }
        .frame(width: size, height: size)
        .shadow(color: DeckBarTheme.accent.opacity(0.28), radius: size >= 48 ? 9 : 5, x: 0, y: size >= 48 ? 4 : 2)
    }

    private var prismDeckFallback: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.11, green: 0.14, blue: 0.27), Color(red: 0.05, green: 0.07, blue: 0.14)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                        .strokeBorder(.white.opacity(0.26), lineWidth: max(0.7, size * 0.025))
                )

            VStack(spacing: size * 0.08) {
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.85, green: 0.94, blue: 1.0), Color(red: 0.62, green: 0.78, blue: 0.90)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(.white.opacity(0.55), lineWidth: max(0.5, size * 0.015))
                    )
                    .frame(width: size * 0.54, height: size * 0.11)

                RoundedRectangle(cornerRadius: size * 0.11, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.90, green: 0.94, blue: 0.98), Color(red: 0.71, green: 0.78, blue: 0.86)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: size * 0.11, style: .continuous)
                            .strokeBorder(.white.opacity(0.58), lineWidth: max(0.6, size * 0.018))
                    )
                    .frame(width: size * 0.56, height: size * 0.38)
            }
        }
    }
}

struct DeckBarIconButton: View {
    let systemImage: String
    var nativeGlass = false
    let helpText: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            let icon = Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.86))
                .frame(width: 29, height: 29)
                .contentShape(Circle())
            if nativeGlass {
                icon.deckBarNativeGlass(in: Circle(), interactive: true)
            } else {
                icon.deckBarGlass(in: Circle(), interactive: true)
            }
        }
        .buttonStyle(DeckBarPressButtonStyle())
        .help(helpText)
    }
}

struct DeckBarSmallActionButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.caption.weight(.medium))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Capsule())
            .deckBarGlass(in: Capsule(), interactive: true)
        }
        .buttonStyle(DeckBarPressButtonStyle())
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
                        .fill(Color.primary.opacity(0.13))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [tint.opacity(0.88), tint],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: fillWidth)
                        .overlay(alignment: .top) {
                            Capsule()
                                .fill(.white.opacity(0.24))
                                .frame(height: 9)
                                .padding(.horizontal, 7)
                                .padding(.top, 2)
                        }
                        .shadow(color: tint.opacity(0.24), radius: 4, x: 0, y: 1)
                    HStack {
                        Image(systemName: systemImage)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Color(red: 0.12, green: 0.18, blue: 0.28))
                            .frame(width: 22, height: 22)
                            .background(.white.opacity(0.94), in: Circle())
                            .overlay(
                                Circle()
                                    .strokeBorder(.white.opacity(0.55), lineWidth: 0.7)
                            )
                            .padding(.leading, 3)
                        Spacer()
                        Text("\(Int((shownLevel * 100).rounded()))%")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.background, in: Capsule())
                            .padding(.trailing, 4)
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
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("100%")
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 3)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(systemImage.contains("speaker") ? "音量" : "亮度")
        .accessibilityValue(Text("\(Int((shownLevel * 100).rounded()))%"))
        .accessibilityAdjustableAction { direction in
            let step = 0.05
            let next = min(1, max(0, shownLevel + (direction == .increment ? step : -step)))
            dragValue = next
            onLiveChange(next)
            onCommit(next)
            dragValue = nil
        }
    }
}

struct LiveAreaChart: View {
    let values: [Double]
    let color: Color
    var height: CGFloat = 34
    var accessibilitySummary: String? = nil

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
        .modifier(LiveAreaChartAccessibilityModifier(accessibilitySummary: accessibilitySummary))
    }
}

private struct LiveAreaChartAccessibilityModifier: ViewModifier {
    let accessibilitySummary: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let accessibilitySummary, !accessibilitySummary.isEmpty {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(accessibilitySummary))
        } else {
            content.accessibilityHidden(true)
        }
    }
}

struct DeckBarProgressBar: View {
    let value: Double
    let color: Color
    var height: CGFloat = 7
    var accessibilityLabel: String? = nil
    var isDecorative: Bool = false

    private var clampedValue: Double {
        value.isFinite ? min(1, max(0, value)) : 0
    }

    private var percentageText: String {
        "\(Int((clampedValue * 100).rounded()))%"
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [color.opacity(0.78), color],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: geometry.size.width * CGFloat(clampedValue))
                    .overlay(alignment: .top) {
                        Capsule()
                            .fill(.white.opacity(0.24))
                            .frame(height: max(1, height * 0.32))
                            .padding(.horizontal, 2)
                    }
            }
        }
        .frame(height: height)
        .modifier(ProgressBarAccessibilityModifier(
            accessibilityLabel: accessibilityLabel,
            percentageText: percentageText,
            isDecorative: isDecorative
        ))
    }
}

private struct ProgressBarAccessibilityModifier: ViewModifier {
    let accessibilityLabel: String?
    let percentageText: String
    let isDecorative: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isDecorative {
            content.accessibilityHidden(true)
        } else if let accessibilityLabel {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(accessibilityLabel))
                .accessibilityValue(Text(percentageText))
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityValue(Text(percentageText))
        }
    }
}

struct InfoBanner: View {
    let text: String
    var systemImage: String = DeckBarSymbols.info
    var color: Color = DeckBarTheme.accent

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary.opacity(0.78))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(color.opacity(0.18), lineWidth: 0.8)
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

extension View {
    func deckBarSecondaryCaption() -> some View {
        font(.caption)
            .foregroundStyle(.secondary)
    }

    func deckBarSecondaryCaption2() -> some View {
        font(.caption2)
            .foregroundStyle(.secondary)
    }

    func deckBarSecondaryDigitCaption2() -> some View {
        font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
    }
}

#endif
