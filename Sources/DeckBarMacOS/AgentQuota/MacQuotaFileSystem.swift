import DeckBarCore
import Foundation

public struct MacQuotaFileSystem: QuotaFileSystem {
    public let homeDirectoryPath: String

    public init(homeDirectoryPath: String = FileManager.default.homeDirectoryForCurrentUser.path) {
        self.homeDirectoryPath = homeDirectoryPath
    }

    public func fileExists(atPath path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    public func directoryExists(atPath path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private func withHandle(atPath path: String, _ body: (FileHandle) throws -> Data?) -> Data? {
        do {
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            return try body(handle)
        } catch {
            return nil
        }
    }

    public func readFile(atPath path: String, maxBytes: Int) -> Data? {
        guard maxBytes > 0 else { return Data() }
        return withHandle(atPath: path) { $0.readData(ofLength: maxBytes) }
    }

    public func readTail(atPath path: String, maxBytes: Int) -> Data? {
        guard maxBytes > 0 else { return Data() }
        return withHandle(atPath: path) { handle in
            let fileSize = try handle.seekToEnd()
            try handle.seek(toOffset: fileSize > UInt64(maxBytes) ? fileSize - UInt64(maxBytes) : 0)
            return try handle.readToEnd()
        }
    }

    public func modificationDate(atPath path: String) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date
    }

    public func filesRecursively(inDirectoryAtPath path: String, withExtension pathExtension: String?) -> [String] {
        let root = URL(fileURLWithPath: path)
        guard
            let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsPackageDescendants]
            )
        else {
            return []
        }

        var files: [String] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey]),
                values.isRegularFile == true
            else {
                continue
            }
            if let pathExtension, !pathExtension.isEmpty, url.pathExtension != pathExtension {
                continue
            }
            files.append(url.path)
        }
        return files.sorted()
    }
}
