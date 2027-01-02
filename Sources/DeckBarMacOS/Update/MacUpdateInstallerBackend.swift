#if os(macOS)
import CryptoKit
import Darwin
import DeckBarCore
import Foundation

enum CodeSignaturePolicy: Equatable, Sendable {
    /// Enforces a Developer ID Application designated requirement pinned to
    /// DeckBar's bundle identifier and Team ID (resolved from the running
    /// Developer ID-signed `Bundle.main` when `expectedTeamIdentifier` is nil).
    /// Fails closed on ad-hoc or self-signed bundles.
    case strictDeveloperID(expectedTeamIdentifier: String? = nil)
    #if DEBUG
    /// Debug/test-only seam allowing ad-hoc fixture bundles during XCTest on
    /// machines without a Developer ID certificate. Compiled out in Release.
    case allowAdHocForTesting
    #endif
}

public struct MacUpdateInstallerBackend: UpdateInstallerBackend {
    static let helperBundleIdentifier = UpdateInstallPlanner.expectedHelperBundleIdentifier
    static let helperRelativePath = UpdateInstallPlanner.expectedHelperRelativePath
    static let helperPlistRelativePath = UpdateInstallPlanner.expectedHelperPlistRelativePath
    #if DEBUG
    static let allowAdHocSwapEnvironmentKey = "DECKBAR_ALLOW_ADHOC_SWAP_FOR_TESTS"
    #endif

    private let openCommand: String
    private let replacementExecutable: URL?
    private let signaturePolicy: CodeSignaturePolicy
    private let settleDelaySeconds: Int
    private let backupCleanupDelaySeconds: Int

    public init() {
        openCommand = "/usr/bin/open -n"
        replacementExecutable = Bundle.main.executableURL
        signaturePolicy = .strictDeveloperID()
        settleDelaySeconds = 3
        backupCleanupDelaySeconds = 2
    }

    init(
        openCommandForTesting: String,
        replacementExecutable: URL,
        signaturePolicy: CodeSignaturePolicy = .strictDeveloperID(),
        settleDelaySeconds: Int = 3,
        backupCleanupDelaySeconds: Int = 2
    ) {
        openCommand = openCommandForTesting
        self.replacementExecutable = replacementExecutable
        self.signaturePolicy = signaturePolicy
        self.settleDelaySeconds = settleDelaySeconds
        self.backupCleanupDelaySeconds = backupCleanupDelaySeconds
    }

    public func verifyAndStage(update: AvailableUpdate, archiveURL: URL, expectedSHA256: String) async throws -> UpdateStagedInstallation {
        let fileManager = FileManager.default
        let stagingDirectoryURL = fileManager.temporaryDirectory
            .appendingPathComponent("DeckBarUpdateStage-\(UUID().uuidString)", isDirectory: true)

        do {
            guard fileManager.fileExists(atPath: archiveURL.path) else {
                throw UpdateFailure.downloadFailed
            }
            try fileManager.createDirectory(at: stagingDirectoryURL, withIntermediateDirectories: true)

            let actualSHA256 = try sha256Hex(forFileAt: archiveURL)
            guard actualSHA256 == expectedSHA256.lowercased() else {
                throw UpdateFailure.checksumMismatch
            }

            try await runCheckedCommand(
                executablePath: "/usr/bin/ditto",
                arguments: ["-xk", archiveURL.path, stagingDirectoryURL.path],
                timeout: 60,
                failure: .extractionFailed
            )

            let stagedAppURL = stagingDirectoryURL.appendingPathComponent("DeckBar.app", isDirectory: true)
            try validateStagedApp(at: stagedAppURL)

            guard let codesignArguments = Self.codesignVerifyArguments(
                for: stagedAppURL,
                policy: signaturePolicy
            ) else {
                throw UpdateFailure.codeSignatureInvalid
            }
            try await runCheckedCommand(
                executablePath: "/usr/bin/codesign",
                arguments: codesignArguments,
                timeout: 30,
                failure: .codeSignatureInvalid
            )

            guard let helperCodesignArguments = Self.helperCodesignVerifyArguments(
                for: stagedAppURL,
                policy: signaturePolicy
            ) else {
                throw UpdateFailure.codeSignatureInvalid
            }
            try await runCheckedCommand(
                executablePath: "/usr/bin/codesign",
                arguments: helperCodesignArguments,
                timeout: 30,
                failure: .codeSignatureInvalid
            )

            return UpdateStagedInstallation(
                version: update.version,
                archiveURL: archiveURL,
                stagingDirectoryURL: stagingDirectoryURL,
                stagedAppURL: stagedAppURL
            )
        } catch {
            removeIfInsideTemporaryDirectory(stagingDirectoryURL)
            removeIfInsideTemporaryDirectory(archiveURL)
            throw error
        }
    }

