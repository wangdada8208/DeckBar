import XCTest
@testable import DeckBarCore

final class LicenseVerifierTests: XCTestCase {
    // Offline test vector signed by the official Ed25519 key pair (no private key in repo).
    private let officialVectorKey =
        "DECKBAR-PRO-eyJlbWFpbCI6InZlY3RvckBkZWNrYmFyLnRlc3QiLCJpZCI6InRlc3QtdmVjdG9yLTAwMSIsImlzc3VlZEF0IjoxNzY2MTMxMjAwLCJ0aWVyIjoicHJvIiwidiI6MX0.8TQVzL9ARZgYiJ6cEDrlNtLlel1fvEHzBgI-AspTe3Bqp4LjN9j_iAuFVVFP-qk-wMkW0bLFpselj8DalIFADg"

    func testOfficialPublicKeyVerifiesOfflineVector() throws {
        let verifier = LicenseVerifier.official()
        let license = try verifier.verify(officialVectorKey)

        XCTAssertEqual(license.tier, .pro)
        XCTAssertEqual(license.payload.v, 1)
        XCTAssertEqual(license.payload.id, "test-vector-001")
        XCTAssertEqual(license.payload.tier, "pro")
        XCTAssertEqual(license.payload.email, "vector@deckbar.test")
        XCTAssertEqual(license.payload.issuedAt, 1_766_131_200)
        XCTAssertEqual(license.maskedEmail, "ve***@deckbar.test")
    }

    func testTrimsSurroundingWhitespaceAndNewlines() throws {
        let verifier = LicenseVerifier.official()
        let license = try verifier.verify("  \n\(officialVectorKey)\r\n  ")
        XCTAssertEqual(license.payload.id, "test-vector-001")
    }

    func testTamperedPayloadFailsVerification() {
        let verifier = LicenseVerifier.official()
        let parts = officialVectorKey.split(separator: ".", omittingEmptySubsequences: false)
        let tamperedPayload = Data(
            #"{"email":"evil@deckbar.test","id":"test-vector-001","issuedAt":1766131200,"tier":"pro","v":1}"#.utf8
        )
        let key = "DECKBAR-PRO-\(Base64URL.encode(tamperedPayload)).\(parts[1])"

        XCTAssertThrowsError(try verifier.verify(key)) { error in
            XCTAssertEqual(error as? LicenseValidationError, .invalidSignature)
        }
    }

    func testTamperedSignatureFailsVerification() {
        let verifier = LicenseVerifier.official()
        var chars = Array(officialVectorKey)
        let last = chars.count - 1
        chars[last] = chars[last] == "A" ? "B" : "A"
        let tampered = String(chars)

        XCTAssertThrowsError(try verifier.verify(tampered)) { error in
            XCTAssertEqual(error as? LicenseValidationError, .invalidSignature)
        }
    }

    func testWrongPrefixAndMalformedFormatRejected() {
        let verifier = LicenseVerifier.official()

        XCTAssertThrowsError(try verifier.verify("INVALID-abc.def")) { error in
            XCTAssertEqual(error as? LicenseValidationError, .invalidPrefix)
        }
        XCTAssertThrowsError(try verifier.verify("DECKBAR-PRO-onlyonepart")) { error in
            XCTAssertEqual(error as? LicenseValidationError, .invalidFormat)
        }
        XCTAssertThrowsError(try verifier.verify("DECKBAR-PRO-a.b.c")) { error in
            XCTAssertEqual(error as? LicenseValidationError, .invalidFormat)
        }
        XCTAssertThrowsError(try verifier.verify("DECKBAR-PRO-abc=.def")) { error in
            XCTAssertEqual(error as? LicenseValidationError, .invalidBase64)
        }
        XCTAssertThrowsError(try verifier.verify("DECKBAR-PRO-abc.def")) { error in
            XCTAssertEqual(error as? LicenseValidationError, .invalidFormat)
        }
    }

    func testPureSwiftEd25519MatchesRFC8032Vector1() {
        // RFC 8032 Section 7.1 TEST 1 (empty message)
        let publicKey = hexBytes("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")
        let signature = hexBytes(
            "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155" +
            "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"
        )
        XCTAssertTrue(Ed25519PureSwift.verify(signature: signature, message: Data(), publicKey: publicKey))

        // Flip one bit in message -> must fail
        XCTAssertFalse(Ed25519PureSwift.verify(signature: signature, message: Data([0x00]), publicKey: publicKey))
    }

    func testPureSwiftEd25519MatchesRFC8032Vector2() {
        // RFC 8032 Section 7.1 TEST 2 (1-byte message 0x72)
        let publicKey = hexBytes("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c")
        let message = Data([0x72])
        let signature = hexBytes(
            "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da" +
            "085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"
        )
        XCTAssertTrue(Ed25519PureSwift.verify(signature: signature, message: message, publicKey: publicKey))
        XCTAssertFalse(Ed25519PureSwift.verify(signature: signature, message: Data([0x73]), publicKey: publicKey))
    }

