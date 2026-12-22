public enum BuiltInPanelDecision: Equatable, Sendable {
    case suppress
    case restore
    case none
}

public enum BuiltInPanelPolicy {
    public static func decision(
        externalOnlyModeRequested: Bool,
        displays: [DisplayItem],
        currentSuppression: BuiltInPanelSuppression
    ) -> BuiltInPanelDecision {
        let hasBuiltInPanel = displays.contains { $0.isBuiltIn && $0.isOnline }
        let hasOnlineExternalDisplay = displays.contains { !$0.isBuiltIn && $0.isOnline }

        if externalOnlyModeRequested,
            hasBuiltInPanel,
            hasOnlineExternalDisplay,
            currentSuppression == .none
        {
            return .suppress
        }

        if !externalOnlyModeRequested || !hasOnlineExternalDisplay,
            currentSuppression != .none
        {
            return .restore
        }

        return .none
    }
}