    public func scheduleInstallation(of stagedInstallation: UpdateStagedInstallation) async throws {
        let currentAppURL = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let processID = ProcessInfo.processInfo.processIdentifier
        try await scheduleInstallation(
            of: stagedInstallation,
            replacingAppAt: currentAppURL,
            processID: processID
        )
    }

    func scheduleInstallation(
        of stagedInstallation: UpdateStagedInstallation,
        replacingAppAt currentAppURL: URL,
        processID: Int32
    ) async throws {
        let fileManager = FileManager.default
        let plan = try UpdateInstallPlanner.makeReplacementPlan(
            currentAppPath: currentAppURL.path,
            processID: processID
        )
        guard fileManager.fileExists(atPath: plan.targetAppPath) else {
            throw UpdateFailure.invalidInstallPath
        }
        guard let replacementExecutable,
              try currentAppURL.resourceValues(forKeys: [.volumeSupportsSwapRenamingKey]).volumeSupportsSwapRenaming == true else {
            throw UpdateFailure.installFailed("安装位置不支持原子交换。请手动更新 DeckBar。")
        }

        do {
            let incomingURL = URL(fileURLWithPath: plan.incomingAppPath, isDirectory: true)
            let backupURL = URL(fileURLWithPath: plan.backupAppPath, isDirectory: true)
            if fileManager.fileExists(atPath: incomingURL.path) {
                try fileManager.removeItem(at: incomingURL)
            }
            if fileManager.fileExists(atPath: backupURL.path) {
                try fileManager.removeItem(at: backupURL)
            }

            try await runCheckedCommand(
                executablePath: "/usr/bin/ditto",
                arguments: [stagedInstallation.stagedAppURL.path, incomingURL.path],
                timeout: 90,
                failure: .installFailed("无法把新版本复制到安装目录。请检查“应用程序”文件夹的写入权限。")
            )

            let scriptURL = stagedInstallation.stagingDirectoryURL.appendingPathComponent("install-update.sh")
            try Self.replacementShellScript(
                openCommand: openCommand,
                settleDelaySeconds: settleDelaySeconds,
                backupCleanupDelaySeconds: backupCleanupDelaySeconds
            ).write(to: scriptURL, atomically: true, encoding: .utf8)
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

            try spawnReplacementHelper(scriptURL: scriptURL, executable: replacementExecutable, plan: plan, stagedInstallation: stagedInstallation)
        } catch {
            try? fileManager.removeItem(atPath: plan.incomingAppPath)
            removeIfInsideTemporaryDirectory(stagedInstallation.stagingDirectoryURL)
            removeIfInsideTemporaryDirectory(stagedInstallation.archiveURL)
            throw error
        }
    }

