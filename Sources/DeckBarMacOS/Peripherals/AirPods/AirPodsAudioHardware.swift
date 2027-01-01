#if os(macOS)
import AudioToolbox
import CoreAudio
import DeckBarCore
import Foundation
import IOKit
import IOKit.hid

enum AirPodsAudioHardware {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let supported: AudioObjectPropertySelector = 0x7368_7370 // shsp
    static let allowed: AudioObjectPropertySelector = 0x7368_616C // shal
    static let format: AudioObjectPropertySelector = 0x6274_666F // btfo
    static let profile: AudioObjectPropertySelector = 0x6176_6370 // avcp
    static let a2dp: UInt32 = 0x7461_636C // tacl
    static let handsFree: UInt32 = 0x7473_636F // tsco
    // Spatial Audio (spmd) is managed by macOS when the profile changes.

    struct Headset: Sendable {
        let output: AudioDeviceID
        let input: AudioDeviceID?
        let uid: String
        let name: String
        let rate: Double
        let supportsHighStereo: Bool
        let formatAllowed: Bool
        let profile: UInt32?
        let isPlaying: Bool

        var policyInput: AirPodsHighStereoPolicy.Headset {
            .init(formatAllowed: formatAllowed, isPlaying: isPlaying,
                  isInHandsFreeProfile: profile == handsFree, sampleRate: rate, supportsHighStereo: supportsHighStereo)
        }
    }

    struct AudioDevice: Sendable {
        let id: AudioDeviceID
        let name: String
        let transport: UInt32
        let hasInput: Bool
        let hasOutput: Bool
        let isBluetooth: Bool
        let isBuiltIn: Bool
        let outputDataSourceID: UInt32?
        let outputDataSourceName: String?
        let inputDataSourceID: UInt32?
        let inputDataSourceName: String?
        let jackIsConnected: Bool?

        var candidate: AudioDeviceCandidate {
            AudioDeviceCandidate(
                name: name,
                transport: AirPodsAudioHardware.classifyTransport(transport),
                isBluetooth: isBluetooth,
                isBuiltIn: isBuiltIn,
                hasInput: hasInput,
                hasOutput: hasOutput,
                outputDataSourceID: outputDataSourceID,
                outputDataSourceName: outputDataSourceName,
                inputDataSourceID: inputDataSourceID,
                inputDataSourceName: inputDataSourceName,
                jackIsConnected: jackIsConnected
            )
        }

        var headsetKind: HeadsetKind? {
            AirPodsHighStereoPolicy.classifyHeadset(candidate)
        }

        var isHeadset: Bool {
            headsetKind != nil
        }

        var isWiredHeadset: Bool {
            headsetKind == .wired
        }
    }

    static func classifyTransport(_ raw: UInt32) -> AudioDeviceTransport {
        switch raw {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return .bluetooth
        case kAudioDeviceTransportTypeUSB:
            return .usb
        case kAudioDeviceTransportTypeBuiltIn:
            return .builtIn
        case kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeHDMI:
            return .display
        case kAudioDeviceTransportTypeAirPlay:
            return .airPlay
        case kAudioDeviceTransportTypeVirtual:
            return .virtual
        case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate:
            return .aggregate
        default:
            return .other
        }
    }

    static func audioDevices(bluetoothOnly: Bool = false) -> [AudioDevice] {
        idList(system, kAudioHardwarePropertyDevices).compactMap { id in
            guard alive(id), let transport = uint(id, kAudioDevicePropertyTransportType) else { return nil }
            let bluetooth = transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
            let builtIn = transport == kAudioDeviceTransportTypeBuiltIn
            guard !bluetoothOnly || bluetooth, let name = string(id, kAudioObjectPropertyName), !name.isEmpty else { return nil }
            let input = !idList(id, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput).isEmpty
            let output = !idList(id, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput).isEmpty
            guard input || output else { return nil }
            let outSourceID = builtIn && output ? uint(id, kAudioDevicePropertyDataSource, scope: kAudioDevicePropertyScopeOutput) : nil
            let outSourceName = outSourceID.flatMap { dataSourceName(id, sourceID: $0, scope: kAudioDevicePropertyScopeOutput) }
            let inSourceID = builtIn && input ? uint(id, kAudioDevicePropertyDataSource, scope: kAudioDevicePropertyScopeInput) : nil
            let inSourceName = inSourceID.flatMap { dataSourceName(id, sourceID: $0, scope: kAudioDevicePropertyScopeInput) }
            let jackConnected = builtIn ? jackState(id, hasOutput: output, hasInput: input) : nil
            return AudioDevice(
                id: id,
                name: name,
                transport: transport,
                hasInput: input,
                hasOutput: output,
                isBluetooth: bluetooth,
                isBuiltIn: builtIn,
                outputDataSourceID: outSourceID,
                outputDataSourceName: outSourceName,
                inputDataSourceID: inSourceID,
                inputDataSourceName: inSourceName,
                jackIsConnected: jackConnected
            )
        }
    }

