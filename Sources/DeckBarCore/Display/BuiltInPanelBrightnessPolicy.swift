public enum BuiltInPanelBrightnessPolicy {
    public static let suppressionHardwareBrightness = NormalizedLevel.zero
    public static let fallbackSavedBrightness = NormalizedLevel(0.5)
    public static let minimumRestoreBrightness = NormalizedLevel(0.35)
    public static let minimumMeaningfulCurrentBrightness = NormalizedLevel(0.05)

    public static func brightnessToSave(
        current: NormalizedLevel?,
        alreadySaved: NormalizedLevel?
    ) -> NormalizedLevel {
        if let alreadySaved {
            return alreadySaved
        }
        if let current, current > minimumMeaningfulCurrentBrightness {
            return current
        }
        return fallbackSavedBrightness
    }

    public static func restoreBrightness(saved: NormalizedLevel?) -> NormalizedLevel {
        let requested = saved ?? fallbackSavedBrightness
        return requested > minimumRestoreBrightness ? requested : minimumRestoreBrightness
    }
}
