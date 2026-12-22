#if os(macOS)
import DeckBarCore
import SwiftUI

struct ProFeatureLockCard: View {
    let feature: DeckBarFeature
    let detail: String
    var onBuyPro: (() -> Void)? = nil
    let onUnlock: () -> Void

    var body: some View {
        DeckBarCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    DeckBarIconBadge(systemImage: DeckBarSymbols.lock, color: DeckBarTheme.amber, size: 28, iconSize: 12)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(feature.displayName)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            DeckBarPill(text: "Pro", color: DeckBarTheme.amber)
                        }
                        Text("一次买断 ¥30，永久解锁全部 Pro 能力。")
                            .deckBarSecondaryCaption2()
                    }
                    Spacer(minLength: 4)
                }

                Text(detail)
                    .deckBarSecondaryCaption()
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    if let onBuyPro {
                        Button("前往官网 ¥30 买断", action: onBuyPro)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .tint(DeckBarTheme.accent)
                        Button("输入密钥激活", action: onUnlock)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    } else {
                        Button("输入密钥激活", action: onUnlock)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .tint(DeckBarTheme.accent)
                    }
                    Spacer()
                }
            }
        }
    }
}
#endif