    static func replacementShellScript(
        openCommand: String = "/usr/bin/open -n",
        simulateIncomingRemovalForRollbackTest: Bool = false,
        settleDelaySeconds: Int = 3,
        backupCleanupDelaySeconds: Int = 2
    ) -> String {
        let removeIncoming = simulateIncomingRemovalForRollbackTest ? #"rm -rf "$incoming_app" || exit 1"# : ""
        let settleSleep = settleDelaySeconds > 0 ? "sleep \(settleDelaySeconds)" : ":"
        let cleanupSleep = backupCleanupDelaySeconds > 0 ? "sleep \(backupCleanupDelaySeconds)" : ":"
        // Args: $1 pid  $2 target  $3 incoming  $4 backup  $5 archive  $6 staging  $7 executable
        // Legacy 6-arg calls (tests written before backup arg) are tolerated:
        // backup empty/non-matching falls back to "no backup" behaviour.
        return """
        #!/bin/sh
        set -u
        pid="$1"
        target_app="$2"
        incoming_app="$3"
        log_file="$HOME/Library/Logs/DeckBar/updater.log"
        mkdir -p "$HOME/Library/Logs/DeckBar" 2>/dev/null || true
        if touch "$log_file" 2>/dev/null; then
          exec >>"$log_file" 2>&1
        fi
        echo "[deckbar-updater] $(date '+%Y-%m-%d %H:%M:%S') start pid=$pid target=$target_app incoming=$incoming_app"
        if [ "$#" -ge 7 ]; then
          backup_app="$4"
          archive_file="$5"
          staging_root="$6"
          replacement_executable="$7"
        else
          backup_app=""
          archive_file="$4"
          staging_root="$5"
          replacement_executable="$6"
        fi
        cleanup_staging() {
          if [ -n "$staging_root" ] && [ "$staging_root" != "/" ]; then
            rm -rf "$staging_root" 2>/dev/null || true
          fi
          if [ -n "$archive_file" ] && [ "$archive_file" != "/" ]; then
            rm -f "$archive_file" 2>/dev/null || true
          fi
        }
        fail() {
          echo "[deckbar-updater] $(date '+%Y-%m-%d %H:%M:%S') FAILED: $1"
          if [ -n "$incoming_app" ] && [ -d "$incoming_app" ]; then
            rm -rf "$incoming_app" 2>/dev/null || true
          fi
          cleanup_staging
          exit 1
        }
        [ "$incoming_app" != "$target_app" ] && [ "$incoming_app" != "/" ] && [ "$target_app" != "/" ] || fail "invalid paths"
        wait_count=0
        while kill -0 "$pid" 2>/dev/null; do
          wait_count=$((wait_count + 1))
          [ "$wait_count" -le 25 ] || fail "timeout waiting for app pid $pid to exit"
          sleep 1
        done
        echo "[deckbar-updater] $(date '+%Y-%m-%d %H:%M:%S') app pid $pid exited after ${wait_count}s"
        [ -d "$target_app" ] && [ -d "$incoming_app" ] || fail "target or incoming missing"
        \(removeIncoming)
        # Backup strategy: RENAME_SWAP needs both paths to exist, so we cannot
        # move target aside first. Instead swap first; the old app then lives
        # at incoming_app and is kept there for a short settle window before
        # cleanup. backup_app is recorded for rollback bookkeeping only.
        have_backup=0
        if ! "$replacement_executable" --swap-staged-app "$incoming_app" "$target_app"; then
          echo "[deckbar-updater] swap failed"
          fail "swap failed"
        fi
        if [ -n "$backup_app" ] && [ "$backup_app" != "/" ]; then
          have_backup=1
        fi
        echo "[deckbar-updater] swap ok; old app now at $incoming_app (backup=$have_backup)"
        \(openCommand) "$target_app" >/dev/null 2>&1 &
        \(settleSleep)
        if [ "$have_backup" = "1" ]; then
          \(cleanupSleep)
          if kill -0 "$pid" 2>/dev/null; then
            echo "[deckbar-updater] old pid still alive unexpectedly; leaving backup for inspection"
          else
            rm -rf "$backup_app" "$incoming_app" 2>/dev/null || true
            echo "[deckbar-updater] cleaned old app leftovers"
          fi
        else
          rm -rf "$incoming_app" 2>/dev/null || true
        fi
        cleanup_staging
        echo "[deckbar-updater] done"
        exit 0

        """
    }

    public static func runSwapCommand(_ arguments: [String]) -> Int32? {
        runSwapCommand(arguments, signaturePolicy: defaultSwapSignaturePolicy())
    }

