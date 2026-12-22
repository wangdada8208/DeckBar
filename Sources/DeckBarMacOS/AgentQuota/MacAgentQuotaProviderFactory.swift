import DeckBarCore
import Foundation

public enum MacAgentQuotaProviderFactory {
    public static func makeDefaultProviders(
        fileSystem: any QuotaFileSystem = MacQuotaFileSystem(),
        httpClient: any QuotaHTTPClient = MacQuotaHTTPClient()
    ) -> [any AgentQuotaProvider] {
        #if os(macOS)
        let cursorRoot = fileSystem.homeDirectoryPath + "/Library/Application Support/Cursor"
        let cursorDatabase = cursorRoot + "/User/globalStorage/state.vscdb"
        let cursorProvider = CursorQuotaProvider(
            fileSystem: fileSystem,
            httpClient: httpClient,
            rootDirectoryPath: cursorRoot,
            accessTokenProvider: {
                MacCursorCredentialReader.readAccessToken(databasePath: cursorDatabase)
            }
        )
        #else
        let cursorProvider = CursorQuotaProvider(fileSystem: fileSystem, httpClient: httpClient)
        #endif

        return [
            ClaudeCodeQuotaProvider(fileSystem: fileSystem, httpClient: httpClient),
            CodexQuotaProvider(fileSystem: fileSystem, httpClient: httpClient),
            AntigravityQuotaProvider(fileSystem: fileSystem, httpClient: httpClient),
            DevinQuotaProvider(fileSystem: fileSystem, httpClient: httpClient),
            cursorProvider
        ]
    }
}

#if os(macOS)
import SQLite3

public enum MacCursorCredentialReader {
    public static func readAccessToken(databasePath: String) -> String? {
        var database: OpaquePointer?
        let openStatus = sqlite3_open_v2(databasePath, &database, SQLITE_OPEN_READONLY, nil)
        guard openStatus == SQLITE_OK, let database else {
            if database != nil {
                sqlite3_close(database)
            }
            return nil
        }
        defer { sqlite3_close(database) }

        var statement: OpaquePointer?
        let sql = "SELECT value FROM ItemTable WHERE key = ?1 LIMIT 1"
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return nil
        }
        defer { sqlite3_finalize(statement) }

        let key = "cursorAuth/accessToken"
        return key.withCString { keyCString in
            guard sqlite3_bind_text(statement, 1, keyCString, -1, nil) == SQLITE_OK else {
                return nil
            }
            guard sqlite3_step(statement) == SQLITE_ROW,
                let valuePointer = sqlite3_column_text(statement, 0)
            else {
                return nil
            }
            let value = String(cString: valuePointer)
            return normalizeStoredToken(value)
        }
    }

    private static func normalizeStoredToken(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) {
            guard let rawObject = try? JSONSerialization.jsonObject(with: data),
                let object = rawObject as? [String: Any]
            else {
                return nil
            }
            for key in ["accessToken", "access_token", "token"] {
                if let token = object[key] as? String, !token.isEmpty {
                    return token
                }
            }
            return nil
        }
        return trimmed
    }
}
#endif
