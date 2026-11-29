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

final class AppleMusicLocalLyricsTests: XCTestCase {

    func testEmptyLyricsAreNone() {
        XCTAssertNil(AppleMusicLocalLyrics.resolution(from: "  \n "))
    }

    func testLRCStoredOnTheTrackIsTimed() throws {
        let resolution = try XCTUnwrap(AppleMusicLocalLyrics.resolution(from: "[00:12.00]Fly me\n[00:15.00]to the moon"))
        XCTAssertEqual(resolution.availability, .timed)
        XCTAssertEqual(resolution.lines.map(\.text), ["Fly me", "to the moon"])
    }

    func testPlainLyricsStoredOnTheTrackAreUntimed() throws {
        let resolution = try XCTUnwrap(AppleMusicLocalLyrics.resolution(from: "Fly me\nto the moon"))
        XCTAssertEqual(resolution.availability, .untimed)
        XCTAssertEqual(resolution.lines.count, 2)
    }
}
