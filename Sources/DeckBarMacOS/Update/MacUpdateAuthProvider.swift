#if os(macOS)
import DeckBarCore
import Foundation
import LocalAuthentication
import Security

public struct MacUpdateAuthProvider: UpdateAuthProvider {
    private static let keychainService = "com.wangdada8208.deckbar.updater"
    private static let keychainAccount = "github-token"
    private static let fixedGHPaths = [
        "/opt/homebrew/bin/gh",
        "/usr/local/bin/gh"
    ]

    private let environment: [String: String]

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.environment = environment
    }

    public func authentication() async -> UpdateAuthentication {
        if let keychainToken = readKeychainToken() {
            return UpdateAuthentication(token: keychainToken, source: .keychainToken)
        }

        if let ghToken = await readGitHubCLIToken() {
            return UpdateAuthentication(token: ghToken, source: .ghCLI)
        }

        if let environmentToken = readEnvironmentToken() {
            return UpdateAuthentication(token: environmentToken, source: .environmentToken)
        }

        return .none
    }

    public func saveToken(_ token: String) async throws {
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty, !trimmedToken.contains(where: { $0.isWhitespace }) else {
            throw UpdateFailure.invalidToken
        }

        deleteKeychainToken(ignoreErrors: true)
        guard let tokenData = trimmedToken.data(using: .utf8) else {
            throw UpdateFailure.invalidToken
        }

        let attributes: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.keychainService,
            kSecAttrAccount: Self.keychainAccount,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData: tokenData
        ]
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw UpdateFailure.keychainSaveFailed
        }
    }

    public func clearToken() async throws {
        guard deleteKeychainToken(ignoreErrors: false) else {
            throw UpdateFailure.keychainClearFailed
        }
    }

    private func readKeychainToken() -> String? {
        let authenticationContext = LAContext()
        authenticationContext.interactionNotAllowed = true
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.keychainService,
            kSecAttrAccount: Self.keychainAccount,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
            kSecUseAuthenticationContext: authenticationContext
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let token = String(data: data, encoding: .utf8),
              !token.isEmpty else {
            return nil
        }
        return token
    }

    @discardableResult
    private func deleteKeychainToken(ignoreErrors: Bool) -> Bool {
        let authenticationContext = LAContext()
        authenticationContext.interactionNotAllowed = true
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.keychainService,
            kSecAttrAccount: Self.keychainAccount,
            kSecUseAuthenticationContext: authenticationContext
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound || ignoreErrors
    }

    private func readGitHubCLIToken() async -> String? {
        guard let executablePath = findGitHubCLIExecutable() else { return nil }
        guard let result = try? await MacCommandRunner.run(
            executablePath: executablePath,
            arguments: ["auth", "token"],
            timeout: .seconds(3)
        ), result.terminationStatus == 0 else {
            return nil
        }
        guard let output = String(data: result.stdout, encoding: .utf8) else { return nil }
        let token = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, !token.contains(where: { $0.isWhitespace }) else { return nil }
        return token
    }

    private func readEnvironmentToken() -> String? {
        for key in ["DECKBAR_GITHUB_TOKEN", "GITHUB_TOKEN", "GH_TOKEN"] {
            guard let value = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty,
                  !value.contains(where: { $0.isWhitespace }) else {
                continue
            }
            return value
        }
        return nil
    }

    private func findGitHubCLIExecutable() -> String? {
        let fileManager = FileManager.default
        for path in Self.fixedGHPaths where fileManager.isExecutableFile(atPath: path) {
            return path
        }

        for directory in (environment["PATH"] ?? "").split(separator: ":") {
            let candidate = String(directory) + "/gh"
            if fileManager.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }
}
#endif
