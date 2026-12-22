#if os(macOS)
import DeckBarCore
import SwiftUI

struct PeripheralsTabView: View {
    let model: DeckBarAppModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let volumes = ExternalVolumeSummary(volumes: model.externalVolumes)
        ScrollView {
            VStack(alignment: .leading, spacing: DeckBarTheme.cardSpacing) {
                header(volumeSummary: volumes.subtitle)
                externalVolumesSection(summary: volumes)
                AirPodsHighStereoCard(
                    controller: model.airPodsHighStereo,
                    isProUnlocked: model.isFeatureUnlocked(.bluetoothMicRouting),
                    onUnlockPro: { model.presentProPrompt(for: .bluetoothMicRouting) }
                )
                bluetoothBatterySection
                mouseScrollSection
                usbcSection
            }
            .padding(.horizontal, 1)
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
    }

    private func header(volumeSummary: String) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("外设与接口").font(.subheadline.weight(.bold))
                Text("\(volumeSummary) · \(model.bluetoothPeripherals.count) 个蓝牙外设 · \(model.usbCPorts.count) 个接口")
                    .deckBarSecondaryDigitCaption2()
                    .lineLimit(2)
            }
            Spacer()
            Button(action: model.refreshPeripheralsTab) {
                ZStack {
                    if isAnyRefreshing {
                        ProgressView().controlSize(.small).scaleEffect(0.72)
                    } else {
                        Image(systemName: DeckBarSymbols.refresh).font(.system(size: 12, weight: .bold))
                    }
                }
                .frame(width: 28, height: 28)
                .contentShape(Circle())
                .deckBarGlass(in: Circle(), interactive: true)
            }
            .buttonStyle(DeckBarPressButtonStyle())
            .disabled(isAnyRefreshing)
            .help("刷新外接存储、安装包镜像、蓝牙外设与 USB-C 接口")
        }
    }

    private var isAnyRefreshing: Bool {
        model.isRefreshingVolumes || model.isRefreshingBluetooth || model.isRefreshingUsbC
    }

    private func externalVolumesSection(summary: ExternalVolumeSummary) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                DeckBarSectionTitle(
                    title: summary.sectionTitle,
                    systemImage: summary.diskImageCount > 0 && summary.externalDriveCount == 0 ? DeckBarSymbols.diskImage : DeckBarSymbols.externalDrive,
                    tint: DeckBarTheme.cyan
                )
                if !model.externalVolumes.isEmpty {
                    DeckBarPill(text: "\(model.externalVolumes.count)", color: DeckBarTheme.cyan)
                }
                Spacer()
                if model.externalVolumes.count > 1 {
                    DeckBarGlassTextButton(
                        title: "全部推出",
                        systemImage: DeckBarSymbols.eject,
                        disabled: model.externalVolumes.allSatisfy(\.isEjecting),
                        helpText: "安全推出所有已列出的存储和镜像",
                        action: model.ejectAllExternalVolumes
                    )
                }
            }

            if let feedback = model.volumeFeedback {
                let color: Color = feedback.isError ? DeckBarTheme.amber : DeckBarTheme.green
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: feedback.isError ? DeckBarSymbols.warningFill : DeckBarSymbols.checkmarkCircle)
                        .font(.caption)
                        .foregroundStyle(color)
                    Text(feedback.message)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button(action: model.clearVolumeFeedback) {
                        Image(systemName: DeckBarSymbols.close)
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }

            if model.externalVolumes.isEmpty {
                DeckBarCompactEmptyRow(
                    systemImage: DeckBarSymbols.externalDrive,
                    title: "暂无外接存储设备",
                    detail: "接入 U 盘、移动硬盘或读卡器后会自动显示。"
                )
            } else {
                ForEach(model.externalVolumes) { volume in
                    ExternalVolumeCardView(volume: volume) {
                        model.ejectExternalVolume(id: volume.id)
                    }
                }
            }
        }
        .animation(
            DeckBarTheme.presenceAnimation(
                isVisible: model.volumeFeedback != nil,
                reduceMotion: reduceMotion
            ),
            value: model.volumeFeedback
        )
    }

    private var bluetoothBatterySection: some View {
        let lowCount = model.bluetoothPeripherals.filter(\.isLowBattery).count
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                DeckBarSectionTitle(title: "蓝牙外设", systemImage: DeckBarSymbols.bluetoothDevice, tint: DeckBarTheme.accent)
                if lowCount > 0 {
                    DeckBarPill(text: "\(lowCount) 台低电", systemImage: DeckBarSymbols.warningFill, color: DeckBarTheme.amber)
                }
                Spacer()
                if model.isRefreshingBluetooth {
                    Text("刷新中…").deckBarSecondaryCaption2()
                } else if let date = model.bluetoothLastUpdatedAt {
                    Text("已刷新 \(date.formatted(date: .omitted, time: .standard))")
                        .deckBarSecondaryDigitCaption2()
                }
            }

            if model.bluetoothPeripherals.isEmpty {
                DeckBarCompactEmptyRow(
                    systemImage: DeckBarSymbols.bluetoothDevice,
                    title: model.isRefreshingBluetooth ? "正在查找蓝牙外设…" : "暂无已连接的蓝牙外设",
                    detail: "支持蓝牙鼠标、键盘、触控板、耳机与手柄。"
                )
            } else {
                DeckBarCard(padding: 10) {
                    VStack(spacing: 9) {
                        ForEach(Array(model.bluetoothPeripherals.enumerated()), id: \.element.id) { index, device in
                            if index > 0 { Divider().opacity(0.32) }
                            BluetoothBatteryRowView(device: device)
                        }
                    }
                }
            }
        }
    }

    private var mouseScrollSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                DeckBarSectionTitle(title: "鼠标滚轮", systemImage: DeckBarSymbols.mouse, tint: DeckBarTheme.violet)
                Spacer()
                DeckBarPill(text: "不干涉触控板", color: DeckBarTheme.green)
            }

            DeckBarCard(padding: 11) {
                VStack(alignment: .leading, spacing: 9) {
                    DeckBarSettingToggle(
                        title: "外接鼠标反向滚动",
                        detail: "仅反转外接鼠标滚轮，保留触控板自然方向",
                        isOn: Binding(
                            get: { model.mouseScrollSettings.reverseExternalMouseScroll },
                            set: { model.setReverseExternalMouseScroll($0) }
                        ),
                        compact: true
                    )
                    Divider().opacity(0.32)
                    DeckBarSettingToggle(
                        title: "鼠标平滑滚动",
                        detail: "将离散滚轮刻度转为流畅的逐帧滚动",
                        isOn: Binding(
                            get: { model.mouseScrollSettings.smoothMouseScrollEnabled },
                            set: { model.setSmoothMouseScrollEnabled($0) }
                        ),
                        compact: true,
                        proLockedFeature: model.isFeatureUnlocked(.smoothMouseScroll) ? nil : .smoothMouseScroll,
                        onProPrompt: { model.presentProPrompt(for: $0) }
                    )

                    if model.isFeatureUnlocked(.smoothMouseScroll) && model.mouseScrollSettings.smoothMouseScrollEnabled {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("顺滑度").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                                Spacer()
                                Text(smoothnessLabel)
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(DeckBarTheme.violet)
                            }
                            Slider(
                                value: Binding(
                                    get: { model.mouseScrollSettings.smoothScrollStrength },
                                    set: { model.setSmoothScrollStrength($0) }
                                ),
                                in: MouseScrollSettings.minimumStrength...MouseScrollSettings.maximumStrength,
                                step: 0.1
                            )
                            .controlSize(.small)
                            .tint(DeckBarTheme.violet)
                        }
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                    }

                    if model.mouseScrollTapStatus == .needsAccessibilityPermission {
                        accessibilityPermissionGuide
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: DeckBarTheme.cardCornerRadius, style: .continuous))
            .animation(
                DeckBarTheme.presenceAnimation(
                    isVisible: model.isFeatureUnlocked(.smoothMouseScroll) && model.mouseScrollSettings.smoothMouseScrollEnabled,
                    reduceMotion: reduceMotion
                ),
                value: model.isFeatureUnlocked(.smoothMouseScroll) && model.mouseScrollSettings.smoothMouseScrollEnabled
            )
        }
    }

    private var smoothnessLabel: String {
        let strength = model.mouseScrollSettings.smoothScrollStrength
        if strength < 0.85 { return "轻快 \(String(format: "%.1f×", strength))" }
        if strength > 1.25 { return "柔滑 \(String(format: "%.1f×", strength))" }
        return "标准 \(String(format: "%.1f×", strength))"
    }

    private var accessibilityPermissionGuide: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: DeckBarSymbols.accessibility)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(DeckBarTheme.amber)
                Text("需要系统「辅助功能」权限，DeckBar 才能接管外接鼠标滚轮事件。")
                    .font(.caption2)
                    .foregroundStyle(.primary.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 7) {
                Button("前往系统设置授权", action: model.openAccessibilitySettings)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .tint(DeckBarTheme.amber)
                Button("重新检测权限", action: model.refreshAccessibilityStatus)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DeckBarTheme.amber.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(DeckBarTheme.amber.opacity(0.22), lineWidth: 0.8)
        )
    }

    private var usbcSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            DeckBarSectionTitle(title: "USB-C / 雷雳接口", systemImage: DeckBarSymbols.ports, tint: DeckBarTheme.green)
            UsbCPortsSectionView(model: model)
        }
    }
}

