import Foundation

public enum QuotaSecretRedactor {
    public static let redactionPlaceholder = "〈已隐藏〉"

    public static func redact(_ input: String, secrets: [String] = []) -> String {
        var output = input

        for secret in secrets where secret.count >= 4 {
            output = output.replacingOccurrences(of: secret, with: redactionPlaceholder)
        }

        output = replacing(
            pattern: #"(?i)(\"(?:access_token|accessToken|refresh_token|refreshToken|api_key|apiKey|authorization|token|id_token|idToken)\"\s*:\s*\")[^\"]*(\")"#,
            template: "$1\(redactionPlaceholder)$2",
            in: output
        )
        output = replacing(
            pattern: #"(?i)(bearer\s+)[A-Za-z0-9._~+/=\-]{4,}"#,
            template: "$1\(redactionPlaceholder)",
            in: output
        )
        output = replacing(
            pattern: #"(?i)((?:access_token|refresh_token|api_key|token)=)[^&\s]+"#,
            template: "$1\(redactionPlaceholder)",
            in: output
        )

        return output
    }

    public static func containsAnySecret(_ input: String, secrets: [String]) -> Bool {
        secrets.contains { secret in
            secret.count >= 4 && input.contains(secret)
        }
    }

    private static func replacing(pattern: String, template: String, in input: String) -> String {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return input }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return expression.stringByReplacingMatches(in: input, range: range, withTemplate: template)
    }
}
