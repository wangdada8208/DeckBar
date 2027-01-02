import Foundation
import XCTest
@testable import DeckBarCore

final class QuotaAlertEvaluatorTests: XCTestCase {
    func testExactlyTwentyPercentProducesWarning() {
        var evaluator = QuotaAlertEvaluator()
        let alert = evaluator.evaluate(snapshot(percent: 20), now: TestClock.now)
        XCTAssertEqual(alert?.level, .warning)
        XCTAssertTrue(alert?.title.contains("额度偏低") == true)
    }

    func testExactlyFivePercentProducesCritical() {
        var evaluator = QuotaAlertEvaluator()
        let alert = evaluator.evaluate(snapshot(percent: 5), now: TestClock.now)
        XCTAssertEqual(alert?.level, .critical)
        XCTAssertTrue(alert?.title.contains("即将耗尽") == true)
    }

    func testAboveWarningThresholdProducesNoAlert() {
        var evaluator = QuotaAlertEvaluator()
        XCTAssertNil(evaluator.evaluate(snapshot(percent: 20.1), now: TestClock.now))
    }

    func testSameLevelOnlyOnceWithinSameResetCycle() {
        var evaluator = QuotaAlertEvaluator()
        let reset = TestClock.date(secondsFromNow: 3600)
        let first = evaluator.evaluate(snapshot(percent: 18, resetsAt: reset), now: TestClock.now)
        let second = evaluator.evaluate(snapshot(percent: 17, resetsAt: reset), now: TestClock.now)
        XCTAssertNotNil(first)
        XCTAssertNil(second)
    }

    func testCriticalCanBeDeliveredAfterWarningInSameCycle() {
        var evaluator = QuotaAlertEvaluator()
        let reset = TestClock.date(secondsFromNow: 3600)
        let warning = evaluator.evaluate(snapshot(percent: 18, resetsAt: reset), now: TestClock.now)
        let critical = evaluator.evaluate(snapshot(percent: 4, resetsAt: reset), now: TestClock.now)
        XCTAssertEqual(warning?.level, .warning)
        XCTAssertEqual(critical?.level, .critical)
    }

    func testNewResetCycleReenablesSameLevelAlert() {
        var evaluator = QuotaAlertEvaluator()
        let firstReset = TestClock.date(secondsFromNow: 3600)
        let secondReset = TestClock.date(secondsFromNow: 7 * 3600)
        XCTAssertNotNil(evaluator.evaluate(snapshot(percent: 18, resetsAt: firstReset), now: TestClock.now))
        XCTAssertNotNil(evaluator.evaluate(snapshot(percent: 18, resetsAt: secondReset), now: TestClock.now))
    }

    func testLongCycleProviderDoesNotPruneOtherProvidersActiveKey() {
        var evaluator = QuotaAlertEvaluator()
        let fiveHourReset = TestClock.date(secondsFromNow: 3600)
        let thirtyDayReset = TestClock.date(secondsFromNow: 30 * 86_400)
        let shortSnap = makeSnapshot(id: "codex", displayName: "Codex", status: .warning, remainingPercent: 10, resetsAt: fiveHourReset)
        let longSnap = makeSnapshot(id: "cursor", displayName: "Cursor", status: .warning, remainingPercent: 10, resetsAt: thirtyDayReset)
        XCTAssertNotNil(evaluator.evaluate(shortSnap, now: TestClock.now))
        XCTAssertNotNil(evaluator.evaluate(longSnap, now: TestClock.now))
        XCTAssertNil(evaluator.evaluate(shortSnap, now: TestClock.now))
    }

    func testRelativeResetDriftWithinSixHourBucketDoesNotRealert() {
        var evaluator = QuotaAlertEvaluator()
        let first = evaluator.evaluate(snapshot(percent: 4, resetsAt: TestClock.date(secondsFromNow: 3600)), now: TestClock.now)
        let drifted = evaluator.evaluate(snapshot(percent: 4, resetsAt: TestClock.date(secondsFromNow: 3900)), now: TestClock.date(secondsFromNow: 300))
        XCTAssertNotNil(first)
        XCTAssertNil(drifted)
    }

