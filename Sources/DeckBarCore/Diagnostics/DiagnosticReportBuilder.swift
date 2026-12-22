import Foundation

public enum DeckBarSupportLinks {
    public static let docsURLString = "https://github.com/wangdada8208/DeckBar#readme"
    public static let issuesURLString = "https://github.com/wangdada8208/DeckBar/issues"
    public static let changelogURLString = "https://github.com/wangdada8208/DeckBar/releases"
}

public struct DiagnosticDisplaySummary: Equatable, Sendable {
    public let name: String
    public let isBuiltIn: Bool
    public let isOnline: Bool
    public let controlMode: DisplayControlMode
    public let supportsVolume: Bool

    public init(
        name: String,
        isBuiltIn: Bool,
        isOnline: Bool,
        controlMode: DisplayControlMode,
        supportsVolume: Bool
    ) {
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.isOnline = isOnline
        self.controlMode = controlMode
        self.supportsVolume = supportsVolume
    }

    public init(display: DisplayItem) {
        self.name = display.name
        self.isBuiltIn = display.isBuiltIn
        self.isOnline = display.isOnline
        self.controlMode = display.controlMode
        self.supportsVolume = display.supportsVolume
    }
}

public struct DiagnosticErrorEntry: Equatable, Sendable {
    public let source: String
    public let message: String

    public init(source: String, message: String) {
        self.source = source
        self.message = message
    }
}

public struct DiagnosticReportInput: Equatable, Sendable {
    public let generatedAt: Date
    public let appVersion: String
    public let macOSVersion: String
    public let architecture: String
    public let displays: [DiagnosticDisplaySummary]
    public let isAccessibilityTrusted: Bool
    public let launchAtLogin: Bool
    public let isProUnlocked: Bool
    public let updateState: UpdateState
    public let updateAuthSource: UpdateAuthSource
    public let activeErrors: [DiagnosticErrorEntry]
    public let redactedSecrets: [String]

    public init(
        generatedAt: Date = Date(),
        appVersion: String,
        macOSVersion: String,
        architecture: String,
        displays: [DiagnosticDisplaySummary],
        isAccessibilityTrusted: Bool,
        launchAtLogin: Bool,
        isProUnlocked: Bool,
        updateState: UpdateState,
        updateAuthSource: UpdateAuthSource,
        activeErrors: [DiagnosticErrorEntry] = [],
        redactedSecrets: [String] = []
    ) {
        self.generatedAt = generatedAt
        self.appVersion = appVersion
        self.macOSVersion = macOSVersion
        self.architecture = architecture
        self.displays = displays
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.launchAtLogin = launchAtLogin
        self.isProUnlocked = isProUnlocked
        self.updateState = updateState
        self.updateAuthSource = updateAuthSource
        self.activeErrors = activeErrors
        self.redactedSecrets = redactedSecrets
    }
}

public enum DiagnosticReportBuilder {
    public static func build(_ input: DiagnosticReportInput) -> String {
        let secrets = input.redactedSecrets
        var lines: [String] = [
            "# DeckBar Diagnostic Report",
            "Generated At: \(formatISO8601(input.generatedAt))",
            "",
            "## Environment",
            "- App Version: \(redact(input.appVersion, secrets: secrets))",
            "- macOS Version: \(redact(input.macOSVersion, secrets: secrets))",
            "- Architecture: \(redact(input.architecture, secrets: secrets))",
            "- License Tier: \(input.isProUnlocked ? "Pro" : "Free")",
            "",
            "## Permissions & Startup",
            "- Accessibility Trusted: \(input.isAccessibilityTrusted ? "Yes" : "No")",
            "- Launch at Login: \(input.launchAtLogin ? "Enabled" : "Disabled")",
            "",
            "## Displays (\(input.displays.count))"
        ]

        if input.displays.isEmpty {
            lines.append("- None detected")
        } else {
            for display in input.displays {
                let kind = display.isBuiltIn ? "built-in" : "external"
                let connection = display.isOnline ? "online" : "offline"
                let volume = display.supportsVolume ? "yes" : "no"
                let safeName = redact(display.name, secrets: secrets)
                lines.append("- \(safeName) [\(kind), \(connection), mode: \(display.controlMode.rawValue), volume: \(volume)]")
            }
        }

        lines.append("")
        lines.append("## Updates")
        lines.append("- Update State: \(formatUpdateState(input.updateState, secrets: secrets))")
        lines.append("- Update Auth Source: \(input.updateAuthSource.rawValue)")

        let nonEmptyErrors = input.activeErrors.filter {
            !$0.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        lines.append("")
        lines.append("## Active Errors")
        if nonEmptyErrors.isEmpty {
            lines.append("- None")
        } else {
            for entry in nonEmptyErrors {
                let safeSource = redact(entry.source, secrets: secrets)
                let safeMessage = redact(entry.message, secrets: secrets)
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                lines.append("- [\(safeSource)] \(safeMessage)")
            }
        }

        lines.append("")
        lines.append("## Privacy Note")
        lines.append("- Excluded: license keys, GitHub tokens, clipboard history, and personal credentials.")

        return lines.joined(separator: "\n")
    }

    public static func suggestedFileName(for date: Date = Date()) -> String {
        let stamp = formatISO8601(date)
            .replacingOccurrences(of: ":", with: "-")
        return "DeckBar-Diagnostics-\(stamp).txt"
    }

    public static func redact(_ input: String, secrets: [String] = []) -> String {
        var output = QuotaSecretRedactor.redact(input, secrets: secrets)
        for expression in extraSecretPatterns {
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            if expression.firstMatch(in: output, range: range) != nil {
                output = expression.stringByReplacingMatches(
                    in: output,
                    range: range,
                    withTemplate: QuotaSecretRedactor.redactionPlaceholder
                )
            }
        }
        return output
    }

    private static func formatISO8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func formatUpdateState(_ state: UpdateState, secrets: [String]) -> String {
        switch state {
        case .idle:
            return "idle"
        case .checking:
            return "checking"
        case .upToDate(let checkedAt):
            return "upToDate (\(formatISO8601(checkedAt)))"
        case .available(let update):
            return "available (v\(update.version))"
        case .downloading(let version, let progress):
            let pct = Int((min(1, max(0, progress)) * 100).rounded())
            return "downloading (v\(version), \(pct)%)"
        case .verifying(let version):
            return "verifying (v\(version))"
        case .installing(let version):
            return "installing (v\(version))"
        case .failed(let message):
            return "failed (\(redact(message, secrets: secrets)))"
        }
    }

    private static let extraSecretPatterns: [NSRegularExpression] = [
        #"DECKBAR-PRO-[A-Za-z0-9._\-]+"#,
        #"github_pat_[A-Za-z0-9_]{20,}"#,
        #"gh[pousr]_[A-Za-z0-9]{20,}"#
    ].compactMap { pattern in
        try? NSRegularExpression(pattern: pattern)
    }
}
