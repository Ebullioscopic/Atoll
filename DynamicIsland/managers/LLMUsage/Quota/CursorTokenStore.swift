import Foundation
import SQLite3

enum CursorTokenStore {
    enum Lookup: Equatable {
        case session(token: String, userId: String)
        /// Cursor is signed in, but no stored token works outside Cursor itself.
        case unusable
        case missing
    }

    // The Cursor CLI's Keychain item first, then the app's own database.
    static func lookup() -> Lookup {
        lookup(in: [
            { KeychainReader.genericPassword(service: "cursor-access-token") },
            { readTokenFromStateDB() }
        ])
    }

    /// Returns the first usable token. Sources are read lazily, so a later one is only
    /// touched when the earlier ones cannot be used. Recent Cursor versions store an opaque
    /// token in the app's database, which the usage endpoints reject with 401; only an
    /// unexpired JWT that names its user can be used here.
    static func lookup(in sources: [() -> String?], now: Date = Date()) -> Lookup {
        var foundToken = false
        for source in sources {
            guard let token = source(), !token.isEmpty else { continue }
            foundToken = true
            if let userId = userId(fromJWT: token, now: now) { return .session(token: token, userId: userId) }
        }
        return foundToken ? .unusable : .missing
    }

    /// The user id in the JWT's `sub`, or nil when the token is not a JWT or has expired.
    private static func userId(fromJWT jwt: String, now: Date) -> String? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload += "=" }
        guard let data = Data(base64Encoded: payload),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sub = json["sub"] as? String else { return nil }
        if let expiry = (json["exp"] as? NSNumber)?.doubleValue, expiry <= now.timeIntervalSince1970 { return nil }
        guard let userId = sub.split(separator: "|").last, !userId.isEmpty else { return nil }
        return String(userId)
    }

    private static func readTokenFromStateDB() -> String? {
        let path = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb").path
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else { return nil }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = "SELECT value FROM ItemTable WHERE key='cursorAuth/accessToken'"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: text)
    }
}