    static func setDefaultInput(_ target: AudioDeviceID) -> Bool {
        var property = address(kAudioHardwarePropertyDefaultInputDevice)
        guard alive(target), let current = uint(system, property.mSelector) else { return false }
        guard current != target else { return true }
        var value = target
        return AudioObjectSetPropertyData(system, &property, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &value) == noErr
    }

    static func discover() -> [Headset] {
        let devices = audioDevices(bluetoothOnly: true).filter(\.isHeadset)
        let bluetooth = devices.map(\.id)
        let uids = bluetooth.reduce(into: [String: AudioDeviceID]()) { result, id in
            if let uid = string(id, kAudioDevicePropertyDeviceUID) { result[uid] = id }
        }
        let defaultOutput = uint(system, kAudioHardwarePropertyDefaultOutputDevice)
        return devices.compactMap { device -> Headset? in
            let id = device.id
            guard device.hasOutput, let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            let formatAllowed = uint(id, allowed) == 1
            let supportsHighStereo = uint(id, supported) == 1 && (!formatAllowed || settable(id, address(format)))
            var candidates = idList(id, kAudioDevicePropertyRelatedDevices).filter { $0 != id && bluetooth.contains($0) }
            if uid.hasSuffix(":output"), let input = uids[String(uid.dropLast(7)) + ":input"] {
                candidates.append(input)
            }
            candidates.append(id)
            let input = candidates.first { !idList($0, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput).isEmpty }
            return Headset(output: id, input: input, uid: uid,
                           name: device.name,
                           rate: read(id, address(kAudioDevicePropertyNominalSampleRate), as: Double(0)) ?? 0,
                           supportsHighStereo: supportsHighStereo, formatAllowed: formatAllowed,
                           profile: uint(id, profile), isPlaying: running(id))
        }.sorted { lhs, rhs in
            if (lhs.output == defaultOutput) != (rhs.output == defaultOutput) { return lhs.output == defaultOutput }
            let order = lhs.name.localizedStandardCompare(rhs.name)
            return order == .orderedSame ? lhs.uid < rhs.uid : order == .orderedAscending
        }
    }

    static func alive(_ device: AudioDeviceID) -> Bool {
        uint(device, kAudioDevicePropertyDeviceIsAlive) == 1
    }

    static func running(_ device: AudioDeviceID) -> Bool {
        uint(device, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1
    }

    static func setHighStereo(_ device: AudioDeviceID, enabled: Bool) -> Bool {
        let value: CFDictionary = ["kBluetoothAudioDevicePropertyFormat": NSNumber(value: UInt32(enabled ? 1 : 0))] as NSDictionary
        var reference = Unmanaged.passUnretained(value)
        var property = address(format)
        return withExtendedLifetime(value) {
            AudioObjectSetPropertyData(device, &property, 0, nil,
                                       UInt32(MemoryLayout.size(ofValue: reference)), &reference) == noErr
        }
    }

    static func volume(_ device: AudioDeviceID) -> AirPodsStereoVolume? {
        if let left = level(device, kAudioDevicePropertyVolumeScalar, 1),
           let right = level(device, kAudioDevicePropertyVolumeScalar, 2) {
            return .init(left: left, right: right)
        }
        if let main = level(device, kAudioDevicePropertyVolumeScalar, 0) {
            return .init(centered: main)
        }
        var property = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioDevicePropertyScopeOutput)
        var value: Float = 0
        var size = UInt32(MemoryLayout<Float>.size)
        guard AudioHardwareServiceGetPropertyData(device, &property, 0, nil, &size, &value) == noErr else { return nil }
        return .init(centered: value)
    }

