import Foundation
import XCTest
@testable import DeckBarCore
@testable import DeckBarMacOS

final class MacAdapterTests: XCTestCase {
    func testFactoryCreatesFiveDefaultProvidersInStableOrder() {
        let fs = FakeQuotaFileSystem()
        let providers = MacAgentQuotaProviderFactory.makeDefaultProviders(
            fileSystem: fs,
            httpClient: MockQuotaHTTPClient(result: .failure(.unreachable))
        )
        XCTAssertEqual(providers.map(\.providerID), ["claude-code", "codex", "antigravity", "devin", "cursor"])
    }

    func testMacFileSystemReadsOnlyExistingFilePrefixAndTail() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("deckbar-v3-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let file = root.appendingPathComponent("nested/session.jsonl")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "0123456789abcdef".write(to: file, atomically: true, encoding: .utf8)

        let fs = MacQuotaFileSystem(homeDirectoryPath: root.path)
        XCTAssertTrue(fs.fileExists(atPath: file.path))
        XCTAssertEqual(fs.readFile(atPath: file.path, maxBytes: 4), Data("0123".utf8))
        XCTAssertEqual(fs.readTail(atPath: file.path, maxBytes: 4), Data("cdef".utf8))
        XCTAssertNotNil(fs.modificationDate(atPath: file.path))
    }

    func testMacFileSystemRecursivelyListsMatchingFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("deckbar-v3-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let nested = root.appendingPathComponent("a/b")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let jsonl = nested.appendingPathComponent("one.jsonl")
        let txt = nested.appendingPathComponent("two.txt")
        try "x".write(to: jsonl, atomically: true, encoding: .utf8)
        try "x".write(to: txt, atomically: true, encoding: .utf8)

        let fs = MacQuotaFileSystem(homeDirectoryPath: root.path)
        let files = fs.filesRecursively(inDirectoryAtPath: root.path, withExtension: "jsonl")
        XCTAssertEqual(files.map(canonicalPath), [canonicalPath(jsonl.path)])
    }

    private func canonicalPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    func testMissingFileReturnsNilRatherThanThrowing() {
        let fs = MacQuotaFileSystem(homeDirectoryPath: "/definitely/missing")
        XCTAssertNil(fs.readFile(atPath: "/definitely/missing/file.json", maxBytes: 100))
        XCTAssertNil(fs.readTail(atPath: "/definitely/missing/file.json", maxBytes: 100))
        XCTAssertFalse(fs.fileExists(atPath: "/definitely/missing/file.json"))
    }

    func testReadFileReturnsEmptyDataForZeroByteFileAndNilForMissingFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("deckbar-v3-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let emptyFile = root.appendingPathComponent("empty.jsonl")
        try Data().write(to: emptyFile)
        let missingFile = root.appendingPathComponent("missing.jsonl")

        let fs = MacQuotaFileSystem(homeDirectoryPath: root.path)
        XCTAssertTrue(fs.fileExists(atPath: emptyFile.path))
        XCTAssertEqual(fs.readFile(atPath: emptyFile.path, maxBytes: 100), Data())
        XCTAssertNil(fs.readFile(atPath: missingFile.path, maxBytes: 100))
    }

    func testMacFileSystemRecentFilesRecursivelyOrdersAndBoundsResults() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("deckbar-v3-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let dirA = root.appendingPathComponent("a")
        let dirB = root.appendingPathComponent("b")
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        let oldFile = dirA.appendingPathComponent("old.jsonl")
        let tieA = dirA.appendingPathComponent("tie-a.jsonl")
        let tieZ = dirB.appendingPathComponent("tie-z.jsonl")
        let newest = dirB.appendingPathComponent("newest.jsonl")
        let ignoredTxt = dirB.appendingPathComponent("ignored.txt")

        for file in [oldFile, tieA, tieZ, newest, ignoredTxt] {
            try "x".write(to: file, atomically: true, encoding: .utf8)
        }

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)
        let t3 = Date(timeIntervalSince1970: 1_700_000_300)

        try FileManager.default.setAttributes([.modificationDate: t0], ofItemAtPath: oldFile.path)
        try FileManager.default.setAttributes([.modificationDate: t1], ofItemAtPath: tieA.path)
        try FileManager.default.setAttributes([.modificationDate: t1], ofItemAtPath: tieZ.path)
        try FileManager.default.setAttributes([.modificationDate: t2], ofItemAtPath: newest.path)
        try FileManager.default.setAttributes([.modificationDate: t3], ofItemAtPath: ignoredTxt.path)

        let fs = MacQuotaFileSystem(homeDirectoryPath: root.path)

        let topThree = fs.recentFilesRecursively(inDirectoryAtPath: root.path, withExtension: "jsonl", limit: 3)
        XCTAssertEqual(
            topThree.map { canonicalPath($0.path) },
            [canonicalPath(newest.path), canonicalPath(tieZ.path), canonicalPath(tieA.path)]
        )
        XCTAssertEqual(topThree.map(\.modificationDate), [t2, t1, t1])

        let allJsonl = fs.recentFilesRecursively(inDirectoryAtPath: root.path, withExtension: "jsonl", limit: 10)
        XCTAssertEqual(
            allJsonl.map { canonicalPath($0.path) },
            [canonicalPath(newest.path), canonicalPath(tieZ.path), canonicalPath(tieA.path), canonicalPath(oldFile.path)]
        )

        let anyExtension = fs.recentFilesRecursively(inDirectoryAtPath: root.path, withExtension: nil, limit: 2)
        XCTAssertEqual(
            anyExtension.map { canonicalPath($0.path) },
            [canonicalPath(ignoredTxt.path), canonicalPath(newest.path)]
        )

        XCTAssertTrue(fs.recentFilesRecursively(inDirectoryAtPath: root.path, withExtension: "jsonl", limit: 0).isEmpty)
        XCTAssertTrue(fs.recentFilesRecursively(inDirectoryAtPath: root.path, withExtension: "jsonl", limit: -3).isEmpty)
    }

    func testMacFileSystemRecentFilesRecursivelyReturnsEmptyForMissingDirectory() {
        let fs = MacQuotaFileSystem(homeDirectoryPath: "/definitely/missing")
        let entries = fs.recentFilesRecursively(
            inDirectoryAtPath: "/definitely/missing/sessions",
            withExtension: "jsonl",
            limit: 6
        )
        XCTAssertTrue(entries.isEmpty)
    }
}
