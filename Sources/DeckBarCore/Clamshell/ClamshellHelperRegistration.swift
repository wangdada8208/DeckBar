import Foundation

public enum ClamshellHelperRegistration {
    public static func install(
        status: () -> ClamshellHelperStatus,
        register: () throws -> Void,
        unregister: () throws -> Void,
        formatError: (Error) -> String = { DeckBarErrorFormatter.clamshellInstallFailureMessage(for: $0) }
    ) -> ClamshellHelperStatus {
        let initialStatus = status()
        switch initialStatus {
        case .ready, .unavailable:
            return initialStatus
        case .needsApproval:
            try? unregister()
        case .notInstalled:
            break
        }

        do {
            try register()
            return status()
        } catch {
            let postStatus = status()
            switch postStatus {
            case .ready, .needsApproval:
                return postStatus
            case .notInstalled, .unavailable:
                return .unavailable(formatError(error))
            }
        }
    }
}
