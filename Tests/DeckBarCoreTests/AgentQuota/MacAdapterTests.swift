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
}
