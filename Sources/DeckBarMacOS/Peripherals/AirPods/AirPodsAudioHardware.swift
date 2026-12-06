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
        let formatAllowed: Bool
        let profile: UInt32?
        let isPlaying: Bool

        var policyInput: AirPodsHighStereoPolicy.Headset {
            .init(formatAllowed: formatAllowed, isPlaying: isPlaying,
                  isInHandsFreeProfile: profile == handsFree, sampleRate: rate)
        }
    }

    static func discover() -> [Headset] {
        let devices = idList(system, kAudioHardwarePropertyDevices)
        let bluetooth = devices.filter { id in
            guard alive(id), let transport = uint(id, kAudioDevicePropertyTransportType) else { return false }
            return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
        }
        let uids = bluetooth.reduce(into: [String: AudioDeviceID]()) { result, id in
            if let uid = string(id, kAudioDevicePropertyDeviceUID) { result[uid] = id }
        }
        let defaultOutput = uint(system, kAudioHardwarePropertyDefaultOutputDevice)
        return bluetooth.compactMap { id -> Headset? in
            guard !idList(id, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput).isEmpty,
                  uint(id, supported) == 1,
                  let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            let formatAllowed = uint(id, allowed) != 0
            guard !formatAllowed || settable(id, address(format)) else { return nil }
            var candidates = idList(id, kAudioDevicePropertyRelatedDevices).filter { $0 != id && bluetooth.contains($0) }
            if uid.hasSuffix(":output"), let input = uids[String(uid.dropLast(7)) + ":input"] {
                candidates.append(input)
            }
            candidates.append(id)
            let input = candidates.first { !idList($0, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput).isEmpty }
            return Headset(output: id, input: input, uid: uid,
                           name: string(id, kAudioObjectPropertyName) ?? "蓝牙耳机",
                           rate: read(id, address(kAudioDevicePropertyNominalSampleRate), as: Double(0)) ?? 0,
                           formatAllowed: formatAllowed,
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
           let priorLeft = level(device, kAudioDevicePropertyVolumeScalar, 1) {
            guard write(device, left, volume.left) else { return }
            guard uint(device, profile) == expectedProfile, write(device, right, volume.right) else {
                if !write(device, left, priorLeft) {
                    NSLog("DeckBar could not restore the left channel on audio device %u", device)
                }
                return
            }
            return
        }
        let main = address(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeOutput)
        if settable(device, main), write(device, main, volume.peak) { return }
        var virtual = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioDevicePropertyScopeOutput)
        var level = volume.peak
        AudioHardwareServiceSetPropertyData(device, &virtual, 0, nil, UInt32(MemoryLayout<Float>.size), &level)
    }

    static func hidNames() -> [String] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOHIDDeviceKey), &iterator) == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }

        var records: [AirPodsHIDDevice] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            records.append(.init(name: property(kIOHIDProductKey) as? String,
                                 transport: property(kIOHIDTransportKey) as? String,
                                 usagePage: (property(kIOHIDPrimaryUsagePageKey) as? NSNumber)?.intValue,
                                 usage: (property(kIOHIDPrimaryUsageKey) as? NSNumber)?.intValue))
        }
        return AirPodsHighStereoPolicy.bluetoothHIDNames(from: records)
    }

    static func uint(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        read(id, address(selector), as: UInt32(0))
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
