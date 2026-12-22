import Foundation

public enum DisplayAudioTransport: String, Hashable, Sendable, Codable {
    case hdmi
    case displayPort
    case thunderbolt
    case usb
    case other

    public var isVideoAudioTransport: Bool {
        switch self {
        case .hdmi, .displayPort, .thunderbolt, .usb:
            true
        case .other:
            false
        }
    }
}

public struct DisplayAudioOutputDevice: Equatable, Hashable, Sendable, Codable {
    public let name: String
    public let transport: DisplayAudioTransport
    public let outputChannelCount: Int

    public init(name: String, transport: DisplayAudioTransport, outputChannelCount: Int) {
        self.name = name
        self.transport = transport
        self.outputChannelCount = outputChannelCount
    }
}

public enum DisplayAudioCapabilityMatcher {
    public static func supportsVolumeControl(
        displayName: String,
        isBuiltIn: Bool,
        ddcSpeakerVolumeMaximum: UInt16?,
        audioOutputDevices: [DisplayAudioOutputDevice],
        allowsUnnamedSingleDeviceFallback: Bool = true
    ) -> Bool {
        guard !isBuiltIn,
            let ddcSpeakerVolumeMaximum,
            ddcSpeakerVolumeMaximum > 0
        else {
            return false
        }
        return matchingAudioOutput(
            displayName: displayName,
            audioOutputDevices: audioOutputDevices,
            allowsUnnamedSingleDeviceFallback: allowsUnnamedSingleDeviceFallback
        ) != nil
    }

    public static func matchingAudioOutput(
        displayName: String,
        audioOutputDevices: [DisplayAudioOutputDevice],
        allowsUnnamedSingleDeviceFallback: Bool = true
    ) -> DisplayAudioOutputDevice? {
        let eligibleDevices = audioOutputDevices.filter {
            $0.outputChannelCount > 0 && $0.transport.isVideoAudioTransport
        }
        let displayKey = normalizedName(displayName)
        guard !displayKey.isEmpty else { return nil }

        if let exact = eligibleDevices.first(where: { normalizedName($0.name) == displayKey }) {
            return exact
        }
        if let contained = eligibleDevices.first(where: { device in
            let deviceKey = normalizedName(device.name)
            return !deviceKey.isEmpty && (deviceKey.contains(displayKey) || displayKey.contains(deviceKey))
        }) {
            return contained
        }
        if allowsUnnamedSingleDeviceFallback,
            eligibleDevices.count == 1,
            let onlyDevice = eligibleDevices.first,
            onlyDevice.transport != .usb
        {
            return onlyDevice
        }
        return nil
    }

    public static func normalizedName(_ name: String) -> String {
        name.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
    }
}
