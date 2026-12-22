#if os(macOS)
import AppKit
import DeckBarCore
import SwiftUI

struct ClipboardTabView: View {
    let model: DeckBarAppModel

    @State private var lastCopiedEntryID: UUID?
    @FocusState private var isSearchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var searchText: String {
        model.clipboardSearchText
    }

    private var searchTextBinding: Binding<String> {
        Binding(
            get: { model.clipboardSearchText },
            set: { model.clipboardSearchText = $0 }
        )
    }

    private var filteredEntries: [ClipboardEntry] {
        ClipboardHistoryStore(entries: model.visibleClipboardEntries).filtered(query: searchText)
    }

    private var hasUnpinnedEntries: Bool {
        model.clipboardEntries.contains { !$0.isPinned }
    }

    var body: some View {
        VStack(spacing: 8) {
            topBar
                .fixedSize(horizontal: false, vertical: true)

            statusStrip
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(spacing: 8) {
                    if filteredEntries.isEmpty {
                        emptyState
                    } else {
                        LazyVStack(spacing: 8) {
                            ForEach(filteredEntries) { entry in
                                ClipboardEntryCardView(
                                    entry: entry,
                                    isCopied: lastCopiedEntryID == entry.id,
                                    isPinLocked: !model.isFeatureUnlocked(.clipboardProFeatures),
                                    onCopy: {
                                        withAnimation(DeckBarTheme.enterAnimation(reduceMotion: reduceMotion)) {
                                            lastCopiedEntryID = entry.id
                                        }
                                        model.selectClipboardEntry(entry)
                                    },
                                    onTogglePin: { model.toggleClipboardPin(id: entry.id) },
                                    onDelete: {
                                        if lastCopiedEntryID == entry.id {
                                            lastCopiedEntryID = nil
                                        }
                                        model.deleteClipboardEntry(id: entry.id)
                                    }
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, 1)
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
        }
        .onAppear {
            consumePendingSearchFocus()
            if model.clipboardCopiedFeedback == nil {
                lastCopiedEntryID = nil
            }
        }
        .onChange(of: model.clipboardSearchFocusRequestID) { _, _ in
            consumePendingSearchFocus()
        }
        .onChange(of: model.clipboardCopiedFeedback) { _, newValue in
            if newValue == nil, lastCopiedEntryID != nil {
                withAnimation(DeckBarTheme.exitAnimation(reduceMotion: reduceMotion)) {
                    lastCopiedEntryID = nil
                }
            }
        }
    }

    private func consumePendingSearchFocus() {
        if model.consumeClipboardSearchFocusRequest() {
            isSearchFocused = true
        }
    }

    private var topBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: DeckBarSymbols.search)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                TextField("搜索剪贴板或来源应用…", text: searchTextBinding)
                    .textFieldStyle(.plain)
                    .font(.caption)
                    .focused($isSearchFocused)
                if !searchText.isEmpty {
                    Button {
                        model.clipboardSearchText = ""
                    } label: {
                        Image(systemName: DeckBarSymbols.close)
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 16, height: 16)
                            .background(Color.primary.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("清空搜索")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(height: 30)
            .deckBarGlass(in: Capsule())

            Button {
                model.setClipboardRecordingEnabled(!model.clipboardSettings.isRecordingEnabled)
            } label: {
                Image(systemName: model.clipboardSettings.isRecordingEnabled ? DeckBarSymbols.pauseCircle : DeckBarSymbols.playCircle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(model.clipboardSettings.isRecordingEnabled ? Color.primary.opacity(0.86) : DeckBarTheme.amber)
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
                    .deckBarGlass(in: Circle(), interactive: true)
            }
            .buttonStyle(DeckBarPressButtonStyle())
            .help(model.clipboardSettings.isRecordingEnabled ? "暂停记录剪贴板" : "恢复记录剪贴板")

            Button {
                model.clearUnpinnedClipboardEntries()
            } label: {
                Image(systemName: DeckBarSymbols.trash)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(hasUnpinnedEntries ? Color.primary.opacity(0.86) : Color.secondary.opacity(0.45))
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
                    .deckBarGlass(in: Circle(), interactive: true)
            }
            .buttonStyle(DeckBarPressButtonStyle())
            .disabled(!hasUnpinnedEntries)
            .help("清空未置顶条目")
        }
    }

    private var statusStrip: some View {
        HStack(spacing: 6) {
            if !model.clipboardSettings.isRecordingEnabled {
                HStack(spacing: 4) {
                    Image(systemName: DeckBarSymbols.pauseCircle)
                        .font(.system(size: 10, weight: .bold))
                    Text("已暂停记录")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(DeckBarTheme.amber)
                Button("恢复") {
                    model.setClipboardRecordingEnabled(true)
                }
                .font(.caption2.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.mini)
            } else {
                Text(model.clipboardSettings.hotKeyEnabled ? "⌘⇧V 快捷呼出 · 自动跳过密码应用" : "已自动跳过密码管理应用")
                    .deckBarSecondaryCaption2()
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if let feedback = model.clipboardCopiedFeedback {
                DeckBarPill(text: feedback, systemImage: DeckBarSymbols.checkmark, color: DeckBarTheme.green)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.92)))
            } else {
                Text("\(model.clipboardEntries.count) 条")
                    .deckBarSecondaryDigitCaption2()
                    .transition(.opacity)
            }
        }
        .frame(height: 18)
        .padding(.horizontal, 2)
        .animation(
            DeckBarTheme.presenceAnimation(
                isVisible: model.clipboardCopiedFeedback != nil,
                reduceMotion: reduceMotion
            ),
            value: model.clipboardCopiedFeedback
        )
    }

    private var emptyState: some View {
        EmptyStateCard(
            title: searchText.isEmpty ? "剪贴板历史为空" : "没有找到匹配项",
            message: searchText.isEmpty
                ? "复制文字或图片后会自动记录在这里，密码类应用的敏感内容会自动跳过。"
                : "换个关键词试试，或清空搜索查看全部历史。",
            systemImage: searchText.isEmpty ? DeckBarSymbols.clipboard : DeckBarSymbols.search,
            buttonTitle: searchText.isEmpty ? nil : "清空搜索"
        ) {
            model.clipboardSearchText = ""
        }
    }
}

private struct ClipboardEntryCardView: View {
    let entry: ClipboardEntry
    let isCopied: Bool
    var isPinLocked: Bool = false
    let onCopy: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        DeckBarCard(padding: 10) {
            HStack(alignment: .center, spacing: 8) {
                Button(action: onCopy) {
                    HStack(alignment: .top, spacing: 9) {
                        entryContentPreview
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("点按复制到剪贴板")

                HStack(spacing: 4) {
                    if isPinLocked {
                        Button(action: onTogglePin) {
                            DeckBarPill(
                                text: "Pro",
                                systemImage: DeckBarSymbols.pin,
                                color: DeckBarTheme.amber,
                                compact: true
                            )
                        }
                        .buttonStyle(DeckBarPressButtonStyle())
                        .help("DeckBar Pro 能力：点击解锁剪贴板置顶、大图与自动粘贴")
                    } else {
                        Button(action: onTogglePin) {
                            Image(systemName: entry.isPinned ? DeckBarSymbols.pinFill : DeckBarSymbols.pin)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(entry.isPinned ? DeckBarTheme.accent : .secondary)
                                .frame(width: 24, height: 24)
                                .background(
                                    (entry.isPinned ? DeckBarTheme.accent.opacity(0.14) : Color.primary.opacity(0.06)),
                                    in: Circle()
                                )
                        }
                        .buttonStyle(DeckBarPressButtonStyle())
                        .help(entry.isPinned ? "取消置顶" : "置顶")
                    }

                    Button(action: onDelete) {
                        Image(systemName: DeckBarSymbols.trash)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .background(Color.primary.opacity(0.06), in: Circle())
                    }
                    .buttonStyle(DeckBarPressButtonStyle())
                    .help("删除")
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: DeckBarTheme.cardCornerRadius, style: .continuous)
                .fill(DeckBarTheme.green.opacity(isCopied ? 0.08 : 0))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DeckBarTheme.cardCornerRadius, style: .continuous)
                .strokeBorder(DeckBarTheme.green.opacity(isCopied ? 0.55 : 0), lineWidth: 1)
        )
        .animation(
            DeckBarTheme.presenceAnimation(isVisible: isCopied, reduceMotion: reduceMotion),
            value: isCopied
        )
    }

    @ViewBuilder
    private var entryContentPreview: some View {
        switch entry.content {
        case .text:
            VStack(alignment: .leading, spacing: 5) {
                // previewText is pre-collapsed and capped at 160 chars; laying
                // out the full payload on every redraw is wasted work.
                Text(entry.previewText)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                metadataRow
            }
        case .image(let thumbnailPath, let width, let height, let byteSize):
            HStack(alignment: .center, spacing: 9) {
                ClipboardThumbnailView(path: thumbnailPath)
                VStack(alignment: .leading, spacing: 4) {
                    Text("图片 \(width)×\(height)（\(ExternalVolumePolicy.formatCapacity(UInt64(max(0, byteSize))))）")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    metadataRow
                }
            }
        }
    }

    private var metadataRow: some View {
        HStack(spacing: 5) {
            if isCopied {
                HStack(spacing: 3) {
                    Image(systemName: DeckBarSymbols.checkmark)
                        .font(.system(size: 8.5, weight: .bold))
                    Text("已复制")
                        .font(.system(size: 9.5, weight: .bold))
                }
                .foregroundStyle(DeckBarTheme.green)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(DeckBarTheme.green.opacity(0.16), in: Capsule())
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9)))
            }
            if entry.isPinned {
                Text("置顶")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(DeckBarTheme.accent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(DeckBarTheme.accent.opacity(0.14), in: Capsule())
            }
            if let appName = entry.sourceAppName, !appName.isEmpty {
                Text(appName)
                    .deckBarSecondaryCaption2()
                    .lineLimit(1)
            }
            Text(entry.copiedAt.formatted(date: .omitted, time: .shortened))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
    }
}

private struct ClipboardThumbnailView: View {
    let path: String

    var body: some View {
        Group {
            if let image = NSImage(contentsOfFile: path) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: DeckBarSymbols.photo)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 36, height: 36)
        .background(Color.primary.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.7)
        )
    }
}
#endif