    static func runSwapCommand(
        _ arguments: [String],
        signaturePolicy: CodeSignaturePolicy,
        referenceBundleURL: URL = Bundle.main.bundleURL
    ) -> Int32? {
        guard arguments.first == "--swap-staged-app" else { return nil }
        guard arguments.count == 3, arguments[1].hasPrefix("/"), arguments[2].hasPrefix("/") else { return 1 }
        // Standardised real paths: resolve symlinks so /Applications vs
        // /private/var style aliases cannot smuggle a swap past checks.
        let incomingRaw = URL(fileURLWithPath: arguments[1]).standardizedFileURL
        let targetRaw = URL(fileURLWithPath: arguments[2]).standardizedFileURL
        let incoming = incomingRaw.resolvingSymlinksInPath()
        let target = targetRaw.resolvingSymlinksInPath()
        guard incoming != target,
              incoming.deletingLastPathComponent() == target.deletingLastPathComponent() else { return 1 }

        // Path-shape gate (U-P1-01): target must be DeckBar.app, incoming must
        // match the planner staging pattern `.DeckBar.app.incoming.<pid>`.
        guard UpdateInstallPlanner.isDeckBarAppBundleName(target.lastPathComponent),
              UpdateInstallPlanner.isIncomingAppName(incoming.lastPathComponent) else { return 1 }

        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let iVals = try? incoming.resourceValues(forKeys: keys), iVals.isDirectory == true, iVals.isSymbolicLink == false,
              let tVals = try? target.resourceValues(forKeys: keys), tVals.isDirectory == true, tVals.isSymbolicLink == false else { return 1 }

        // Both bundles must carry a valid Info.plist with our bundle id, and
        // incoming must contain a complete, metadata-valid power helper bundle.
        guard Self.hasValidDeckBarPlist(at: incoming),
              Self.hasValidDeckBarPlist(at: target),
              Self.hasValidPowerHelperBundle(at: incoming) else { return 1 }

        // Incoming must pass strict code-signature verification.
        guard Self.passesCodesignVerify(
            at: incoming,
            policy: signaturePolicy,
            referenceBundleURL: referenceBundleURL
        ) else { return 1 }

        let status = renamex_np(incoming.path, target.path, UInt32(RENAME_SWAP))
        if status != 0 {
            NSLog("DeckBar update app exchange failed with errno %d", errno)
            return 1
        }
        return 0
    }

    private static func defaultSwapSignaturePolicy() -> CodeSignaturePolicy {
        #if DEBUG
        if ProcessInfo.processInfo.environment[allowAdHocSwapEnvironmentKey] == "1" {
            return .allowAdHocForTesting
        }
        #endif
        return .strictDeveloperID()
    }

    static func hasValidDeckBarPlist(at appURL: URL) -> Bool {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let facts = UpdateInstallPlanner.bundleFacts(infoPlistData: data, mainExecutableExists: false),
              facts.bundleIdentifier == UpdateInstallPlanner.expectedBundleIdentifier,
              let executableName = facts.executableName,
              UpdateInstallPlanner.isValidExecutableName(executableName) else {
            return false
        }
        return true
    }

