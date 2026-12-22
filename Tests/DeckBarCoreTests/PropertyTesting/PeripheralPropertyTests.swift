import DeckBarCore
import Foundation
import XCTest

final class PeripheralPropertyTests: XCTestCase {
    // v0.7.0 73cb85c: new external-drive support needs stable sorting, capacity bounds and USB 2.0 thresholds.
    func testExternalVolumeCapacityAndSlowLinkSorting() {
        assertProperty(
            generator: { rng in rng.array(1...12) { $0.int(-2...1_000) } },
            shrink: PropertyShrink.array,
            check: { speeds in
                let inputs = speeds.enumerated().map { index, speed in
                    volume(
                        index: index, speed: speed, total: UInt64(index) * 1_000_000,
                        available: UInt64(abs(speed)) * 1_000_000, bus: index.isMultiple(of: 3) ? .thunderbolt : .usb)
                }
                let volumes = ExternalVolumePolicy.normalizeAndSort(inputs)
                let expected = inputs.sorted { lhs, rhs in
                    let leftSlow = lhs.busKind == .usb && (1...480).contains(lhs.usbSpeedMbps!)
                    let rightSlow = rhs.busKind == .usb && (1...480).contains(rhs.usbSpeedMbps!)
                    return leftSlow == rightSlow ? lhs.name < rhs.name : leftSlow
                }
                return volumes.map(\.id) == expected.map(\.id)
                    && volumes == ExternalVolumePolicy.normalizeAndSort(Array(inputs.reversed()))
                    && zip(volumes, expected).allSatisfy { actual, original in
                        actual.availableBytes == min(original.availableBytes, original.totalBytes)
                            && actual.usedBytes + actual.availableBytes == actual.totalBytes
                            && (0...1).contains(actual.availableFraction)
                            && ExternalVolumePolicy.formatCapacity(actual.totalBytes)
                                == "\(actual.totalBytes / 1_000_000) MB"
                            && actual.isSlowUSB2 == (actual.busKind == .usb && (1...480).contains(actual.usbSpeedMbps!))
                    }
            }
        )
    }

    // v0.7.1 264354a: recognized virtual media and IORegistry classes must suppress physical-drive markings.
    func testDiskImageEvidenceAndReadOnlyCapacitySurviveUnrelatedMetadata() {
        assertProperty(
            generator: { ($0.int(0...5), $0.string(), $0.int(1...480), $0.bool(), $0.int(0...1000)) },
            shrink: { input in
                PropertyShrink.string(input.1).map { (input.0, $0, input.2, input.3, input.4) }
                    + PropertyShrink.int(input.4).map { (input.0, input.1, input.2, input.3, $0) }
            },
            check: { evidence, suffix, speed, readOnly, size in
                let classSuffix = suffix.utf8.map { String($0, radix: 16) }.joined()
                let cases = [
                    ExternalVolumePolicy.isDiskImage(
                        deviceProtocol: "dIsK iMaGe", deviceModel: "Model\(suffix)", mediaName: nil),
                    ExternalVolumePolicy.isDiskImage(
                        deviceProtocol: "USB", deviceModel: "Disk Image - \(suffix)", mediaName: nil),
                    ExternalVolumePolicy.isDiskImage(
                        deviceProtocol: nil, deviceModel: nil, mediaName: "udif - \(suffix)"),
                    ExternalVolumePolicy.isDiskImageDeviceClass("IOHDIXHDDrive\(classSuffix)"),
                    ExternalVolumePolicy.isDiskImageDeviceClass("AppleDiskImageDevice\(classSuffix)"),
                    ExternalVolumePolicy.isDiskImageDeviceClass("IOHDIXController\(classSuffix)")
                ]
                let classified = cases[evidence]
                let total = UInt64(size) * 1_000_000
                let raw = volume(
                    index: 0, speed: speed, total: total, available: 0,
                    kind: classified ? .diskImage : .externalDrive, readOnly: readOnly)
                guard let image = ExternalVolumePolicy.normalizeAndSort([raw]).first else { return false }
                let roundTrip = try JSONDecoder().decode(ExternalVolumeInfo.self, from: JSONEncoder().encode(image))
                return classified && image.kind == .diskImage && image == roundTrip && !image.isSlowUSB2
                    && image.subtitle == (readOnly ? "安装包镜像 · 只读" : "安装包镜像")
                    && image.readOnlyImageCapacity
                        == (readOnly ? "镜像大小 \(ExternalVolumePolicy.formatCapacity(total)) · 只读" : nil)
            }
        )
    }

