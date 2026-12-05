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
                AirPodsHighStereoCard(controller: model.airPodsHighStereo)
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
                Text("外设与接口")
                    .font(.subheadline.weight(.bold))
                Text("\(volumeSummary) · \(model.bluetoothPeripherals.count) 个蓝牙外设 · \(model.usbCPorts.count) 个接口")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Button {
                model.refreshPeripheralsTab()
            } label: {
                ZStack {
                    if isAnyRefreshing {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.72)
                    } else {
                        Image(systemName: DeckBarSymbols.refresh)
                            .font(.system(size: 12, weight: .bold))
                    }
                }
                .frame(width: 28, height: 28)
                .contentShape(Circle())
                .deckBarGlass(in: Circle(), interactive: true)
            }
            .buttonStyle(DeckBarPressButtonStyle())
            .disabled(isAnyRefreshing)
            .help("刷新外接存储、安装包镜像、蓝牙电量与 USB-C 接口")
        }
    }

    private var isAnyRefreshing: Bool {
        model.isRefreshingVolumes || model.isRefreshingBluetooth || model.isRefreshingUsbC
    }

    // MARK: - Feature 1: External Volumes

    private func externalVolumesSection(summary: ExternalVolumeSummary) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                sectionTitle(
                    title: summary.sectionTitle,
                    systemImage: summary.diskImageCount > 0 && summary.externalDriveCount == 0
                        ? DeckBarSymbols.diskImage : DeckBarSymbols.externalDrive,
                    tint: DeckBarTheme.cyan
                )
                if !model.externalVolumes.isEmpty {
                    DeckBarPill(text: "\(model.externalVolumes.count)", color: DeckBarTheme.cyan)
                }
                Spacer()
                if model.externalVolumes.count > 1 {
                    Button {
                        model.ejectAllExternalVolumes()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: DeckBarSymbols.eject)
                                .font(.system(size: 9, weight: .bold))
                            Text("全部推出")
                                .font(.caption2.weight(.semibold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .contentShape(Capsule())
                        .deckBarGlass(in: Capsule(), interactive: true)
                    }
                    .buttonStyle(DeckBarPressButtonStyle())
                    .disabled(model.externalVolumes.allSatisfy(\.isEjecting))
                    .help("安全推出所有已列出的存储和镜像")
                }
            }

            if let feedback = model.volumeFeedback {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: feedback.isError ? DeckBarSymbols.warningFill : DeckBarSymbols.checkmarkCircle)
                        .font(.caption)
                        .foregroundStyle(feedback.isError ? DeckBarTheme.amber : DeckBarTheme.green)
                    Text(feedback.message)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button {
                        model.clearVolumeFeedback()
                    } label: {
                        Image(systemName: DeckBarSymbols.close)
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background((feedback.isError ? DeckBarTheme.amber : DeckBarTheme.green).opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if model.externalVolumes.isEmpty {
                DeckBarCard(padding: 10) {
                    HStack(spacing: 9) {
                        Image(systemName: DeckBarSymbols.externalDrive)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("暂无外接存储设备")
                                .font(.caption.weight(.semibold))
                            Text("接入 U 盘、移动硬盘或读卡器后会自动显示。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                }
            } else {
                ForEach(model.externalVolumes) { volume in
                    ExternalVolumeCardView(volume: volume) {
                        model.ejectExternalVolume(id: volume.id)
                    }
                }
            }
        }
    }

    // MARK: - Feature 2: Bluetooth Peripheral Batteries

    private var bluetoothBatterySection: some View {
        let lowCount = model.bluetoothPeripherals.filter(\.isLowBattery).count
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                sectionTitle(title: "蓝牙电量", systemImage: DeckBarSymbols.bluetoothDevice, tint: DeckBarTheme.accent)
                if lowCount > 0 {
                    DeckBarPill(text: "\(lowCount) 台低电", systemImage: DeckBarSymbols.warningFill, color: DeckBarTheme.amber)
                }
                Spacer()
            }

            if model.bluetoothPeripherals.isEmpty {
                DeckBarCard(padding: 10) {
                    HStack(spacing: 9) {
                        Image(systemName: DeckBarSymbols.bluetoothDevice)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.isRefreshingBluetooth ? "正在读取蓝牙外设电量…" : "暂无已连接的蓝牙外设")
                                .font(.caption.weight(.semibold))
                            Text("支持蓝牙鼠标、键盘、触控板、耳机与手柄。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                }
            } else {
                DeckBarCard(padding: 10) {
                    VStack(spacing: 9) {
                        ForEach(Array(model.bluetoothPeripherals.enumerated()), id: \.element.id) { index, device in
                            if index > 0 {
                                Divider().opacity(0.32)
                            }
                            BluetoothBatteryRowView(device: device)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Feature 3: Mouse Scroll Direction & Smooth Scrolling

    private var mouseScrollSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                sectionTitle(title: "鼠标滚轮", systemImage: DeckBarSymbols.mouse, tint: DeckBarTheme.violet)
                Spacer()
                DeckBarPill(text: "不干涉触控板", color: DeckBarTheme.green)
            }

            DeckBarCard(padding: 11) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("外接鼠标反向滚动")
                                .font(.caption.weight(.semibold))
                            Text("仅反转外接鼠标滚轮，保留触控板自然方向")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                        Toggle("", isOn: Binding(
                            get: { model.mouseScrollSettings.reverseExternalMouseScroll },
                            set: { model.setReverseExternalMouseScroll($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }

                    Divider().opacity(0.32)

                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("鼠标平滑滚动")
                                .font(.caption.weight(.semibold))
                            Text("将离散滚轮刻度转为流畅的逐帧滚动")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                        Toggle("", isOn: Binding(
                            get: { model.mouseScrollSettings.smoothMouseScrollEnabled },
                            set: { model.setSmoothMouseScrollEnabled($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }

                    if model.mouseScrollSettings.smoothMouseScrollEnabled {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("顺滑度")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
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
                Button("前往系统设置授权") {
                    model.openAccessibilitySettings()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
                .tint(DeckBarTheme.amber)

                Button("重新检测权限") {
                    model.refreshAccessibilityStatus()
                }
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

    // MARK: - USB-C Section

    private var usbcSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                sectionTitle(title: "USB-C / 雷雳接口", systemImage: DeckBarSymbols.ports, tint: DeckBarTheme.green)
                Spacer()
            }
            UsbCPortsSectionView(model: model)
        }
    }

    private func sectionTitle(title: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 19, height: 19)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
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
                    Image(systemName: volume.kind == .diskImage ? DeckBarSymbols.diskImage : DeckBarSymbols.externalDrive)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(volume.isSlowUSB2 ? DeckBarTheme.amber : DeckBarTheme.cyan)
                        .frame(width: 29, height: 29)
                        .background(
                            (volume.isSlowUSB2 ? DeckBarTheme.amber : DeckBarTheme.cyan).opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(volume.name)
                                .font(.caption.weight(.bold))
                                .lineLimit(1)
                            if volume.isSlowUSB2 {
                                DeckBarPill(text: "USB 2.0 降速", color: DeckBarTheme.amber)
                            }
                        }
                        Text(volume.subtitle)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Button(action: onEject) {
                        HStack(spacing: 3) {
                            if volume.isEjecting {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: DeckBarSymbols.eject)
                                    .font(.system(size: 9, weight: .bold))
                            }
                            Text(volume.isEjecting ? "推出中" : "推出")
                                .font(.caption2.weight(.semibold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .contentShape(Capsule())
                        .deckBarGlass(in: Capsule(), interactive: true)
                    }
                    .buttonStyle(DeckBarPressButtonStyle())
                    .disabled(volume.isEjecting)
                    .help("安全推出「\(volume.name)」")
                }

                if let capacity = volume.readOnlyImageCapacity {
                    Text(capacity)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        DeckBarProgressBar(
                            value: volume.usedFraction,
                            color: volume.isSlowUSB2 ? DeckBarTheme.amber : DeckBarTheme.cyan,
                            height: 5
                        )
                        HStack {
                            Text("可用 \(ExternalVolumePolicy.formatCapacity(volume.availableBytes)) / 共 \(ExternalVolumePolicy.formatCapacity(volume.totalBytes))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("空闲 \(Int((volume.availableFraction * 100).rounded()))%")
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if volume.isSlowUSB2 {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: DeckBarSymbols.warningFill)
                            .font(.caption2)
                            .foregroundStyle(DeckBarTheme.amber)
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
                Image(systemName: BluetoothPeripheralClassifier.symbolName(for: device.category))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accentColor)
                    .frame(width: 24, height: 24)
                    .background(accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                Text(device.name)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)

                if device.isLowBattery {
                    DeckBarPill(text: "建议充电", color: DeckBarTheme.amber)
                } else if device.isCharging {
                    DeckBarPill(text: "充电中", color: DeckBarTheme.green)
                }

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    Image(systemName: BluetoothPeripheralClassifier.batterySymbolName(percent: device.batteryPercent, isCharging: device.isCharging))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accentColor)
                    Text(percentText)
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(device.batteryPercent == nil ? .secondary : .primary)
                }
            }

            if let percent = device.batteryPercent {
                DeckBarProgressBar(
                    value: Double(percent) / 100.0,
                    color: accentColor,
                    height: 4.5
                )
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
        guard let percent = device.batteryPercent else { return "未知" }
        return "\(percent)%"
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
