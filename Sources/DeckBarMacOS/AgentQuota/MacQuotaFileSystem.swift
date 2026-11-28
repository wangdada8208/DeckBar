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

    public func readFile(atPath path: String, maxBytes: Int) -> Data? {
        guard maxBytes > 0 else { return Data() }
        do {
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            return handle.readData(ofLength: maxBytes)
        } catch {
            return nil
        }
    }

    public func readTail(atPath path: String, maxBytes: Int) -> Data? {
        guard maxBytes > 0 else { return Data() }
        do {
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            let fileSize = try handle.seekToEnd()
            let byteCount = UInt64(maxBytes)
            let offset = fileSize > byteCount ? fileSize - byteCount : 0
            try handle.seek(toOffset: offset)
            return try handle.readToEnd()
        } catch {
            return nil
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
}
