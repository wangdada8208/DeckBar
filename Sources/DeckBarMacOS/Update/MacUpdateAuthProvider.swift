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
        "/usr/local/bin/gh",
        "/usr/bin/gh"
    ]

    private let environment: [String: String]
    private let tokenFileURL: URL
    private let ghTokenCache: GhTokenCache

    // Pure, testable token sanitisation (also used for file contents).
    static func sanitizedToken(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let firstLine = raw.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? raw
        let token = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, !token.contains(where: { $0.isWhitespace }) else { return nil }
        return token
    }

    static func defaultTokenFileURL() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("DeckBar/github-token", isDirectory: false)
    }

    public init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        tokenFileURL: URL? = nil
    ) {
        self.environment = environment
        self.tokenFileURL = tokenFileURL ?? Self.defaultTokenFileURL()
        self.ghTokenCache = GhTokenCache()
    }

    public func authentication() async -> UpdateAuthentication {
        if let fileToken = readTokenFile() {
            return UpdateAuthentication(token: fileToken, source: .keychainToken)
        }

        if let keychainToken = readKeychainToken() {
            // Migrate legacy Keychain token into the stable file store so it
            // survives ad-hoc re-signing (Keychain ACL is bound to CDHash).
            _ = writeTokenFile(keychainToken)
            return UpdateAuthentication(token: keychainToken, source: .keychainToken)
        }

        if let environmentToken = readEnvironmentToken() {
            return UpdateAuthentication(token: environmentToken, source: .environmentToken)
        }

        if let ghToken = await readGitHubCLIToken() {
            return UpdateAuthentication(token: ghToken, source: .ghCLI)
        }

        return .none
    }

    public func saveToken(_ token: String) async throws {
        guard let trimmedToken = Self.sanitizedToken(token) else {
            throw UpdateFailure.invalidToken
        }

        guard writeTokenFile(trimmedToken) else {
            throw UpdateFailure.tokenFileSaveFailed
        }

        // Best-effort legacy cleanup so old Keychain copy cannot resurrect
        // a cleared/rotated token. Failure to remove is not fatal: the file
        // store now takes precedence on read.
        _ = deleteKeychainToken(ignoreErrors: true)
    }

    public func clearToken() async throws {
        let removedFile = removeTokenFile()
        let removedKeychain = deleteKeychainToken(ignoreErrors: false)
        ghTokenCache.clear()
        guard removedFile || removedKeychain else {
            throw UpdateFailure.keychainClearFailed
        }
    }

    // MARK: - File store (0600)

    func readTokenFile() -> String? {
        guard let data = try? Data(contentsOf: tokenFileURL),
              let raw = String(data: data, encoding: .utf8) else {
            return nil
        }
        return Self.sanitizedToken(raw)
    }

    @discardableResult
    func writeTokenFile(_ token: String) -> Bool {
        let fm = FileManager.default
        let directory = tokenFileURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        } catch {
            return false
        }
        guard let data = token.data(using: .utf8) else { return false }
        let created = fm.createFile(
            atPath: tokenFileURL.path,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        )
        if !created {
            do {
                try data.write(to: tokenFileURL, options: [.atomic])
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenFileURL.path)
            } catch {
                return false
            }
        }
        // createFile on an existing file does not update permissions/contents
        // via attributes; enforce both explicitly (idempotent migration path).
        do {
            if try? Data(contentsOf: tokenFileURL) != data {
                try data.write(to: tokenFileURL, options: [.atomic])
            }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenFileURL.path)
        } catch {
            return false
        }
        // Verify the restrictive mode actually landed; never report success
        // for a world-readable credential file.
        if let attrs = try? fm.attributesOfItem(atPath: tokenFileURL.path),
           let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue,
           perms & 0o077 != 0 {
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenFileURL.path)
            if let recheck = try? fm.attributesOfItem(atPath: tokenFileURL.path),
               let mode = (recheck[.posixPermissions] as? NSNumber)?.intValue,
               mode & 0o077 != 0 {
                return false
            }
        }
        return true
    }

    @discardableResult
    func removeTokenFile() -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: tokenFileURL.path) else { return true }
        return (try? fm.removeItem(at: tokenFileURL)) != nil
    }

    // MARK: - Keychain (legacy compatibility)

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
              let token = String(data: data, encoding: .utf8) else {
            return nil
        }
        return Self.sanitizedToken(token)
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

    // MARK: - gh CLI (cached, trusted paths only)

    private func readGitHubCLIToken() async -> String? {
        if let cached = ghTokenCache.cachedToken {
            return cached
        }
        guard let executablePath = findGitHubCLIExecutable() else {
            ghTokenCache.store(nil)
            return nil
        }
        guard let result = try? await MacCommandRunner.run(
            executablePath: executablePath,
            arguments: ["auth", "token"],
            timeout: .seconds(3)
        ), result.terminationStatus == 0 else {
            ghTokenCache.store(nil)
            return nil
        }
        guard let output = String(data: result.stdout, encoding: .utf8),
              let token = Self.sanitizedToken(output) else {
            ghTokenCache.store(nil)
            return nil
        }
        ghTokenCache.store(token)
        return token
    }

    private func readEnvironmentToken() -> String? {
        for key in ["DECKBAR_GITHUB_TOKEN", "GITHUB_TOKEN", "GH_TOKEN"] {
            if let token = Self.sanitizedToken(environment[key]) {
                return token
            }
        }
        return nil
    }

    private func findGitHubCLIExecutable() -> String? {
        let fileManager = FileManager.default
        // Trusted absolute paths only (no PATH fallback -> no PATH hijack).
        for path in Self.fixedGHPaths where fileManager.isExecutableFile(atPath: path) {
            return path
        }
        // Deliberately no PATH fallback: a user-writable PATH entry could
        // shadow `gh` (PATH hijack). Users should install gh to a fixed path.
        return nil
    }
}

private final class GhTokenCache: @unchecked Sendable {
    private let lock = NSLock()
    private var cached: String?
    private var hasCachedValue = false

    var cachedToken: String? {
        lock.lock()
        defer { lock.unlock() }
        return hasCachedValue ? cached : nil
    }

    var hasValue: Bool {
        lock.lock()
        defer { lock.unlock() }
        return hasCachedValue
    }

    func store(_ token: String?) {
        lock.lock()
        cached = token
        hasCachedValue = true
        lock.unlock()
    }

    func clear() {
        lock.lock()
        cached = nil
        hasCachedValue = false
        lock.unlock()
    }
}
#endif