    // v0.7.1 264354a: the header needs distinct copy for zero, drive-only, image-only and mixed counts.
    func testDiskImageAndDriveSummaryCountCombinations() {
        assertProperty(
            generator: { $0.array(0...30) { $0.bool() } }, shrink: PropertyShrink.array,
            check: { kinds in
                let raw = kinds.enumerated().map { index, isImage in
                    volume(
                        index: index, speed: 480, total: 1, available: 0, kind: isImage ? .diskImage : .externalDrive)
                }
                let volumes = ExternalVolumePolicy.normalizeAndSort(raw)
                let images = kinds.filter { $0 }.count
                let drives = kinds.count - images
                let summary = ExternalVolumeSummary(volumes: volumes)
                let subtitle: String
                let title: String
                switch (drives, images) {
                case (_, 0): (subtitle, title) = ("\(drives) 个外接存储", "外接存储")
                case (0, _): (subtitle, title) = ("\(images) 个安装包镜像", "安装包镜像")
                default: (subtitle, title) = ("\(drives) 个外接存储 · \(images) 个安装包镜像", "外接存储与镜像")
                }
                return summary.diskImageCount == images && summary.externalDriveCount == drives
                    && summary.subtitle == subtitle && summary.sectionTitle == title
            }
        )
    }

    // v0.7.0 73cb85c: HID category and sub-battery thresholds drive peripheral status.
    func testBluetoothClassificationAndBatteryThreshold() {
        assertProperty(
            generator: { ($0.int(0...5), $0.string(), $0.int(-12...114), $0.int(-12...114), $0.bool(), $0.bool()) },
            shrink: { input in
                PropertyShrink.string(input.1).map { (input.0, $0, input.2, input.3, input.4, input.5) }
                    + PropertyShrink.int(input.2).map { (input.0, input.1, $0, input.3, input.4, input.5) }
            },
            check: { kind, suffix, main, sub, charging, reportsMain in
                let names = ["MOUSE", "KEYBOARD", "TRACKPAD", "AIRPODS", "GAMEPAD", "Fixture"]
                let categories: [BluetoothPeripheralCategory] = [
                    .mouse, .keyboard, .trackpad, .headphones, .gamepad, .other
                ]
                let label = "\(names[kind]) - \(suffix)"
                let category = BluetoothPeripheralClassifier.classify(name: label)
                let device = BluetoothPeripheralBattery(
                    id: "fixture", name: label, category: category,
                    batteryPercent: reportsMain ? main : nil,
                    subBatteries: [.init(label: "Left", percent: sub)], isCharging: charging)
                // B-03: the model preserves the stored percent verbatim
                // (parser rejects sentinels before construction); derived
                // low-battery/semantic state must ignore sentinel readings
                // (< 0 or > 100) instead of treating them as real charge.
                let expectedMain: Int? = reportsMain && (0...100).contains(main) ? main : nil
                let expectedLow =
                    !charging && ((expectedMain.map { $0 <= 20 } ?? false) || (0...100).contains(sub) && sub <= 20)
                return category == categories[kind] && device.isLowBattery == expectedLow
                    && device.batteryPercent == (reportsMain ? main : nil)
                    && device.semanticLevel
                        == (charging
                            ? .charging
                            : expectedLow
                                ? .low
                                : (expectedMain != nil || (0...100).contains(sub)) ? .normal : .unknown)
            }
        )
    }

    // v0.7.0 73cb85c: reversal applies to discrete external mouse events and must leave trackpad/synthetic events alone.
    func testMouseReversalStrictlyIsolatesTrackpadAndSyntheticEvents() {
        assertProperty(
            generator: { ($0.int(-12...12), $0.int(-12...12), $0.int(0...4), $0.bool(), $0.bool()) },
            shrink: { input in
                PropertyShrink.int(input.0).map { ($0, input.1, input.2, input.3, input.4) }
                    + PropertyShrink.int(input.1).map { (input.0, $0, input.2, input.3, input.4) }
            },
            check: { x, y, source, reverse, smooth in
                let event = ScrollWheelEventInput(
                    deltaX: Double(x), deltaY: Double(y), isContinuous: source == 1,
                    scrollPhase: source == 2 ? 4 : 0, momentumPhase: source == 3 ? 2 : 0,
                    isSynthetic: source == 4)
                let decision = ScrollWheelProcessor.decide(
                    event: event,
                    settings: .init(reverseExternalMouseScroll: reverse, smoothMouseScrollEnabled: smooth))
                if source != 0 || (x == 0 && y == 0) || !(reverse || smooth) { return decision == .passThrough }
                let sign = reverse ? -1.0 : 1.0
                return decision
                    == (smooth
                        ? .enqueueSmooth(deltaX: sign * Double(x), deltaY: sign * Double(y))
                        : .emitImmediately(deltaX: -Double(x), deltaY: -Double(y)))
            }
        )
    }

