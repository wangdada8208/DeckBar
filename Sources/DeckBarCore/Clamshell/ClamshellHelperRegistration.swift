import Foundation

public enum ClamshellHelperRegistrationError: Error, Sendable {
    case reregistrationFailed(unregisterError: (any Error)?, registerError: any Error)
}

public enum ClamshellHelperRegistration {
    public static func install(
        status: () -> ClamshellHelperStatus,
        register: () throws -> Void,
        unregister: () throws -> Void,
        formatError: (Error) -> String = { DeckBarErrorFormatter.clamshellInstallFailureMessage(for: $0) }
    ) -> ClamshellHelperStatus {
        let initialStatus = status()
        var unregisterError: Error?
        var clearedPriorApproval = false

        switch initialStatus {
        case .ready, .unavailable:
            return initialStatus
        case .needsApproval:
            do {
                try unregister()
            } catch {
                unregisterError = error
            }
            clearedPriorApproval = unregisterError == nil && status() != .needsApproval
        case .notInstalled:
            break
        }

        do {
            try register()
            return status()
        } catch {
            let postStatus = status()
            switch postStatus {
            case .ready:
                return .ready
            case .needsApproval:
                let isExpectedApprovalFlow = DeckBarErrorFormatter.isClamshellApprovalRequiredError(error)
                    && (initialStatus == .notInstalled || clearedPriorApproval)
                if isExpectedApprovalFlow {
                    return .needsApproval
                }
                if initialStatus == .needsApproval {
                    return .unavailable(formatError(
                        ClamshellHelperRegistrationError.reregistrationFailed(
                            unregisterError: unregisterError,
                            registerError: error
                        )
                    ))
                }
                return .unavailable(formatError(error))
            case .notInstalled, .unavailable:
                if initialStatus == .needsApproval, unregisterError != nil {
                    return .unavailable(formatError(
                        ClamshellHelperRegistrationError.reregistrationFailed(
                            unregisterError: unregisterError,
                            registerError: error
                        )
                    ))
                }
                return .unavailable(formatError(error))
            }
        }
    }
}
