import Foundation

public struct AudioInputDeviceDescriptor: Equatable, Sendable {
    public let id: UInt32
    public let name: String
    public let isBuiltIn: Bool
    public let isBluetoothHeadset: Bool

    public init(id: UInt32, name: String, isBuiltIn: Bool, isBluetoothHeadset: Bool) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.isBluetoothHeadset = isBluetoothHeadset
    }
}

public enum MicrophoneInputRoutingMode: String, CaseIterable, Sendable {
    case followSystem, preferBuiltIn, preferHeadset

    public func target(
        currentDefaultInputID: UInt32?, availableInputs: [AudioInputDeviceDescriptor],
        activeBluetoothOutput: String? = nil
    ) -> UInt32? {
        guard self != .followSystem else { return nil }
        let builtIn = availableInputs.first(where: \.isBuiltIn)
        var target = builtIn
        if self == .preferHeadset {
            let headsets = availableInputs.filter(\.isBluetoothHeadset)
            target =
                headsets.first { $0.name.lowercased() == activeBluetoothOutput?.lowercased() }
                ?? headsets.first { $0.id == currentDefaultInputID }
                ?? headsets.first ?? builtIn
        }
        return target?.id == currentDefaultInputID ? nil : target?.id
    }
}
