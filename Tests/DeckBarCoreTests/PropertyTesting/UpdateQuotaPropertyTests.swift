import Foundation
import XCTest

@testable import DeckBarCore

final class UpdateQuotaPropertyTests: XCTestCase {
    // v0.3.0 6b7d3d6: manifest checksums require exactly 64 hexadecimal digits.
    func testChecksumManifestNormalizesCaseAndRejectsInvalidASCII() {
        assertProperty(
            generator: { rng -> ([Character], Int, Int, String) in
                let digits = Array("0123456789abcdefABCDEF")
                return (rng.array(64...64) { $0.choose(digits) }, rng.int(0...63), rng.int(0...2), rng.string())
            },
            shrink: { input in
                PropertyShrink.int(input.1).map { (input.0, $0, input.2, input.3) }
                    + PropertyShrink.string(input.3).map { (input.0, input.1, input.2, $0) }
                    + [(Array(repeating: Character("A"), count: 64), input.1, input.2, input.3)]
            },
            check: { digits, index, corruption, suffix in
                let filename = "DeckBar-\(suffix.utf8.map { String($0, radix: 16) }.joined()).zip"
                let valid = String(digits)
                let parsed = try GitHubReleaseParser.parseSHA256Sums(
                    "# comment\n\(valid)  *folder/\(filename)", fileName: filename)
                guard parsed == valid.lowercased(), GitHubReleaseParser.isValidSHA256Hex(valid) else { return false }
                var unicodeHash = digits
                unicodeHash[index] = "²"
                guard !GitHubReleaseParser.isValidSHA256Hex(String(unicodeHash)) else { return false }

                var invalid = digits
                switch corruption {
                case 0: invalid[index] = "g"
                case 1: invalid.remove(at: index)
                default: invalid.insert("a", at: index)
                }
                do {
                    _ = try GitHubReleaseParser.parseSHA256Sums("\(String(invalid))  \(filename)", fileName: filename)
                    return false
                } catch {
                    return error as? UpdateFailure == .invalidChecksumManifest
                }
            }
        )
    }

    // v0.3.0 6b7d3d6: version precedence must ignore build IDs and reject malformed tags.
    func testSemanticVersionPrecedenceAndMalformedTags() {
        assertProperty(
            generator: { $0.array(5...5) { $0.int(0...100_000) } },
            shrink: { values in
                values.indices.flatMap { index in
                    PropertyShrink.int(values[index]).map { value in
                        var smaller = values
                        smaller[index] = value
                        return smaller
                    }
                }
            },
            check: { values in
                let base = "\(values[0]).\(values[1]).\(values[2])"
                let next = "\(values[0]).\(values[1]).\(values[2] + 1)"
                let lower = values[3]
                let higher = lower + 1 + values[4]
                guard let release = SemanticVersion(parsing: base),
                    let prerelease = SemanticVersion(parsing: "\(base)-rc.\(lower)"),
                    let laterPrerelease = SemanticVersion(parsing: "\(base)-rc.\(higher)+04"),
                    let later = SemanticVersion(parsing: next)
                else { return false }
                let invalid = [
                    "0\(base)", "\(base)-0\(lower)", "\(base)+", "\(base)-a..b", "\(base)+_", "\(base).1",
                    "\(base)+ß", "\(base)-ß", "\(base)+²", "\(base)-²"
                ]
                return prerelease < laterPrerelease && laterPrerelease < release && release < later
                    && SemanticVersion(parsing: " V\(base)+build.\(higher)\n") == release
                    && invalid.allSatisfy { SemanticVersion(parsing: $0) == nil }
            }
        )
    }

