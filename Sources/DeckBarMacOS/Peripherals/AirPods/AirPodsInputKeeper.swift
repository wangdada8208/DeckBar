#if os(macOS)
import CoreAudio

// The engine owns this value on its audio queue. The callback captures no state.
struct AirPodsInputKeeper {
    private var device: AudioDeviceID = 0
    private var process: AudioDeviceIOProcID?

    var isHolding: Bool { process != nil }

    mutating func start(on input: AudioDeviceID) -> Bool {
        if isHolding && input == device { return true }
        stop()
        var candidate: AudioDeviceIOProcID?
        guard AudioDeviceCreateIOProcIDWithBlock(&candidate, input, nil, { _, _, _, _, _ in }) == noErr,
            let candidate
        else { return false }
        guard Self.disableStreams(on: input, process: candidate, scope: kAudioDevicePropertyScopeInput),
            Self.disableStreams(on: input, process: candidate, scope: kAudioDevicePropertyScopeOutput),
            AudioDeviceStart(input, candidate) == noErr
        else {
            AudioDeviceDestroyIOProcID(input, candidate)
            return false
        }
        device = input
        process = candidate
        return true
    }

    mutating func stop() {
        guard let process else { return }
        AudioDeviceStop(device, process)
        AudioDeviceDestroyIOProcID(device, process)
        device = 0
        self.process = nil
    }

    private static func disableStreams(
        on device: AudioDeviceID, process: AudioDeviceIOProcID,
        scope: AudioObjectPropertyScope
    ) -> Bool {
        var streams = AirPodsAudioHardware.address(kAudioDevicePropertyStreams, scope: scope)
        guard AudioObjectHasProperty(device, &streams) else { return true }
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &bytes) == noErr else { return false }
        let count = bytes / UInt32(MemoryLayout<AudioStreamID>.size)
        guard count > 0 else { return true }

        // AudioHardwareIOProcStreamUsage has a flexible array of UInt32 flags after the count.
        let pointerSize = MemoryLayout<AudioDeviceIOProcID>.size
        let flagSize = MemoryLayout<UInt32>.size
        let size = pointerSize + flagSize * (Int(count) + 1)
        let buffer = UnsafeMutableRawPointer.allocate(
            byteCount: size, alignment: MemoryLayout<AudioDeviceIOProcID>.alignment)
        defer { buffer.deallocate() }
        buffer.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        buffer.storeBytes(of: process, as: AudioDeviceIOProcID.self)
        buffer.storeBytes(of: count, toByteOffset: pointerSize, as: UInt32.self)
        var usage = AirPodsAudioHardware.address(kAudioDevicePropertyIOProcStreamUsage, scope: scope)
        return AudioObjectSetPropertyData(device, &usage, 0, nil, UInt32(size), buffer) == noErr
    }
}
#endif
