#if os(macOS)
import DeckBarCore
import Foundation
import Observation

@MainActor @Observable
public final class MacLicenseController {
    public private(set) var currentLicense: ValidatedLicense?
    public private(set) var activationError: String?
    public private(set) var isGateEnforced: Bool

    private let store: LicenseKeyFileStore
    private let verifier: LicenseVerifier

    public init(
        store: LicenseKeyFileStore = .defaultMacOSStore(),
        verifier: LicenseVerifier = .official(),
        isGateEnforced: Bool = !DeckBarFeatureGate.isSourceBuildBypassEnabled()
    ) {
        self.store = store
        self.verifier = verifier
        self.isGateEnforced = isGateEnforced
        reload()
    }

    public var tier: LicenseTier {
        currentLicense?.tier ?? .free
    }

    public var featureGate: DeckBarFeatureGate {
        DeckBarFeatureGate(tier: tier, isGateEnforced: isGateEnforced)
    }

    public func isUnlocked(_ feature: DeckBarFeature) -> Bool {
        featureGate.isUnlocked(feature)
    }

    public func reload() {
        activationError = nil
        guard let savedKey = store.loadKey() else {
            currentLicense = nil
            return
        }
        do {
            currentLicense = try verifier.verify(savedKey)
        } catch {
            currentLicense = nil
            activationError = (error as? LicenseValidationError)?.description ?? "已保存的授权密钥无效。"
        }
    }

    @discardableResult
    public func activate(key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            activationError = "请输入完整的 DeckBar Pro 密钥。"
            return false
        }
        do {
            let validated = try verifier.verify(trimmed)
            try store.saveKey(validated.rawKey)
            currentLicense = validated
            activationError = nil
            return true
        } catch let error as LicenseValidationError {
            activationError = error.description
            return false
        } catch {
            activationError = "无法保存授权文件，请检查磁盘权限后重试。"
            return false
        }
    }

    public func deactivate() {
        try? store.deleteKey()
        currentLicense = nil
        activationError = nil
    }

    public func clearActivationError() {
        activationError = nil
    }
}
#endif
