import Foundation

public struct AudioInputDeviceDescriptor: Equatable, Sendable {
    public let id: UInt32
    public let name: String
    public let isBuiltIn: Bool
    public let isHeadset: Bool

    public init(id: UInt32, name: String, isBuiltIn: Bool, isHeadset: Bool) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.isHeadset = isHeadset
    }
}

public enum MicrophoneInputRoutingMode: String, CaseIterable, Sendable {
    case followSystem, preferBuiltIn, preferHeadset

    public func target(
        currentDefaultInputID: UInt32?,
        availableInputs: [AudioInputDeviceDescriptor],
        activeHeadsetOutput: String? = nil,
        activeHeadsetOutputID: UInt32? = nil
    ) -> UInt32? {
        guard self != .followSystem else { return nil }
        let builtIn = availableInputs.first { $0.isBuiltIn && !$0.isHeadset }
            ?? availableInputs.first(where: \.isBuiltIn)
        var target = builtIn
        if self == .preferHeadset {
            let headsets = availableInputs.filter(\.isHeadset)
            let activeName = activeHeadsetOutput?.lowercased()
            target = headsets.first { activeHeadsetOutputID != nil && $0.id == activeHeadsetOutputID }
                ?? headsets.first { activeName != nil && $0.name.lowercased() == activeName }
                ?? headsets.first { $0.id == currentDefaultInputID }
                ?? headsets.first
                ?? builtIn
        }
        return target?.id == currentDefaultInputID ? nil : target?.id
    }
}
