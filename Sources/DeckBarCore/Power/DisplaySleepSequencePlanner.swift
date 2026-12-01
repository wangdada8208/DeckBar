public enum DisplaySleepUserInterfaceStep: Equatable, Sendable, Codable {
    case closePopover
    case waitForPointerRelease
}

public enum DisplaySleepMethod: Equatable, Sendable, Codable {
    case pmsetDisplaySleepNow
    case ioDisplayWranglerIdleFallback
}

public enum DisplaySleepSequencePlanner {
    public static let pointerReleaseSettlingNanoseconds: UInt64 = 350_000_000
    public static let userInterfacePreamble: [DisplaySleepUserInterfaceStep] = [
        .closePopover,
        .waitForPointerRelease
    ]
    public static let hardwareMethodOrder: [DisplaySleepMethod] = [
        .pmsetDisplaySleepNow,
        .ioDisplayWranglerIdleFallback
    ]
}
