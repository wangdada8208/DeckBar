#if os(macOS)
import CoreAudio
import DeckBarCore
import Foundation

final class DisplayAudioOutputDetector: @unchecked Sendable {
    func outputDevices() -> [DisplayAudioOutputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var propertySize: UInt32 = 0
        guard
            AudioObjectGetPropertyDataSize(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                0,
                nil,
                &propertySize
            ) == noErr, propertySize > 0
        else {
            return []
        }

        let count = Int(propertySize) / MemoryLayout<AudioDeviceID>.stride
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        let status = deviceIDs.withUnsafeMutableBytes { buffer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                0,
                nil,
                &propertySize,
                buffer.baseAddress!
            )
        }
        guard status == noErr else { return [] }
        return deviceIDs.compactMap(deviceInfo(for:))
    }

    private func deviceInfo(for deviceID: AudioDeviceID) -> DisplayAudioOutputDevice? {
        let channels = outputChannelCount(for: deviceID)
        guard channels > 0,
            let transport = transportType(for: deviceID),
            transport.isVideoAudioTransport
        else {
            return nil
        }
        return DisplayAudioOutputDevice(
            name: deviceName(for: deviceID) ?? "Unknown Audio Device",
            transport: transport,
            outputChannelCount: channels
        )
    }

    private func outputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var propertySize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &propertySize) == noErr,
            propertySize >= UInt32(MemoryLayout<AudioBufferList>.size)
        else {
            return 0
        }

        let rawPointer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(propertySize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPointer.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &propertySize, rawPointer) == noErr else {
            return 0
        }

        let bufferListPointer = rawPointer.assumingMemoryBound(to: AudioBufferList.self)
        return UnsafeMutableAudioBufferListPointer(bufferListPointer).reduce(0) { partial, buffer in
            partial + Int(buffer.mNumberChannels)
        }
    }

    private func transportType(for deviceID: AudioDeviceID) -> DisplayAudioTransport? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rawValue: UInt32 = 0
        var propertySize = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &propertySize, &rawValue) == noErr else {
            return nil
        }

        switch rawValue {
        case kAudioDeviceTransportTypeHDMI:
            return .hdmi
        case kAudioDeviceTransportTypeDisplayPort:
            return .displayPort
        case kAudioDeviceTransportTypeThunderbolt:
            return .thunderbolt
        case kAudioDeviceTransportTypeUSB:
            return .usb
        default:
            return .other
        }
    }

    private func deviceName(for deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: CFString?
        var propertySize = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &name) { pointer in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &propertySize, pointer)
        }
        guard status == noErr, let name else { return nil }
        return name as String
    }
}
#endif
