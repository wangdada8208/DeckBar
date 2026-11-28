public enum DisplaySyncPlanner {
    public static func synchronizedBrightnessPlan(
        displays: [DisplayItem],
        target: NormalizedLevel
    ) -> [DisplayID: NormalizedLevel] {
        Dictionary(
            uniqueKeysWithValues: displays
                .filter { $0.isOnline }
                .map { ($0.id, target) }
        )
    }

    public static func preferredSyncTarget(displays: [DisplayItem]) -> NormalizedLevel? {
        let onlineDisplays = displays.filter(\.isOnline)
        if let external = onlineDisplays.first(where: { !$0.isBuiltIn }) {
            return external.brightness
        }
        return onlineDisplays.first?.brightness
    }
}
