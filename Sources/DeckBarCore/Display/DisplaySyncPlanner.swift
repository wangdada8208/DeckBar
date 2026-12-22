public enum DisplaySyncPlanner {
    public static func synchronizedBrightnessPlan(
        displays: [DisplayItem],
        target: NormalizedLevel,
        includeBuiltIn: Bool = true
    ) -> [DisplayID: NormalizedLevel] {
        Dictionary(
            displays
                .filter { $0.isOnline && (includeBuiltIn || !$0.isBuiltIn) }
                .map { ($0.id, target) },
            uniquingKeysWith: { _, latest in latest }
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
