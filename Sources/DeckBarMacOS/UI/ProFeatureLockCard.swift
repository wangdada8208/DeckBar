#if os(macOS)
import DeckBarCore
import SwiftUI

struct ProFeatureLockCard: View {
    let feature: DeckBarFeature
    let detail: String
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
                        Text(L10n.proLockPricing)
                            .deckBarSecondaryCaption2()
                    }
                    Spacer(minLength: 4)
                }

                Text(detail)
                    .deckBarSecondaryCaption()
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Button(L10n.proLockCTA, action: onUnlock)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(DeckBarTheme.accent)
                    Spacer()
                }
            }
        }
    }
}
#endif
