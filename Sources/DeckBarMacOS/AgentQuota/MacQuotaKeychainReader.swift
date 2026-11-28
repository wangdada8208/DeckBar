import Foundation

public protocol QuotaKeychainReading: Sendable {
    func readPassword(service: String, account: String) -> String?
}

public struct DisabledQuotaKeychainReader: QuotaKeychainReading {
    public init() {}

    public func readPassword(service: String, account: String) -> String? {
        nil
    }
}

#if os(macOS)
import LocalAuthentication
import Security

public struct MacQuotaKeychainReader: QuotaKeychainReading {
    public init() {}

    public func readPassword(service: String, account: String) -> String? {
        let authenticationContext = LAContext()
        authenticationContext.interactionNotAllowed = true
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
            kSecUseAuthenticationContext: authenticationContext
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let password = String(data: data, encoding: .utf8),
              !password.isEmpty else {
            return nil
        }
        return password
    }
}
#endif
