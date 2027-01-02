/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import XCTest
@testable import Atoll

/// "Remember last tab" keeps the last tab only while the notch has been
/// closed for less than the chosen time; "Never" keeps it for good.
final class RememberedTabTimeoutTests: XCTestCase {

    private let closedAt = Date(timeIntervalSinceReferenceDate: 1_000)

    private func hasExpired(after elapsed: TimeInterval, timeout: TimeInterval) -> Bool {
        RememberedTabTimeout.hasExpired(
            closedAt: closedAt, now: closedAt.addingTimeInterval(elapsed), timeout: timeout)
    }

    func testNeverKeepsTheLastTab() {
        XCTAssertFalse(hasExpired(after: 86_400, timeout: RememberedTabTimeout.never))
    }

    func testKeepsTheLastTabBeforeTheTimeout() {
        XCTAssertFalse(hasExpired(after: 1.9, timeout: 2))
    }

    func testExpiresOnceTheTimeoutIsReached() {
        XCTAssertTrue(hasExpired(after: 2, timeout: 2))
        XCTAssertTrue(hasExpired(after: 600, timeout: 2))
    }

    func testNothingExpiresBeforeTheFirstClose() {
        XCTAssertFalse(RememberedTabTimeout.hasExpired(closedAt: nil, now: closedAt, timeout: 2))
    }

    func testClockSetBackDoesNotExpire() {
        XCTAssertFalse(hasExpired(after: -30, timeout: 2))
    }

    func testNegativeTimeoutIsTreatedAsNever() {
        XCTAssertFalse(hasExpired(after: 600, timeout: -1))
    }

    func testPresetsAreRealTimeoutsInAscendingOrder() {
        XCTAssertFalse(RememberedTabTimeout.presets.isEmpty)
        XCTAssertTrue(RememberedTabTimeout.presets.allSatisfy { $0 > RememberedTabTimeout.never })
        XCTAssertEqual(RememberedTabTimeout.presets, RememberedTabTimeout.presets.sorted())
    }
}
