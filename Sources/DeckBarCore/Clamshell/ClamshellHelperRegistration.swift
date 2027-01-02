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
            return mapPostRegisterOutcome(status: status(), error: nil, formatError: formatError)
        } catch {
            return mapPostRegisterOutcome(status: status(), error: error, formatError: formatError)
        }
    }

    public static func repairApprovedHelper(
        status: @Sendable () -> ClamshellHelperStatus,
        unregister: @Sendable () async throws -> Void,
        waitAfterUnregister: @Sendable () async -> Void = {},
        register: @Sendable () throws -> Void,
        formatError: @Sendable (Error) -> String = { DeckBarErrorFormatter.clamshellInstallFailureMessage(for: $0) }
    ) async -> ClamshellHelperInstallOutcome {
        let initialStatus = status()
        switch initialStatus {
        case .needsApproval:
            return ClamshellHelperInstallOutcome(status: .needsApproval, requiresSystemApprovalGuide: true)
        case .notInstalled:
            return ClamshellHelperInstallOutcome(status: .notInstalled)
        case .unavailable(let message):
            return ClamshellHelperInstallOutcome(status: .unavailable(message), diagnosticMessage: message)
        case .ready:
            break
        }

        var unregisterError: Error?
        do {
            try await unregister()
        } catch {
            unregisterError = error
        }

        await waitAfterUnregister()

        if let unregisterError, status() == .ready {
            return ClamshellHelperInstallOutcome(
                status: .ready,
                diagnosticMessage: formatError(unregisterError)
            )
        }

        do {
            try register()
            return mapPostRegisterOutcome(status: status(), error: nil, formatError: formatError)
        } catch {
            return mapPostRegisterOutcome(status: status(), error: error, formatError: formatError)
        }
    }

    private static func mapPostRegisterOutcome(
        status postStatus: ClamshellHelperStatus,
        error: Error?,
        formatError: (Error) -> String
    ) -> ClamshellHelperInstallOutcome {
        guard let error else {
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
        }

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