    // v0.7.0 73cb85c: smoothed scroll debt needs a bounded, finite drain with no lost remainder.
    func testSmoothScrollConservesCappedDisplacementAndReachesIdle() {
        assertProperty(
            generator: { ($0.array(1...12) { $0.int(0...50) }, $0.edgeDouble(-1...2), $0.edgeDouble(-1...3)) },
            shrink: { input in
                PropertyShrink.array(input.0).map { ($0, input.1, input.2) }
                    + PropertyShrink.double(input.1).map { (input.0, $0, input.2) }
                    + PropertyShrink.double(input.2).map { (input.0, input.1, $0) }
            },
            check: { notches, deltaTime, strength in
                var engine = SmoothScrollEngine()
                for notch in notches {
                    engine.enqueue(deltaX: Double(notch), deltaY: -Double(notch), strength: strength)
                }
                let expected = min(1200, Double(notches.reduce(0, +)) * 36)
                guard engine.remainingX == expected && engine.remainingY == -expected else { return false }
                var totalX = 0.0
                var totalY = 0.0
                for _ in 0..<250 where !engine.isIdle {
                    let step = engine.tick(dt: deltaTime, strength: strength)
                    guard
                        step.deltaX.isFinite && step.deltaX >= 0 && step.deltaY.isFinite && step.deltaY <= 0
                            && step.shouldContinue == !engine.isIdle
                    else { return false }
                    totalX += step.deltaX
                    totalY += step.deltaY
                }
                return engine.isIdle && abs(totalX - expected) < 1e-8 && abs(totalY + expected) < 1e-8
            }
        )
    }

    // v0.7.0 73cb85c: sensitive clipboard markers and password apps must bypass the history store.
    func testClipboardSensitiveOrPausedIngestLeavesHistoryUntouched() {
        assertProperty(
            generator: { ($0.string(), $0.int(0...4), $0.bool(), $0.bool()) },
            shrink: { input in
                PropertyShrink.string(input.0).map { ($0, input.1, input.2, input.3) }
                    + PropertyShrink.int(input.1).map { (input.0, $0, input.2, input.3) }
            },
            check: { suffix, sensitive, uppercase, paused in
                let types = [
                    ["public.utf8-plain-text"], ["org.nspasteboard.ConcealedType"],
                    ["org.nspasteboard.transient.\(suffix)"], [], []
                ][sensitive]
                let bundle = [
                    "test.example.notes", nil, nil, "com.apple.Passwords",
                    "com.bitwarden.client\(suffix.utf8.map { String($0, radix: 16) }.joined())"
                ][sensitive]
                let text = "Copied \(suffix)"
                var store = ClipboardHistoryStore(isRecordingPaused: paused)
                let result = store.ingest(
                    .init(
                        content: .text(text),
                        pasteboardTypes: types.map {
                            " \(uppercase ? $0.uppercased() : $0)\n"
                        }, sourceBundleID: bundle.map { " \(uppercase ? $0.uppercased() : $0) " },
                        copiedAt: Date(timeIntervalSince1970: 0)))
                let accepts = sensitive == 0 && !paused
                return result.didMutate == accepts
                    && store.entries.compactMap(\.content.textValue) == (accepts ? [text] : [])
            }
        )
    }

    // v0.7.0 73cb85c: repeated copies deduplicate, pinned entries survive eviction, and search sees the retained entries.
    func testClipboardHistoryMatchesPinnedLRUAndSearchModel() {
        assertProperty(
            generator: { ($0.int(1...8), $0.array(2...40) { $0.int(0...12) }, $0.int(0...12), $0.string()) },
            shrink: { input in
                PropertyShrink.array(input.1).map { (input.0, $0, input.2, input.3) }
                    + PropertyShrink.string(input.3).map { (input.0, input.1, input.2, $0) }
            },
            check: { capacity, copies, query, suffix in
                func text(_ key: Int) -> String { "[KEY-\(key)] \(suffix)" }
                var model = [0]
                var store = ClipboardHistoryStore(maxEntries: capacity)
                let start = Date(timeIntervalSince1970: 0)
                let first = store.ingest(.init(content: .text(text(0)), copiedAt: start))
                guard let pinned = first.affectedEntry else { return false }
                store.togglePin(id: pinned.id)
                for (time, key) in copies.enumerated() {
                    let date = start.addingTimeInterval(Double(time + 1))
                    store.ingest(.init(content: .text(text(key)), copiedAt: date))
                    if key != 0 {
                        model.removeAll { $0 == key }
                        model.insert(key, at: 1)
                        if model.count > capacity { model.removeLast() }
                    }
                    if store.entries.compactMap(\.content.textValue) != model.map(text) { return false }
                }
                return store.entries.first?.id == pinned.id && store.entries.first?.isPinned == true
                    && store.filtered(query: "  [key-\(query)] ").compactMap(\.content.textValue)
                        == model.filter { $0 == query }.map(text)
            }
        )
    }

    private func volume(
        index: Int, speed: Int, total: UInt64, available: UInt64, bus: ExternalVolumeBusKind = .usb,
        kind: ExternalVolumeKind = .externalDrive, readOnly: Bool = false
    ) -> ExternalVolumeRawInput {
        .init(
            id: String(index), name: "Drive \(index)", mountPath: "/Volumes/Drive \(index)",
            totalBytes: total, availableBytes: available, usbSpeedMbps: speed, busKind: bus,
            isLocal: true, isInternal: false, isRemovable: true, isEjectable: true, kind: kind, isReadOnly: readOnly)
    }
}