    // v0.3.0 6b7d3d6: update selection must pair the exact architecture archive with its checksum asset.
    func testReleaseSelectsExactArchitectureArchiveFromMixedAssets() {
        assertProperty(
            generator: { ($0.url(), $0.int(0...1), $0.int(0...12)) },
            shrink: { input in
                PropertyShrink.int(input.2).map { (input.0, input.1, $0) }
            },
            check: { endpoint, architecture, offset in
                let arch = ["arm64", "x86_64"][architecture]
                let other = ["x86_64", "arm64"][architecture]
                let exact = "DeckBar-v0.9.0-\(arch).zip"
                let names = [
                    "DeckBar-v0.9.0-\(other).zip", "DeckBar-\(arch)-compatible.zip", exact,
                    "DeckBar-v0.9.0-\(arch).dmg", "sha256SUMS.TXT"
                ]
                let start = offset % names.count
                let assets = (Array(names[start...]) + Array(names[..<start])).enumerated().map { index, name in
                    [
                        "id": index + 1, "name": name, "size": 50 + index,
                        "url": endpoint.appendingPathComponent(String(index)).absoluteString,
                        "browser_download_url": endpoint.appendingPathComponent(name).absoluteString
                    ] as [String: Any]
                }
                let data = try JSONSerialization.data(withJSONObject: [
                    "tag_name": "v0.9.0", "html_url": endpoint.absoluteString, "assets": assets
                ])
                let parsed = try GitHubReleaseParser.parseLatestRelease(data: data, architecture: arch.uppercased())
                return parsed.releaseURL == endpoint.absoluteString && parsed.zipAsset.name == exact
                    && parsed.checksumAsset?.name == "sha256SUMS.TXT"
            }
        )
    }

    // v0.3.0 6b7d3d6: replacement must stage beside the installed app and preserve the original on failure.
    func testInstallPlanKeepsBackupBesideTargetUntilRollback() {
        assertProperty(
            generator: { ($0.int(1...Int(Int32.max)), $0.int(0...3), $0.string()) },
            shrink: { input in
                PropertyShrink.int(input.0).filter { $0 > 0 }.map { ($0, input.1, input.2) }
                    + PropertyShrink.string(input.2).map { (input.0, input.1, $0) }
            },
            check: { pid, directory, label in
                let safeLabel = label.utf8.map { String($0, radix: 16) }.joined()
                let parent = ["/Applications", "/Users/Example/Some Apps", "/opt/中文", "/Volumes/DeckBar"][directory]
                let path = "\(parent)/DeckBar-\(safeLabel).app"
                let plan: UpdateInstallPlan
                do {
                    plan = try UpdateInstallPlanner.makeReplacementPlan(currentAppPath: path, processID: Int32(pid))
                } catch {
                    return directory == 3 && error as? UpdateFailure == .runningFromReadOnlyVolume
                }
                return directory != 3 && plan.targetAppPath == path && plan.processID == Int32(pid)
                    && [plan.incomingAppPath, plan.backupAppPath].allSatisfy {
                        ($0 as NSString).deletingLastPathComponent == parent && $0.hasSuffix(".\(pid)")
                    }
                    && Set([plan.targetAppPath, plan.incomingAppPath, plan.backupAppPath]).count == 3
                    && plan.steps == [
                        .copyNewVersionBesideCurrentApp, .exchangeCurrentAndIncomingApps,
                        .removeTemporaryFiles, .relaunchApp
                    ]
            }
        )
    }

