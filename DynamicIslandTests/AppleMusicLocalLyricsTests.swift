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

    private let track = AppleMusicLocalLyrics.Track(title: "Fly Me", artist: "Frank", album: "It Might as Well Be Swing")

    private func reply(_ fields: [String]) -> NSAppleEventDescriptor {
        let list = NSAppleEventDescriptor.list()
        for (index, field) in fields.enumerated() {
            list.insert(NSAppleEventDescriptor(string: field), at: index + 1)
        }
        return list
    }

    func testNoScriptRunsWhenMusicIsNotRunning() async {
        var scriptRan = false
        let resolution = await AppleMusicLocalLyrics.fetch(
            expecting: track,
            isMusicRunning: { false },
            runScript: { _ in
                scriptRan = true
                return self.reply(["Fly Me", "Frank", "It Might as Well Be Swing", "[00:12.00]Fly me"])
            }
        )
        XCTAssertNil(resolution)
        XCTAssertFalse(scriptRan, "Running the script would relaunch Music after the user quit it")
    }

    func testRunningMusicAnswersForTheSameTrack() async throws {
        let resolution = await AppleMusicLocalLyrics.fetch(
            expecting: track,
            isMusicRunning: { true },
            runScript: { _ in self.reply(["fly me ", "FRANK", "It Might as Well Be Swing", "[00:12.00]Fly me"]) }
        )
        XCTAssertEqual(try XCTUnwrap(resolution).availability, .timed)
    }

    func testAnotherTrackDoesNotAnswer() async {
        let resolution = await AppleMusicLocalLyrics.fetch(
            expecting: track,
            isMusicRunning: { true },
            runScript: { _ in self.reply(["Other Song", "Frank", "It Might as Well Be Swing", "[00:12.00]Other"]) }
        )
        XCTAssertNil(resolution)
    }
}
