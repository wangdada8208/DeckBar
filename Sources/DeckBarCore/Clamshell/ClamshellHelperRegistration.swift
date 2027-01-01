import Foundation

public struct ClamshellHelperInstallOutcome: Equatable, Sendable {
    public let status: ClamshellHelperStatus
    public let requiresSystemApprovalGuide: Bool
    public let diagnosticMessage: String?

    public init(
        status: ClamshellHelperStatus,
        requiresSystemApprovalGuide: Bool = false,
        diagnosticMessage: String? = nil
    ) {
        self.status = status
        self.requiresSystemApprovalGuide = requiresSystemApprovalGuide
        self.diagnosticMessage = diagnosticMessage
    }
}

public enum ClamshellHelperRegistration {
    public static func install(
        status: () -> ClamshellHelperStatus,
        register: () throws -> Void,
        formatError: (Error) -> String = { DeckBarErrorFormatter.clamshellInstallFailureMessage(for: $0) }
    ) -> ClamshellHelperStatus {
        installOutcome(status: status, register: register, formatError: formatError).status
    }

    public static func installOutcome(
        status: () -> ClamshellHelperStatus,
        register: () throws -> Void,
        formatError: (Error) -> String = { DeckBarErrorFormatter.clamshellInstallFailureMessage(for: $0) }
    ) -> ClamshellHelperInstallOutcome {
        let initialStatus = status()
        switch initialStatus {
        case .ready:
            return ClamshellHelperInstallOutcome(status: .ready)
        case .needsApproval:
            return ClamshellHelperInstallOutcome(status: .needsApproval, requiresSystemApprovalGuide: true)
        case .unavailable(let message):
            return ClamshellHelperInstallOutcome(status: .unavailable(message), diagnosticMessage: message)
        case .notInstalled:
            break
        }

        do {
            try register()
            let postStatus = status()
            switch postStatus {
            case .ready:
                return ClamshellHelperInstallOutcome(status: .ready)
            case .needsApproval:
                return ClamshellHelperInstallOutcome(status: .needsApproval, requiresSystemApprovalGuide: true)
            case .notInstalled:
                return ClamshellHelperInstallOutcome(status: .notInstalled, requiresSystemApprovalGuide: true)
            case .unavailable(let message):
                return ClamshellHelperInstallOutcome(status: .unavailable(message), diagnosticMessage: message)
            }
        } catch {
            let postStatus = status()
            switch postStatus {
            case .ready:
                return ClamshellHelperInstallOutcome(status: .ready)
            case .needsApproval:
                let isExpected = DeckBarErrorFormatter.isClamshellApprovalRequiredError(error)
                    || DeckBarErrorFormatter.isClamshellAlreadyRegisteredError(error)
                return ClamshellHelperInstallOutcome(
                    status: .needsApproval,
                    requiresSystemApprovalGuide: true,
                    diagnosticMessage: isExpected ? nil : formatError(error)
                )
            case .notInstalled:
                let message = formatError(error)
                return ClamshellHelperInstallOutcome(
                    status: .unavailable(message),
                    requiresSystemApprovalGuide: DeckBarErrorFormatter.isClamshellApprovalRequiredError(error),
                    diagnosticMessage: message
                )
            case .unavailable(let message):
                return ClamshellHelperInstallOutcome(status: .unavailable(message), diagnosticMessage: message)
            }
        }
    }
}
