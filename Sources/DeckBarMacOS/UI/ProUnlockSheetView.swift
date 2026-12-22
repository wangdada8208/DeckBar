#if os(macOS)
import DeckBarCore
import SwiftUI

struct ProUnlockSheetView: View {
    let model: DeckBarAppModel
    let feature: DeckBarFeature
    let onDismiss: () -> Void

    @State private var licenseKeyInput = ""

    private var trimmedKey: String {
        licenseKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var sheetShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 18,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: 18,
            style: .continuous
        )
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.34)
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)

            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .center, spacing: 7) {
                    DeckBarIconBadge(
                        systemImage: DeckBarSymbols.lock,
                        color: DeckBarTheme.amber,
                        size: 24,
                        iconSize: 11
                    )
                    Text(feature.displayName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    DeckBarPill(text: "Pro", color: DeckBarTheme.amber, compact: true)
                    Spacer(minLength: 4)
                    Button(action: onDismiss) {
                        Image(systemName: DeckBarSymbols.close)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .background(Color.primary.opacity(0.10), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(DeckBarPressButtonStyle(focusShape: .circle))
                    .accessibilityLabel("关闭")
                    .help("关闭")
                }

                Text("\(feature.benefitDescription) 一次买断 ¥30 永久解锁。")
                    .deckBarSecondaryCaption()
                    .fixedSize(horizontal: false, vertical: true)

                TextField("粘贴 DECKBAR-PRO- 密钥", text: $licenseKeyInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
                    .onSubmit(activateLicense)

                if let error = model.licenseController.activationError {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(DeckBarTheme.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Button(action: activateLicense) {
                        Text("激活")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .tint(DeckBarTheme.accent)
                    .disabled(trimmedKey.isEmpty)

                    Button {
                        model.openProPurchasePage()
                    } label: {
                        Text("前往官网 ¥30 买断")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial, in: sheetShape)
            .background(Color.black.opacity(0.22), in: sheetShape)
            .overlay(
                sheetShape
                    .strokeBorder(.white.opacity(0.20), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.36), radius: 18, x: 0, y: -6)
        }
        .onChange(of: feature) { _, _ in
            licenseKeyInput = ""
        }
    }

    private func activateLicense() {
        let key = trimmedKey
        guard !key.isEmpty else { return }
        if model.activateProLicense(key) {
            licenseKeyInput = ""
        }
    }
}
#endif
