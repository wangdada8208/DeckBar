#if os(macOS)
import DeckBarCore
import SwiftUI

struct PeripheralsTabView: View {
    let model: DeckBarAppModel

    var body: some View {
        let volumes = ExternalVolumeSummary(volumes: model.externalVolumes)
        ScrollView {
            VStack(alignment: .leading, spacing: DeckBarTheme.cardSpacing) {
                header(volumeSummary: volumes.subtitle)
                externalVolumesSection(summary: volumes)
                AirPodsHighStereoCard(
                    controller: model.airPodsHighStereo,
                    isProUnlocked: model.isFeatureUnlocked(.bluetoothMicRouting),
                    onUnlockPro: { model.requestOpenSettings() }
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
                Text(L10n.peripheralsTitle).font(.subheadline.weight(.bold))
                Text(L10n.peripheralsSummary(volumeSummary, model.bluetoothPeripherals.count, model.usbCPorts.count))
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
            .help(L10n.peripheralsRefreshHelp)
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
                        title: L10n.peripheralsEjectAll,
                        systemImage: DeckBarSymbols.eject,
                        disabled: model.externalVolumes.allSatisfy(\.isEjecting),
                        helpText: L10n.peripheralsEjectAllHelp,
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
            }

            if model.externalVolumes.isEmpty {
                DeckBarCompactEmptyRow(
                    systemImage: DeckBarSymbols.externalDrive,
                    title: L10n.peripheralsVolumesEmptyTitle,
                    detail: L10n.peripheralsVolumesEmptyDetail
                )
            } else {
                ForEach(model.externalVolumes) { volume in
                    ExternalVolumeCardView(volume: volume) {
                        model.ejectExternalVolume(id: volume.id)
                    }
                }
            }
        }
    }

    private var bluetoothBatterySection: some View {
        let lowCount = model.bluetoothPeripherals.filter(\.isLowBattery).count
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                DeckBarSectionTitle(title: L10n.peripheralsBluetoothTitle, systemImage: DeckBarSymbols.bluetoothDevice, tint: DeckBarTheme.accent)
                if lowCount > 0 {
                    DeckBarPill(text: L10n.peripheralsBluetoothLowBatteryPill(lowCount), systemImage: DeckBarSymbols.warningFill, color: DeckBarTheme.amber)
                }
                Spacer()
                if model.isRefreshingBluetooth {
                    Text(L10n.peripheralsBluetoothRefreshing).deckBarSecondaryCaption2()
                } else if let date = model.bluetoothLastUpdatedAt {
                    Text(L10n.peripheralsBluetoothRefreshedAt(date.formatted(date: .omitted, time: .standard)))
                        .deckBarSecondaryDigitCaption2()
                }
            }

            if model.bluetoothPeripherals.isEmpty {
                DeckBarCompactEmptyRow(
                    systemImage: DeckBarSymbols.bluetoothDevice,
                    title: model.isRefreshingBluetooth ? L10n.peripheralsBluetoothEmptyRefreshing : L10n.peripheralsBluetoothEmptyTitle,
                    detail: L10n.peripheralsBluetoothEmptyDetail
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
                DeckBarSectionTitle(title: L10n.peripheralsMouseTitle, systemImage: DeckBarSymbols.mouse, tint: DeckBarTheme.violet)
                Spacer()
                DeckBarPill(text: L10n.peripheralsMouseTrackpadSafePill, color: DeckBarTheme.green)
            }

            DeckBarCard(padding: 11) {
                VStack(alignment: .leading, spacing: 9) {
                    DeckBarSettingToggle(
                        title: L10n.peripheralsMouseReverseTitle,
                        detail: L10n.peripheralsMouseReverseDetail,
                        isOn: Binding(
                            get: { model.mouseScrollSettings.reverseExternalMouseScroll },
                            set: { model.setReverseExternalMouseScroll($0) }
                        ),
                        compact: true
                    )
                    Divider().opacity(0.32)
                    DeckBarSettingToggle(
                        title: L10n.peripheralsMouseSmoothTitle,
                        detail: L10n.peripheralsMouseSmoothDetail,
                        isOn: Binding(
                            get: { model.mouseScrollSettings.smoothMouseScrollEnabled },
                            set: { model.setSmoothMouseScrollEnabled($0) }
                        ),
                        compact: true
                    )

                    if model.mouseScrollSettings.smoothMouseScrollEnabled {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(L10n.peripheralsMouseSmoothness).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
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
                    }

                    if model.mouseScrollTapStatus == .needsAccessibilityPermission {
                        accessibilityPermissionGuide
                    }
                }
            }
        }
    }

    private var smoothnessLabel: String {
        let strength = model.mouseScrollSettings.smoothScrollStrength
        let formatted = String(format: "%.1f", strength)
        if strength < 0.85 { return L10n.peripheralsMouseStrengthLight(formatted) }
        if strength > 1.25 { return L10n.peripheralsMouseStrengthSoft(formatted) }
        return L10n.peripheralsMouseStrengthStandard(formatted)
    }

    private var accessibilityPermissionGuide: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: DeckBarSymbols.accessibility)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(DeckBarTheme.amber)
                Text(L10n.peripheralsMouseAccessibilityNotice)
                    .font(.caption2)
                    .foregroundStyle(.primary.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 7) {
                Button(L10n.peripheralsMouseOpenAccessibility, action: model.openAccessibilitySettings)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .tint(DeckBarTheme.amber)
                Button(L10n.peripheralsMouseRecheckAccessibility, action: model.refreshAccessibilityStatus)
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
            DeckBarSectionTitle(title: L10n.peripheralsUsbCTitle, systemImage: DeckBarSymbols.ports, tint: DeckBarTheme.green)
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
                                DeckBarPill(text: L10n.peripheralsVolumeUsb2Pill, color: DeckBarTheme.amber)
                            }
                        }
                        Text(volume.subtitle)
                            .deckBarSecondaryDigitCaption2()
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    DeckBarGlassTextButton(
                        title: volume.isEjecting ? L10n.peripheralsVolumeEjecting : L10n.peripheralsVolumeEject,
                        systemImage: volume.isEjecting ? nil : DeckBarSymbols.eject,
                        busy: volume.isEjecting,
                        disabled: volume.isEjecting,
                        helpText: L10n.peripheralsVolumeEjectHelp(volume.name),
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
                            Text(L10n.peripheralsVolumeCapacity(ExternalVolumePolicy.formatCapacity(volume.availableBytes), ExternalVolumePolicy.formatCapacity(volume.totalBytes)))
                                .deckBarSecondaryDigitCaption2()
                            Spacer()
                            Text(L10n.peripheralsVolumeFreePercent(Int((volume.availableFraction * 100).rounded())))
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if volume.isSlowUSB2 {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: DeckBarSymbols.warningFill).font(.caption2).foregroundStyle(DeckBarTheme.amber)
                        Text(L10n.peripheralsVolumeUsb2Warning)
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
                    DeckBarPill(text: L10n.peripheralsBluetoothLowBattery, color: DeckBarTheme.amber)
                } else if device.isCharging {
                    DeckBarPill(text: L10n.peripheralsBluetoothCharging, color: DeckBarTheme.green)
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
        device.batteryPercent.map { "\($0)%" } ?? L10n.peripheralsBluetoothConnected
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