    static func isValidTeamIdentifier(_ value: String) -> Bool {
        guard value.count == 10 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (48...57).contains(scalar.value) || (65...90).contains(scalar.value)
        }
    }

    static func parseDeveloperIDTeamIdentifier(fromCodesignOutput output: String) -> String? {
        var isAdHoc = false
        var hasDeveloperIDAuthority = false
        var hasAppleRootAuthority = false
        var teamIdentifier: String?

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line == "Signature=adhoc" || (line.hasPrefix("CodeDirectory ") && line.contains("(adhoc)")) {
                isAdHoc = true
            } else if line.hasPrefix("Authority=Developer ID Application:") {
                hasDeveloperIDAuthority = true
            } else if line == "Authority=Apple Root CA" {
                hasAppleRootAuthority = true
            } else if line.hasPrefix("TeamIdentifier=") {
                teamIdentifier = String(line.dropFirst("TeamIdentifier=".count))
                    .trimmingCharacters(in: .whitespaces)
            }
        }

        guard !isAdHoc,
              hasDeveloperIDAuthority,
              hasAppleRootAuthority,
              let teamIdentifier,
              isValidTeamIdentifier(teamIdentifier) else {
            return nil
        }
        return teamIdentifier
    }

    static func developerIDTeamIdentifier(at bundleURL: URL) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["-dv", "--verbose=4", bundleURL.path]
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        do {
            try process.run()
        } catch {
            return nil
        }
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let combinedOutput = (String(data: stderrData, encoding: .utf8) ?? "")
            + "\n"
            + (String(data: stdoutData, encoding: .utf8) ?? "")
        return parseDeveloperIDTeamIdentifier(fromCodesignOutput: combinedOutput)
    }

    static func designatedRequirement(
        teamIdentifier: String,
        bundleIdentifier: String = UpdateInstallPlanner.expectedBundleIdentifier
    ) -> String? {
        guard isValidTeamIdentifier(teamIdentifier),
              !bundleIdentifier.isEmpty,
              !bundleIdentifier.contains("\""),
              !bundleIdentifier.contains("\\"),
              !bundleIdentifier.contains("\n"),
              !bundleIdentifier.contains("\r") else {
            return nil
        }
        return "anchor apple generic and identifier \"\(bundleIdentifier)\" and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
    }

    static func codesignVerifyArguments(
        for appURL: URL,
        policy: CodeSignaturePolicy,
        referenceBundleURL: URL = Bundle.main.bundleURL
    ) -> [String]? {
        switch policy {
        case .strictDeveloperID(let explicitTeamIdentifier):
            let resolvedTeamIdentifier = explicitTeamIdentifier ?? developerIDTeamIdentifier(at: referenceBundleURL)
            guard let teamIdentifier = resolvedTeamIdentifier,
                  let requirement = designatedRequirement(teamIdentifier: teamIdentifier) else {
                return nil
            }
            // `/usr/bin/codesign -R` treats its argument as a file path unless
            // prefixed with `=` for an inline requirement expression.
            return ["--verify", "--deep", "--strict", "-R", "=\(requirement)", appURL.path]
        #if DEBUG
        case .allowAdHocForTesting:
            return ["--verify", "--deep", "--strict", appURL.path]
        #endif
        }
    }

    static func helperCodesignVerifyArguments(
        for appURL: URL,
        policy: CodeSignaturePolicy,
        referenceBundleURL: URL = Bundle.main.bundleURL
    ) -> [String]? {
        let helperURL = appURL.appendingPathComponent(helperRelativePath)
        switch policy {
        case .strictDeveloperID(let explicitTeamIdentifier):
            let resolvedTeamIdentifier = explicitTeamIdentifier ?? developerIDTeamIdentifier(at: referenceBundleURL)
            guard let teamIdentifier = resolvedTeamIdentifier,
                  let requirement = designatedRequirement(
                      teamIdentifier: teamIdentifier,
                      bundleIdentifier: helperBundleIdentifier
                  ) else {
                return nil
            }
            return ["--verify", "--strict", "-R", "=\(requirement)", helperURL.path]
        #if DEBUG
        case .allowAdHocForTesting:
            return ["--verify", "--strict", helperURL.path]
        #endif
        }
    }

    static func hasValidPowerHelperBundle(at appURL: URL) -> Bool {
        (try? validatePowerHelperBundle(at: appURL)) != nil
    }

    static func validatePowerHelperBundle(at appURL: URL) throws {
        let fileManager = FileManager.default
        let resolvedApp = appURL.standardizedFileURL.resolvingSymlinksInPath()
        let appPrefix = resolvedApp.path.hasSuffix("/") ? resolvedApp.path : resolvedApp.path + "/"

        let helperURL = appURL.appendingPathComponent(helperRelativePath)
        let helperPlistURL = appURL.appendingPathComponent(helperPlistRelativePath)
        let resourceKeys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]

        guard let helperValues = try? helperURL.resourceValues(forKeys: resourceKeys),
              helperValues.isRegularFile == true,
              helperValues.isSymbolicLink == false,
              helperURL.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(appPrefix),
              fileManager.isExecutableFile(atPath: helperURL.path) else {
            throw UpdateFailure.installFailed("更新包缺少合盖运行特权助手。为保护您的 Mac，已停止更新。")
        }

        guard let plistValues = try? helperPlistURL.resourceValues(forKeys: resourceKeys),
              plistValues.isRegularFile == true,
              plistValues.isSymbolicLink == false,
              helperPlistURL.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(appPrefix),
              let plistData = try? Data(contentsOf: helperPlistURL),
              let facts = UpdateInstallPlanner.powerHelperPlistFacts(
                  plistData: plistData,
                  helperExecutableExists: true
              ) else {
            throw UpdateFailure.installFailed("更新包中的特权助手描述文件无效。为保护您的 Mac，已停止更新。")
        }

        try UpdateInstallPlanner.validatePowerHelperPlistFacts(facts)
    }

    static func passesCodesignVerify(
        at appURL: URL,
        policy: CodeSignaturePolicy = .strictDeveloperID(),
        referenceBundleURL: URL = Bundle.main.bundleURL
    ) -> Bool {
        guard hasValidPowerHelperBundle(at: appURL) else {
            return false
        }
        guard let arguments = codesignVerifyArguments(
            for: appURL,
            policy: policy,
            referenceBundleURL: referenceBundleURL
        ) else {
            return false
        }
        guard runCodesignVerification(arguments: arguments) else {
            return false
        }
        guard let helperArguments = helperCodesignVerifyArguments(
            for: appURL,
            policy: policy,
            referenceBundleURL: referenceBundleURL
        ) else {
            return false
        }
        return runCodesignVerification(arguments: helperArguments)
    }

    private static func runCodesignVerification(arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = arguments
        let logDirectory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DeckBar", isDirectory: true)
        try? FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        let logURL = logDirectory.appendingPathComponent("updater.log")
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }
        if let logHandle = try? FileHandle(forWritingTo: logURL) {
            try? logHandle.seekToEnd()
            process.standardOutput = logHandle
            process.standardError = logHandle
        } else {
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        }
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return false
        }
        return process.terminationStatus == 0
    }

    private func validateStagedApp(at appURL: URL) throws {
        let fileManager = FileManager.default
        let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard fileManager.fileExists(atPath: appURL.path),
              let infoPlistData = try? Data(contentsOf: infoPlistURL),
              let preliminaryFacts = UpdateInstallPlanner.bundleFacts(infoPlistData: infoPlistData, mainExecutableExists: false) else {
            throw UpdateFailure.installFailed("更新包信息文件损坏。为保护您的 Mac，已停止更新。")
        }

        let mainExecutableExists: Bool
        if let executableName = preliminaryFacts.executableName,
           UpdateInstallPlanner.isValidExecutableName(executableName) {
            let executablePath = appURL
                .appendingPathComponent("Contents/MacOS")
                .appendingPathComponent(executableName)
                .path
            mainExecutableExists = fileManager.isExecutableFile(atPath: executablePath)
        } else {
            mainExecutableExists = false
        }
        let facts = UpdateBundleFacts(
            bundleIdentifier: preliminaryFacts.bundleIdentifier,
            executableName: preliminaryFacts.executableName,
            mainExecutableExists: mainExecutableExists
        )
        try UpdateInstallPlanner.validateBundleFacts(facts)
        try Self.validatePowerHelperBundle(at: appURL)
    }

    private func sha256Hex(forFileAt fileURL: URL) throws -> String {
        do {
            let fileHandle = try FileHandle(forReadingFrom: fileURL)
            defer { try? fileHandle.close() }
            var hasher = SHA256()
            while true {
                let chunk = try fileHandle.read(upToCount: 1024 * 1024) ?? Data()
                if chunk.isEmpty { break }
                hasher.update(data: chunk)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        } catch {
            throw UpdateFailure.downloadFailed
        }
    }

    private func runCheckedCommand(
        executablePath: String,
        arguments: [String],
        timeout: TimeInterval,
        failure: UpdateFailure
    ) async throws {
        guard let result = try? await MacCommandRunner.run(
            executablePath: executablePath,
            arguments: arguments,
            timeout: .seconds(timeout)
        ), result.terminationStatus == 0 else {
            throw failure
        }
    }

    private func spawnReplacementHelper(
        scriptURL: URL,
        executable: URL,
        plan: UpdateInstallPlan,
        stagedInstallation: UpdateStagedInstallation
    ) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nohup")
        process.arguments = [
            "/bin/sh",
            scriptURL.path,
            String(plan.processID),
            plan.targetAppPath,
            plan.incomingAppPath,
            plan.backupAppPath,
            stagedInstallation.archiveURL.path,
            stagedInstallation.stagingDirectoryURL.path,
            executable.path
        ]
        #if DEBUG
        if signaturePolicy == .allowAdHocForTesting {
            var environment = ProcessInfo.processInfo.environment
            environment[Self.allowAdHocSwapEnvironmentKey] = "1"
            process.environment = environment
        }
        #endif
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw UpdateFailure.installFailed("无法启动后台安装程序。新版本尚未替换当前应用，请重试。")
        }
    }

    static func isInsideTemporaryDirectory(
        _ url: URL,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) -> Bool {
        let temporaryPath = temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let temporaryPathWithSlash = temporaryPath.hasSuffix("/") ? temporaryPath : temporaryPath + "/"
        let targetPath = url.standardizedFileURL.resolvingSymlinksInPath().path
        return targetPath.hasPrefix(temporaryPathWithSlash) && targetPath.count > temporaryPathWithSlash.count
    }

    func removeIfInsideTemporaryDirectory(
        _ url: URL,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) {
        guard Self.isInsideTemporaryDirectory(url, temporaryDirectory: temporaryDirectory) else { return }
        let resolvedTargetURL = url.standardizedFileURL.resolvingSymlinksInPath()
        try? FileManager.default.removeItem(at: resolvedTargetURL)
    }
}
#endif