private struct ExternalVolumeCardView: View {
    let volume: ExternalVolumeInfo
    let onEject: () -> Void

    var body: some View {
        DeckBarCard(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 8) {
                    DeckBarIconBadge(
                        systemImage: volume.kind == .diskImage ? DeckBarSymbols.diskImage : DeckBarSymbols.externalDrive,
                        color: volume.isSlowUSB2 ? DeckBarTheme.amber : DeckBarTheme.cyan,
                        size: 29
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(volume.name).font(.caption.weight(.bold)).lineLimit(1)
                            if volume.isSlowUSB2 {
                                DeckBarPill(text: "USB 2.0 降速", color: DeckBarTheme.amber)
                            }
                        }
                        Text(volume.subtitle)
                            .deckBarSecondaryDigitCaption2()
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    DeckBarGlassTextButton(
                        title: volume.isEjecting ? "推出中" : "推出",
                        systemImage: volume.isEjecting ? nil : DeckBarSymbols.eject,
                        busy: volume.isEjecting,
                        disabled: volume.isEjecting,
                        helpText: "安全推出「\(volume.name)」",
                        action: onEject
                    )
                }

                if let capacity = volume.readOnlyImageCapacity {
                    Text(capacity)
                        .deckBarSecondaryDigitCaption2()
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        DeckBarProgressBar(value: volume.usedFraction, color: volume.isSlowUSB2 ? DeckBarTheme.amber : DeckBarTheme.cyan, height: 5)
                        HStack {
                            Text("可用 \(ExternalVolumePolicy.formatCapacity(volume.availableBytes)) / 共 \(ExternalVolumePolicy.formatCapacity(volume.totalBytes))")
                                .deckBarSecondaryDigitCaption2()
                            Spacer()
                            Text("空闲 \(Int((volume.availableFraction * 100).rounded()))%")
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if volume.isSlowUSB2 {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: DeckBarSymbols.warningFill).font(.caption2).foregroundStyle(DeckBarTheme.amber)
                        Text("当前仅协商到 USB 2.0（480 Mb/s），建议检查数据线或改插高速雷雳接口。")
                            .font(.caption2)
                            .foregroundStyle(DeckBarTheme.amber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DeckBarTheme.amber.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
    }
}

private struct BluetoothBatteryRowView: View {
    let device: BluetoothPeripheralBattery

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                DeckBarIconBadge(
                    systemImage: BluetoothPeripheralClassifier.symbolName(for: device.category),
                    color: accentColor,
                    size: 24,
                    iconSize: 12
                )
                Text(device.name).font(.caption.weight(.semibold)).lineLimit(1)
                if device.isLowBattery {
                    DeckBarPill(text: "建议充电", color: DeckBarTheme.amber)
                } else if device.isCharging {
                    DeckBarPill(text: "充电中", color: DeckBarTheme.green)
                }
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    Image(systemName: device.batteryPercent == nil ? DeckBarSymbols.checkmarkCircle :
                          BluetoothPeripheralClassifier.batterySymbolName(percent: device.batteryPercent, isCharging: device.isCharging))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accentColor)
                    Text(percentText)
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(device.batteryPercent == nil ? .secondary : .primary)
                }
            }

            if let percent = device.batteryPercent {
                DeckBarProgressBar(value: Double(percent) / 100, color: accentColor, height: 4.5)
            }

            if !device.subBatteries.isEmpty {
                HStack(spacing: 6) {
                    ForEach(device.subBatteries, id: \.label) { sub in
                        Text("\(sub.label) \(sub.percent)%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(sub.percent <= BluetoothPeripheralBattery.lowBatteryThreshold && !device.isCharging ? DeckBarTheme.amber : .secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var percentText: String {
        device.batteryPercent.map { "\($0)%" } ?? "已连接"
    }

    private var accentColor: Color {
        switch device.semanticLevel {
        case .charging: DeckBarTheme.green
        case .low: DeckBarTheme.amber
        case .normal: DeckBarTheme.cyan
        case .unknown: .secondary
        }
    }
}
#endif
