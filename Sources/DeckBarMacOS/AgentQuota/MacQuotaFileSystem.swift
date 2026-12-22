import Foundation
import DeckBarCore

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
        return withHandle(atPath: path) { try $0.read(upToCount: maxBytes) ?? Data() }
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
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsPackageDescendants]
        ) else {
            return []
        }

        var files: [String] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true else {
                continue
            }
            if let pathExtension, !pathExtension.isEmpty, url.pathExtension != pathExtension {
                continue
            }
            files.append(url.path)
        }
        return files.sorted()
    }

    public func recentFilesRecursively(
        inDirectoryAtPath path: String,
        withExtension pathExtension: String?,
        limit: Int
    ) -> [QuotaFileEntry] {
        guard limit > 0 else { return [] }
        let root = URL(fileURLWithPath: path)
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants]
        ) else {
            return []
        }

        var top: [QuotaFileEntry] = []
        top.reserveCapacity(min(limit, 64))

        for case let url as URL in enumerator {
            if let pathExtension, !pathExtension.isEmpty, url.pathExtension != pathExtension {
                continue
            }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  values.isRegularFile == true else {
                continue
            }

            let entry = QuotaFileEntry(path: url.path, modificationDate: values.contentModificationDate)
            if top.count == limit, !Self.isOrderedBefore(entry, top[limit - 1]) {
                continue
            }
            var insertIndex = top.count
            while insertIndex > 0, Self.isOrderedBefore(entry, top[insertIndex - 1]) {
                insertIndex -= 1
            }
            top.insert(entry, at: insertIndex)
            if top.count > limit {
                top.removeLast()
            }
        }
        return top
    }

    private static func isOrderedBefore(_ lhs: QuotaFileEntry, _ rhs: QuotaFileEntry) -> Bool {
        let leftDate = lhs.modificationDate ?? .distantPast
        let rightDate = rhs.modificationDate ?? .distantPast
        return leftDate != rightDate ? leftDate > rightDate : lhs.path > rhs.path
    }
}