    static func setVolume(_ volume: AirPodsStereoVolume, on device: AudioDeviceID, expecting expectedProfile: UInt32) {
        guard uint(device, profile) == expectedProfile else { return }
        let left = address(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeOutput, element: 1)
        let right = address(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeOutput, element: 2)
        if settable(device, left), settable(device, right),
           let priorLeft = level(device, kAudioDevicePropertyVolumeScalar, 1),
           let priorRight = level(device, kAudioDevicePropertyVolumeScalar, 2) {
            guard write(device, left, volume.left) else { return }
            guard uint(device, profile) == expectedProfile, write(device, right, volume.right) else {
                // Failure semantics: abandon the whole pair and restore
                // both channels to their pre-write values.
                if !write(device, left, priorLeft) || !write(device, right, priorRight) {
                    NSLog("DeckBar could not restore stereo channels on audio device %u", device)
                }
                return
            }
            return
        }
        NSLog("DeckBar falling back to main-channel volume on audio device %u", device)
        let main = address(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeOutput)
        if settable(device, main), write(device, main, volume.peak) { return }
        var virtual = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioDevicePropertyScopeOutput)
        var level = volume.peak
        AudioHardwareServiceSetPropertyData(device, &virtual, 0, nil, UInt32(MemoryLayout<Float>.size), &level)
    }

    static func hidNames() -> [String] {
        let records = MacIORegistry.properties(matchingServiceClass: kIOHIDDeviceKey).map { properties in
            AirPodsHIDDevice(name: properties[kIOHIDProductKey] as? String,
                             transport: properties[kIOHIDTransportKey] as? String,
                             usagePage: (properties[kIOHIDPrimaryUsagePageKey] as? NSNumber)?.intValue,
                             usage: (properties[kIOHIDPrimaryUsageKey] as? NSNumber)?.intValue)
        }
        return AirPodsHighStereoPolicy.bluetoothHIDNames(from: records)
    }

    static func uint(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                     scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var property = address(selector, scope: scope)
        guard AudioObjectHasProperty(id, &property) else { return nil }
        return read(id, property, as: UInt32(0))
    }

    private static func jackState(_ id: AudioObjectID, hasOutput: Bool, hasInput: Bool) -> Bool? {
        if hasOutput, let connected = uint(id, kAudioDevicePropertyJackIsConnected, scope: kAudioDevicePropertyScopeOutput) {
            return connected == 1
        }
        if hasInput, let connected = uint(id, kAudioDevicePropertyJackIsConnected, scope: kAudioDevicePropertyScopeInput) {
            return connected == 1
        }
        return nil
    }

    private static func dataSourceName(_ id: AudioObjectID, sourceID: UInt32, scope: AudioObjectPropertyScope) -> String? {
        var property = address(kAudioDevicePropertyDataSourceNameForIDCFString, scope: scope)
        guard AudioObjectHasProperty(id, &property) else { return nil }
        var inputID = sourceID
        var outputName: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &inputID) { inputPtr in
            withUnsafeMutablePointer(to: &outputName) { outputPtr in
                var translation = AudioValueTranslation(
                    mInputData: UnsafeMutableRawPointer(inputPtr),
                    mInputDataSize: UInt32(MemoryLayout<UInt32>.size),
                    mOutputData: UnsafeMutableRawPointer(outputPtr),
                    mOutputDataSize: UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
                )
                var size = UInt32(MemoryLayout<AudioValueTranslation>.size)
                return AudioObjectGetPropertyData(id, &property, 0, nil, &size, &translation)
            }
        }
        guard status == noErr, let result = outputName?.takeRetainedValue() else { return nil }
        return result as String
    }

    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: scope, mElement: element)
    }

    private static func level(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector, _ channel: UInt32) -> Float? {
        read(id, address(selector, scope: kAudioDevicePropertyScopeOutput, element: channel), as: Float(0))
    }

    private static func settable(_ id: AudioObjectID, _ property: AudioObjectPropertyAddress) -> Bool {
        var property = property
        var value: DarwinBoolean = false
        return AudioObjectIsPropertySettable(id, &property, &value) == noErr && value.boolValue
    }

    private static func write(_ id: AudioObjectID, _ property: AudioObjectPropertyAddress, _ level: Float) -> Bool {
        var property = property
        var level = level
        return AudioObjectSetPropertyData(id, &property, 0, nil, UInt32(MemoryLayout<Float>.size), &level) == noErr
    }

    private static func read<T: BitwiseCopyable>(_ id: AudioObjectID, _ property: AudioObjectPropertyAddress, as initial: T) -> T? {
        var property = property
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var property = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr,
              let result = value?.takeRetainedValue() else { return nil }
        return result as String
    }

    static func idList(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [UInt32] {
        var property = address(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &property, 0, nil, &size) == noErr, size > 0 else { return [] }
        let stride = MemoryLayout<UInt32>.stride
        var values = [UInt32](repeating: 0, count: Int(size) / stride)
        let status = values.withUnsafeMutableBufferPointer { buffer -> OSStatus in
            guard let base = buffer.baseAddress, buffer.count * stride == Int(size) else { return kAudioHardwareBadPropertySizeError }
            return AudioObjectGetPropertyData(id, &property, 0, nil, &size, base)
        }
        return status == noErr ? Array(values.prefix(Int(size) / stride)) : []
    }
}

final class AirPodsAudioListener {
    private let device: AudioObjectID
    private let property: AudioObjectPropertyAddress
    private let queue: DispatchQueue
    private let block: AudioObjectPropertyListenerBlock

    init?(device: AudioObjectID, property: AudioObjectPropertyAddress, queue: DispatchQueue,
          onChange: @escaping @Sendable () -> Void) {
        self.device = device
        self.property = property
        self.queue = queue
        block = { _, _ in onChange() }
        var address = property
        guard AudioObjectAddPropertyListenerBlock(device, &address, queue, block) == noErr else { return nil }
    }

    deinit {
        var address = property
        AudioObjectRemovePropertyListenerBlock(device, &address, queue, block)
    }
}
#endif
