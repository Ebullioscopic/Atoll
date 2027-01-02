/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import XCTest

@testable import Atoll

/// Extension holds that keep the open notch from closing on hover exit.
///
/// A hold that is never released keeps the notch open, so what matters most is
/// that every way a hold can end actually ends it, and that the notch is told to
/// re-check the cursor exactly once, when the last hold ends.
///
/// `ExtensionRPCServiceAutoCloseTests` below covers the RPC method's checks.
@MainActor
final class ExtensionNotchAutoCloseManagerTests: XCTestCase {
    private let connA = UUID()
    private let connB = UUID()

    private func hold(_ conn: UUID, _ bundle: String = "com.example.ext", _ experience: String = "tab") -> ExtensionNotchAutoCloseManager.Hold {
        .init(connectionID: conn, bundleIdentifier: bundle, experienceID: experience)
    }

    private func countEndNotifications(_ body: () -> Void) -> Int {
        var count = 0
        let token = NotificationCenter.default.addObserver(
            forName: .extensionNotchAutoCloseHoldsDidEnd, object: nil, queue: nil
        ) { _ in count += 1 }
        body()
        NotificationCenter.default.removeObserver(token)
        return count
    }

    func testHoldAndReleaseToggleSuppression() {
        let manager = ExtensionNotchAutoCloseManager()
        manager.setHold(true, hold(connA))
        XCTAssertTrue(manager.isSuppressingAutoClose)

        let ended = countEndNotifications { manager.setHold(false, hold(connA)) }
        XCTAssertFalse(manager.isSuppressingAutoClose)
        XCTAssertEqual(ended, 1)
    }

    func testRepeatedHoldNeedsOneRelease() {
        let manager = ExtensionNotchAutoCloseManager()
        manager.setHold(true, hold(connA))
        manager.setHold(true, hold(connA))
        manager.setHold(false, hold(connA))
        XCTAssertFalse(manager.isSuppressingAutoClose)
    }

    func testSuppressionLastsUntilEveryHoldIsReleased() {
        let manager = ExtensionNotchAutoCloseManager()
        manager.setHold(true, hold(connA))
        manager.setHold(true, hold(connB))

        let ended = countEndNotifications { manager.setHold(false, hold(connA)) }
        XCTAssertTrue(manager.isSuppressingAutoClose)
        XCTAssertEqual(ended, 0)
    }

    func testReleasingAHoldThatWasNeverTakenIsHarmless() {
        let manager = ExtensionNotchAutoCloseManager()
        let ended = countEndNotifications { manager.setHold(false, hold(connA)) }
        XCTAssertFalse(manager.isSuppressingAutoClose)
        XCTAssertEqual(ended, 0)
    }

    func testClosedConnectionReleasesOnlyItsHolds() {
        let manager = ExtensionNotchAutoCloseManager()
        manager.setHold(true, hold(connA))
        manager.releaseHolds(connectionID: connB)
        XCTAssertTrue(manager.isSuppressingAutoClose)

        manager.releaseHolds(connectionID: connA)
        XCTAssertFalse(manager.isSuppressingAutoClose)
    }

    func testDismissedExperienceReleasesOnlyItsHolds() {
        let manager = ExtensionNotchAutoCloseManager()
        manager.setHold(true, hold(connA, "com.example.ext", "tab"))
        manager.releaseHolds(bundleIdentifier: "com.example.ext", experienceID: "other")
        XCTAssertTrue(manager.isSuppressingAutoClose)
        manager.releaseHolds(bundleIdentifier: "com.example.other", experienceID: "tab")
        XCTAssertTrue(manager.isSuppressingAutoClose)

        manager.releaseHolds(bundleIdentifier: "com.example.ext", experienceID: "tab")
        XCTAssertFalse(manager.isSuppressingAutoClose)
    }

    func testDismissingAllExperiencesOfABundleReleasesItsHolds() {
        let manager = ExtensionNotchAutoCloseManager()
        manager.setHold(true, hold(connA, "com.example.ext", "tab"))
        manager.setHold(true, hold(connA, "com.example.ext", "second"))
        manager.setHold(true, hold(connB, "com.example.other", "tab"))

        manager.releaseHolds(bundleIdentifier: "com.example.ext")
        XCTAssertTrue(manager.isSuppressingAutoClose)
        manager.releaseHolds(bundleIdentifier: "com.example.other")
        XCTAssertFalse(manager.isSuppressingAutoClose)
    }

    func testSnapshotReleasesHoldsOfExperiencesThatAreGone() {
        let manager = ExtensionNotchAutoCloseManager()
        manager.setHold(true, hold(connA, "com.example.ext", "tab"))
        manager.setHold(true, hold(connB, "com.example.other", "tab"))

        manager.releaseHolds(keepingExperiences: [("com.example.other", "tab")])
        XCTAssertTrue(manager.isSuppressingAutoClose)
        manager.releaseHolds(keepingExperiences: [])
        XCTAssertFalse(manager.isSuppressingAutoClose)
    }