    func testInvalidPublicKeyLengthRejected() {
        XCTAssertThrowsError(try LicenseVerifier(publicKey: Data([0x01, 0x02]))) { error in
            XCTAssertEqual(error as? LicenseValidationError, .invalidPublicKey)
        }
    }

    func testMaskEmailEdgeCases() {
        XCTAssertEqual(ValidatedLicense.maskEmail("a@example.com"), "a***@example.com")
        XCTAssertEqual(ValidatedLicense.maskEmail("ab@example.com"), "a***@example.com")
        XCTAssertEqual(ValidatedLicense.maskEmail("alice@example.com"), "al***@example.com")
        XCTAssertEqual(ValidatedLicense.maskEmail("not-an-email"), "***")
    }

    func testLicenseKeyFileStorePersistsWithRestrictedPermissions() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeckBarLicenseStore-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("license.key")
        let store = LicenseKeyFileStore(fileURL: fileURL)
        XCTAssertNil(store.loadKey())

        try store.saveKey("  \(officialVectorKey)\n")
        XCTAssertEqual(store.loadKey(), officialVectorKey)

        let dirAttrs = try FileManager.default.attributesOfItem(atPath: dir.path)
        let fileAttrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let dirMode = (dirAttrs[.posixPermissions] as? NSNumber)?.intValue
        let fileMode = (fileAttrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(dirMode, 0o700)
        XCTAssertEqual(fileMode, 0o600)

        try store.deleteKey()
        XCTAssertNil(store.loadKey())
    }

    func testFeatureGateBoundariesForFreeAndPro() {
        let freeGate = DeckBarFeatureGate(tier: .free, isGateEnforced: true)
        let proGate = DeckBarFeatureGate(tier: .pro, isGateEnforced: true)
        let sourceBypassGate = DeckBarFeatureGate(tier: .free, isGateEnforced: false)

        let freeFeatures: [DeckBarFeature] = [
            .basicTelemetry, .softwareDimming, .clipboardHistory,
            .bluetoothPeripheralList, .externalVolumeEject, .keepAwakeDisplay, .autoUpdate
        ]
        let proFeatures: [DeckBarFeature] = [
            .agentQuota, .bluetoothMicRouting, .usbCDiagnostics, .processDrilldown,
            .ddcHardwareBrightness, .clamshellKeepAwake, .smoothMouseScroll, .clipboardProFeatures
        ]

        for feature in freeFeatures {
            XCTAssertTrue(freeGate.isUnlocked(feature), "Free feature \(feature) must stay unlocked")
            XCTAssertTrue(proGate.isUnlocked(feature))
            XCTAssertTrue(sourceBypassGate.isUnlocked(feature))
        }
        for feature in proFeatures {
            XCTAssertFalse(freeGate.isUnlocked(feature), "Pro feature \(feature) must be locked on Free tier")
            XCTAssertTrue(proGate.isUnlocked(feature), "Pro feature \(feature) must unlock on Pro tier")
            XCTAssertTrue(sourceBypassGate.isUnlocked(feature))
        }

        XCTAssertEqual(freeGate.maxClipboardEntries, 20)
        XCTAssertEqual(proGate.maxClipboardEntries, ClipboardHistoryStore.defaultMaxEntries)
        XCTAssertEqual(sourceBypassGate.maxClipboardEntries, ClipboardHistoryStore.defaultMaxEntries)
    }

    func testSourceBuildBypassEnvironmentPrecedence() {
        #if DECKBAR_OFFICIAL_DISTRIBUTION
        XCTAssertFalse(DeckBarFeatureGate.isSourceBuildBypassEnabled(environment: [:]))
        XCTAssertFalse(DeckBarFeatureGate.isSourceBuildBypassEnabled(environment: ["DECKBAR_SOURCE_BUILD": "1"]))
        XCTAssertFalse(DeckBarFeatureGate.isSourceBuildBypassEnabled(environment: [
            "DECKBAR_DISTRIBUTION": "official",
            "DECKBAR_SOURCE_BUILD": "1"
        ]))
        #else
        XCTAssertFalse(DeckBarFeatureGate.isSourceBuildBypassEnabled(environment: [:]))
        XCTAssertTrue(DeckBarFeatureGate.isSourceBuildBypassEnabled(environment: ["DECKBAR_SOURCE_BUILD": "1"]))
        XCTAssertFalse(DeckBarFeatureGate.isSourceBuildBypassEnabled(environment: [
            "DECKBAR_DISTRIBUTION": "official",
            "DECKBAR_SOURCE_BUILD": "1"
        ]))
        #endif
    }

    func testEveryFeatureHasDisplayNameAndBenefitDescription() {
        for feature in DeckBarFeature.allCases {
            XCTAssertFalse(feature.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(feature.benefitDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func hexBytes(_ hex: String) -> Data {
        var bytes = [UInt8]()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        return Data(bytes)
    }
}