    // v0.6.0 cefb0e1: 5-hour and weekly usage/reset windows were collapsed into a single window.
    func testQuotaWindowsClampIndependentlyAndSelectMostConstrained() {
        assertProperty(
            generator: { ($0.edgeDouble(-1000...1000), $0.edgeDouble(-1000...1000), $0.int(0...604_800)) },
            shrink: { input in
                PropertyShrink.double(input.0).map { ($0, input.1, input.2) }
                    + PropertyShrink.double(input.1).map { (input.0, $0, input.2) }
                    + PropertyShrink.int(input.2).map { (input.0, input.1, $0) }
            },
            check: { shortRaw, longRaw, seconds in
                let origin = Date(timeIntervalSince1970: 1_800_000_000)
                let short = AgentQuotaWindow(
                    id: "5h", label: "5 小时", remainingPercent: shortRaw,
                    resetsAt: origin.addingTimeInterval(Double(seconds)))
                let long = AgentQuotaWindow(
                    id: "weekly", label: "周", remainingPercent: longRaw,
                    resetsAt: origin.addingTimeInterval(Double(seconds + 1)))
                func expected(_ raw: Double) -> Double {
                    if raw.isNaN || raw < 0 { return 0 }
                    return raw > 100 ? 100 : raw
                }
                return short.remainingPercent == expected(shortRaw) && long.remainingPercent == expected(longRaw)
                    && short.usedPercent + short.remainingPercent == 100
                    && long.usedPercent + long.remainingPercent == 100
                    && AgentQuotaWindow.mostConstrained([long, short])
                        == (expected(shortRaw) <= expected(longRaw) ? short : long)
            }
        )
    }

    // v0.6.0 cefb0e1: reset values have to survive different provider timestamp encodings.
    func testQuotaResetDateParsesEquivalentEpochAndISORepresentations() {
        let iso = ISO8601DateFormatter()
        assertProperty(
            generator: { $0.int(1_600_000_000...2_200_000_000) },
            shrink: { value in
                PropertyShrink.int(value - 1_600_000_000).map { $0 + 1_600_000_000 }
            },
            check: { seconds in
                let date = Date(timeIntervalSince1970: Double(seconds))
                let encodings: [Any] = [
                    seconds, seconds * 1_000, " \(seconds)\n", String(seconds * 1_000), iso.string(from: date)
                ]
                return encodings.allSatisfy { QuotaDateParser.parse($0) == date }
                    && QuotaDateParser.parse("invalid:\(seconds)") == nil
            }
        )
    }

    func testQuotaResetRejectsNonfiniteEpochValues() {
        let invalid: [Any] = ["inf", "-inf", "NaN", "  +infinity\n", Double.infinity, -Double.infinity, Double.nan]
        for value in invalid {
            XCTAssertNil(QuotaDateParser.parse(value))
        }
    }

    func testQuotaResetPreservesGregorianBoundariesAndOffsetFallback() {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for timestamp in [
            "1600-02-29T23:59:59.025Z", "1900-03-01T00:00:00.999Z",
            "1969-12-31T23:59:59.125Z", "2000-02-29T00:00:00.001Z",
            "2025-05-31T18:30:00.025-04:00", "2025-05-31T18:30:00.123456Z"
        ] {
            guard let reference = formatter.date(from: timestamp), let actual = QuotaDateParser.parse(timestamp) else {
                XCTFail("Could not parse \(timestamp)")
                continue
            }
            XCTAssertEqual(actual.timeIntervalSince(reference), 0, accuracy: 0.000001, timestamp)
        }
    }

    // v0.6.0 cefb0e1: quota providers need stable urgency ordering across refresh order.
    func testQuotaProviderSortIsPermutationInvariant() {
        assertProperty(
            generator: { $0.array(1...16) { $0.int(0...4) } },
            shrink: PropertyShrink.array,
            check: { ranks in
                let statuses: [QuotaStatus] = [.exhausted, .warning, .ok, .signedOut, .unavailable]
                let snapshots = ranks.enumerated().map { index, rank in
                    AgentQuotaSnapshot(
                        id: "provider-\(index)", displayName: "Provider \(index)", status: statuses[rank],
                        remainingPercent: nil, usageSummary: "", resetsAt: nil,
                        updatedAt: Date(timeIntervalSince1970: 0))
                }
                let ordered = AgentQuotaHub.sorted(snapshots)
                return ordered == AgentQuotaHub.sorted(Array(snapshots.reversed()))
                    && ordered.map { statuses.firstIndex(of: $0.status)! } == ranks.sorted()
            }
        )
    }
}
