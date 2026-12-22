import Foundation

public enum GitHubReleaseParser {
    public static var currentArchitecture: String {
        #if arch(arm64)
        "arm64"
        #elseif arch(x86_64)
        "x86_64"
        #else
        "unknown"
        #endif
    }

    public static func parseLatestRelease(data: Data, architecture: String = currentArchitecture) throws -> AvailableUpdate {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let release = object as? [String: Any] else {
            throw UpdateFailure.invalidReleasePayload
        }

        if release["version"] is String, release["tag_name"] == nil {
            return try parseWebsiteManifest(data: data, architecture: architecture)
        }

        guard let tagName = release["tag_name"] as? String,
              let releaseURL = release["html_url"] as? String,
              let assetObjects = release["assets"] as? [[String: Any]] else {
            throw UpdateFailure.invalidReleasePayload
        }
        guard let version = SemanticVersion(parsing: tagName) else {
            throw UpdateFailure.invalidReleaseVersion(tagName)
        }

        let assets = try assetObjects.map { assetObject -> ReleaseAsset in
            guard let idNumber = assetObject["id"] as? NSNumber,
                  let sizeNumber = assetObject["size"] as? NSNumber,
                  let name = assetObject["name"] as? String,
                  let apiURL = assetObject["url"] as? String,
                  let browserDownloadURL = assetObject["browser_download_url"] as? String else {
                throw UpdateFailure.invalidReleasePayload
            }
            return ReleaseAsset(
                id: idNumber.intValue,
                name: name,
                apiURL: apiURL,
                browserDownloadURL: browserDownloadURL,
                sizeBytes: sizeNumber.int64Value
            )
        }

        let architectureLowercase = architecture.lowercased()
        let zipAssets = assets.filter { asset in
            isCompatibleZipAsset(named: asset.name, architecture: architectureLowercase)
        }
        guard let zipAsset = zipAssets.sorted(by: { lhs, rhs in
            compatibilityScore(named: lhs.name, architecture: architectureLowercase) > compatibilityScore(named: rhs.name, architecture: architectureLowercase)
        }).first else {
            throw UpdateFailure.noCompatibleAsset(architecture: architecture)
        }

        let checksumAsset = assets.first { asset in
            asset.name.caseInsensitiveCompare("SHA256SUMS.txt") == .orderedSame
        }
        let publishedAt = (release["published_at"] as? String).flatMap(parseGitHubDate)

        return AvailableUpdate(
            version: version,
            tagName: tagName,
            releaseURL: releaseURL,
            releaseNotes: release["body"] as? String ?? "",
            zipAsset: zipAsset,
            checksumAsset: checksumAsset,
            publishedAt: publishedAt
        )
    }

    public static func parseWebsiteManifest(
        data: Data,
        architecture: String = currentArchitecture,
        releasePageURL: String = "https://deckbar.wangdada8208.xyz/"
    ) throws -> AvailableUpdate {
        let manifest: WebsiteUpdateManifest
        do {
            manifest = try JSONDecoder().decode(WebsiteUpdateManifest.self, from: data)
        } catch {
            throw UpdateFailure.invalidReleasePayload
        }

        guard let version = SemanticVersion(parsing: manifest.version) else {
            throw UpdateFailure.invalidReleaseVersion(manifest.version)
        }
        guard let assetInfo = manifest.asset(for: architecture) else {
            throw UpdateFailure.noCompatibleAsset(architecture: architecture)
        }
        guard let zipURL = URL(string: assetInfo.zipUrl),
              let scheme = zipURL.scheme?.lowercased(),
              scheme == "https",
              let host = zipURL.host,
              !host.isEmpty else {
            throw UpdateFailure.invalidReleasePayload
        }
        guard assetInfo.size > 0 else {
            throw UpdateFailure.invalidReleasePayload
        }
        let normalizedHash = assetInfo.sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard isValidSHA256Hex(normalizedHash) else {
            throw UpdateFailure.invalidChecksumManifest
        }

        let tagName = "v\(version)"
        let fallbackName = "DeckBar-\(tagName)-\(architecture.lowercased()).zip"
        let candidateName = zipURL.lastPathComponent
        let inferredName = (!zipURL.path.hasSuffix("/") && isValidWebsiteZipFileName(candidateName))
            ? candidateName
            : fallbackName
        let zipAsset = ReleaseAsset(
            id: manifest.build ?? 0,
            name: inferredName,
            apiURL: assetInfo.zipUrl,
            browserDownloadURL: assetInfo.zipUrl,
            sizeBytes: assetInfo.size
        )
        let publishedAt = manifest.publishedAt.flatMap(parseGitHubDate)

        return AvailableUpdate(
            version: version,
            tagName: tagName,
            releaseURL: assetInfo.dmgUrl ?? releasePageURL,
            releaseNotes: manifest.releaseNotes ?? "",
            zipAsset: zipAsset,
            checksumAsset: nil,
            publishedAt: publishedAt,
            expectedSHA256: normalizedHash,
            buildNumber: manifest.build
        )
    }

    public static func failure(forHTTPStatus statusCode: Int, responseBody: Data? = nil) -> UpdateFailure? {
        if (200...299).contains(statusCode) { return nil }
        let bodyText = responseBody.flatMap { String(data: $0, encoding: .utf8) }?.lowercased() ?? ""
        if bodyText.contains("api rate limit exceeded") || bodyText.contains("secondary rate limit") {
            return .apiRateLimited
        }
        switch statusCode {
        case 401, 403:
            return .unauthorizedPrivateRepository
        case 404:
            return .releaseNotFound
        default:
            return .unexpectedHTTPStatus(statusCode)
        }
    }

    public static func parseSHA256Sums(_ text: String, fileName: String) throws -> String {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            guard let separatorIndex = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else { continue }

            let hash = String(line[..<separatorIndex])
            var listedName = String(line[separatorIndex...]).trimmingCharacters(in: .whitespaces)
            if listedName.hasPrefix("*") {
                listedName.removeFirst()
            }
            let baseName = (listedName as NSString).lastPathComponent
            guard baseName == fileName else { continue }
            guard isValidSHA256Hex(hash) else {
                throw UpdateFailure.invalidChecksumManifest
            }
            return hash.lowercased()
        }
        throw UpdateFailure.checksumMissing(fileName: fileName)
    }

    public static func isValidSHA256Hex(_ value: String) -> Bool {
        guard value.utf8.count == 64 else { return false }
        return value.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
        }
    }

    private static func isValidWebsiteZipFileName(_ name: String) -> Bool {
        guard !name.isEmpty,
              name != ".",
              name != "..",
              name != "/",
              !name.contains("/"),
              !name.contains("\\"),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return false
        }
        let lowercased = name.lowercased()
        return lowercased.hasSuffix(".zip") && lowercased.count > 4
    }

    private static func isCompatibleZipAsset(named name: String, architecture: String) -> Bool {
        let lowercased = name.lowercased()
        guard lowercased.hasPrefix("deckbar-"), lowercased.hasSuffix(".zip") else { return false }
        return lowercased.hasSuffix("-\(architecture).zip") || lowercased.contains(architecture)
    }

    private static func compatibilityScore(named name: String, architecture: String) -> Int {
        let lowercased = name.lowercased()
        if lowercased.hasSuffix("-\(architecture).zip") { return 2 }
        if lowercased.contains(architecture) { return 1 }
        return 0
    }

    private static func parseGitHubDate(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) {
            return date
        }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }
}