    func testForgottenHoldEndsByItself() {
        let manager = ExtensionNotchAutoCloseManager(maxHoldDuration: .milliseconds(50))
        let ended = expectation(forNotification: .extensionNotchAutoCloseHoldsDidEnd, object: nil)
        manager.setHold(true, hold(connA))
        XCTAssertTrue(manager.isSuppressingAutoClose)

        wait(for: [ended], timeout: 2)
        XCTAssertFalse(manager.isSuppressingAutoClose)
    }

    func testTakingAHoldAgainRestartsItsTimeout() async throws {
        let manager = ExtensionNotchAutoCloseManager(maxHoldDuration: .seconds(2))
        manager.setHold(true, hold(connA))
        try await Task.sleep(for: .milliseconds(1_200))
        manager.setHold(true, hold(connA))
        try await Task.sleep(for: .milliseconds(1_200))
        XCTAssertTrue(manager.isSuppressingAutoClose)
    }

    func testOpenNotchesAreTrackedPerViewModel() {
        let manager = ExtensionNotchAutoCloseManager()
        let first = NSObject(), second = NSObject()
        XCTAssertFalse(manager.isAnyNotchOpen)

        manager.notchDidOpen(first)
        manager.notchDidOpen(second)
        manager.notchDidClose(first)
        XCTAssertTrue(manager.isAnyNotchOpen)
        manager.notchDidClose(second)
        XCTAssertFalse(manager.isAnyNotchOpen)
    }

    func testClosingANotchThatWasNotOpenKeepsHolds() {
        let manager = ExtensionNotchAutoCloseManager()
        let open = NSObject(), closed = NSObject()
        manager.notchDidOpen(open)
        manager.setHold(true, hold(connA))

        XCTAssertEqual(countEndNotifications { manager.notchDidClose(closed) }, 0)
        XCTAssertTrue(manager.isSuppressingAutoClose)
    }

    func testClosingTheNotchClearsEveryHold() {
        let manager = ExtensionNotchAutoCloseManager()
        let notch = NSObject()
        manager.notchDidOpen(notch)
        manager.setHold(true, hold(connA))
        manager.setHold(true, hold(connB))

        let ended = countEndNotifications { manager.notchDidClose(notch) }
        XCTAssertFalse(manager.isSuppressingAutoClose)
        XCTAssertEqual(ended, 1)
        XCTAssertEqual(countEndNotifications { manager.notchDidClose(notch) }, 0)

        // The next session starts clean and reports its own end again.
        manager.setHold(true, hold(connA))
        XCTAssertEqual(countEndNotifications { manager.setHold(false, hold(connA)) }, 1)
    }
}

/// The checks of `atoll.setNotchAutoCloseSuppressed` that run before any hold is taken.
@MainActor
final class ExtensionRPCServiceAutoCloseTests: XCTestCase {
    private func call(_ params: [String: Any]) async throws -> [String: Any] {
        let request: [String: Any] = ["jsonrpc": "2.0", "method": "atoll.setNotchAutoCloseSuppressed", "params": params, "id": "1"]
        let decoded = try JSONDecoder().decode(RPCRequest.self, from: JSONSerialization.data(withJSONObject: request))
        let service = ExtensionRPCService(
            bundleIdentifier: "com.example.not-authorized",
            connectionID: UUID(),
            server: ExtensionRPCServer.shared
        )
        let response = await service.handleRequest(decoded)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: response) as? [String: Any])
    }

    private func errorCode(_ response: [String: Any]) -> Int? {
        (response["error"] as? [String: Any])?["code"] as? Int
    }

    func testMissingParamsAreRejected() async throws {
        let noExperience = try await call(["suppressed": true])
        XCTAssertEqual(errorCode(noExperience), RPCErrorCode.invalidParams)
        let noFlag = try await call(["experienceID": "tab"])
        XCTAssertEqual(errorCode(noFlag), RPCErrorCode.invalidParams)
    }

    func testUnauthorizedClientCannotTakeAHold() async throws {
        let response = try await call(["experienceID": "tab", "suppressed": true])
        XCTAssertEqual(errorCode(response), RPCErrorCode.unauthorized)
        XCTAssertFalse(ExtensionNotchAutoCloseManager.shared.isSuppressingAutoClose)
    }

    func testReleasingIsAlwaysAllowed() async throws {
        let response = try await call(["experienceID": "tab", "suppressed": false])
        XCTAssertNil(response["error"])
        XCTAssertEqual((response["result"] as? [String: Any])?["success"] as? Bool, true)
    }
}
