import Foundation

public enum QuotaSecretRedactor {
    public static let redactionPlaceholder = "〈已隐藏〉"

    public static func redact(_ input: String, secrets: [String] = []) -> String {
        var output = input

        for secret in secrets where secret.count >= 4 {
            output = output.replacingOccurrences(of: secret, with: redactionPlaceholder)
        }

        for (expression, template) in rules {
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            if expression.firstMatch(in: output, range: range) != nil {
                output = expression.stringByReplacingMatches(in: output, range: range, withTemplate: template)
            }
        }

        return output
    }

    public static func containsAnySecret(_ input: String, secrets: [String]) -> Bool {
        secrets.contains { secret in
            secret.count >= 4 && input.contains(secret)
        }
    }

    private static let rules: [(NSRegularExpression, String)] = [
        (
            #"(?i)(\"(?:access_token|accessToken|refresh_token|refreshToken|api_key|apiKey|authorization|token|id_token|idToken)\"\s*:\s*\")[^\"]*(\")"#,
            "$1\(redactionPlaceholder)$2"
        ),
        (#"(?i)(bearer\s+)[A-Za-z0-9._~+/=\-]{4,}"#, "$1\(redactionPlaceholder)"),
        (#"(?i)((?:access_token|refresh_token|api_key|token)=)[^&\s]+"#, "$1\(redactionPlaceholder)")
    ].compactMap { pattern, template in
        (try? NSRegularExpression(pattern: pattern)).map { ($0, template) }
    }
}
