import Foundation

// Synthetic tokens only: never reads the Keychain or Cursor's database.
@main
enum CursorTokenStoreTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func main() {
        let valid = jwt(#"{"sub":"auth0|user_1","exp":1800003600}"#)
        let expired = jwt(#"{"sub":"auth0|user_1","exp":1799999999}"#)
        let noSubject = jwt(#"{"exp":1800003600}"#)

        expect([valid], .session(token: valid, userId: "user_1"))
        expect([nil, valid], .session(token: valid, userId: "user_1"))
        expect(["opaque-token"], .unusable)
        expect([expired], .unusable)
        expect([noSubject], .unusable)
        expect([expired, valid], .session(token: valid, userId: "user_1"))
        expect([nil, nil], .missing)
        expect([""], .missing)

        var readSecondSource = false
        _ = CursorTokenStore.lookup(in: [{ valid }, { readSecondSource = true; return nil }], now: now)
        precondition(!readSecondSource, "A usable first source must not touch the next one")

        print("CursorTokenStore tests passed")
    }

    private static func expect(_ tokens: [String?], _ expected: CursorTokenStore.Lookup, line: UInt = #line) {
        let actual = CursorTokenStore.lookup(in: tokens.map { token in { token } }, now: now)
        precondition(actual == expected, "line \(line): expected \(expected), got \(actual)")
    }

    private static func jwt(_ payload: String) -> String {
        let body = Data(payload.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "e30.\(body).signature"
    }
}