    func testHealthyRecoveryRearmsNilResetAlert() {
        var evaluator = QuotaAlertEvaluator()
        XCTAssertNotNil(evaluator.evaluate(snapshot(percent: 18, resetsAt: nil), now: TestClock.now))
        XCTAssertNil(evaluator.evaluate(snapshot(percent: 18, resetsAt: nil), now: TestClock.now))
        _ = evaluator.evaluate(snapshot(percent: 80, resetsAt: nil), now: TestClock.now)
        XCTAssertNotNil(evaluator.evaluate(snapshot(percent: 18, resetsAt: nil), now: TestClock.date(secondsFromNow: 86_400)))
    }

    func testNonFinitePercentNeverAlerts() {
        var evaluator = QuotaAlertEvaluator()
        let reset = TestClock.date(secondsFromNow: 3600)
        for value in [Double.nan, Double.infinity, -Double.infinity] {
            let snap = makeSnapshot(id: "nan", status: .warning, remainingPercent: value, resetsAt: reset)
            XCTAssertNil(evaluator.evaluate(snap, now: TestClock.now))
        }
    }

    func testNilResetCycleStillDeduplicatesRepeatedAlerts() {
        var evaluator = QuotaAlertEvaluator()
        XCTAssertNotNil(evaluator.evaluate(snapshot(percent: 18, resetsAt: nil), now: TestClock.now))
        XCTAssertNil(evaluator.evaluate(snapshot(percent: 18, resetsAt: nil), now: TestClock.now))
    }

    func testSignedOutAndUnavailableNeverAlert() {
        var evaluator = QuotaAlertEvaluator()
        XCTAssertNil(evaluator.evaluate(makeSnapshot(id: "a", status: .signedOut, remainingPercent: 0), now: TestClock.now))
        XCTAssertNil(evaluator.evaluate(makeSnapshot(id: "b", status: .unavailable, remainingPercent: 0), now: TestClock.now))
    }

    func testResetHistoryAllowsTestingANewCycleExplicitly() {
        var evaluator = QuotaAlertEvaluator()
        let reset = TestClock.date(secondsFromNow: 3600)
        XCTAssertNotNil(evaluator.evaluate(snapshot(percent: 18, resetsAt: reset), now: TestClock.now))
        evaluator.resetHistory()
        XCTAssertNotNil(evaluator.evaluate(snapshot(percent: 18, resetsAt: reset), now: TestClock.now))
    }

    func testAlertBodyContainsPercentAndResetCountdown() {
        var evaluator = QuotaAlertEvaluator()
        let reset = TestClock.date(secondsFromNow: 90 * 60)
        let alert = evaluator.evaluate(snapshot(percent: 12, resetsAt: reset), now: TestClock.now)
        XCTAssertTrue(alert?.body.contains("剩余 12%") == true)
        XCTAssertTrue(alert?.body.contains("重置") == true)
    }

    func testSecretRedactorHidesExactSecretsAndBearerValues() {
        let secret = "sk-test-secret-value"
        let input = "Authorization: Bearer \(secret) {\"access_token\":\"\(secret)\"}"
        let redacted = QuotaSecretRedactor.redact(input, secrets: [secret])
        XCTAssertFalse(redacted.contains(secret))
        XCTAssertTrue(redacted.contains(QuotaSecretRedactor.redactionPlaceholder))
    }

    func testSecretRedactorHidesSensitiveJSONValues() {
        let input = #"{"access_token":"abc123456","refreshToken":"def456789","normal":"visible"}"#
        let redacted = QuotaSecretRedactor.redact(input)
        XCTAssertFalse(redacted.contains("abc123456"))
        XCTAssertFalse(redacted.contains("def456789"))
        XCTAssertTrue(redacted.contains("visible"))
    }

    func testFormattingUsesConcisePercentAndCountdown() {
        XCTAssertEqual(QuotaFormatting.percentString(74), "74%")
        XCTAssertEqual(QuotaFormatting.percentString(74.25), "74.3%")
        XCTAssertEqual(
            QuotaFormatting.resetCountdown(from: TestClock.now, to: TestClock.date(secondsFromNow: 90 * 60)),
            "1 小时 30 分钟后重置"
        )
    }

    private func snapshot(percent: Double, resetsAt: Date? = nil) -> AgentQuotaSnapshot {
        makeSnapshot(
            id: "test-agent",
            displayName: "Test Agent",
            status: QuotaStatusPolicy.status(forRemainingPercent: percent),
            remainingPercent: percent,
            resetsAt: resetsAt
        )
    }
}
