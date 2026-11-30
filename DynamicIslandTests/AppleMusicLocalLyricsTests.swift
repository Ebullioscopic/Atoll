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

    private func reply(_ fields: [String], duration: Double? = nil) -> NSAppleEventDescriptor {
        let list = NSAppleEventDescriptor.list()
        for (index, field) in fields.enumerated() {
            list.insert(NSAppleEventDescriptor(string: field), at: index + 1)
        }
        if let duration {
            var value = duration
            let real = NSAppleEventDescriptor(descriptorType: typeIEEE64BitFloatingPoint, bytes: &value, length: MemoryLayout<Double>.size)!
            list.insert(real, at: fields.count + 1)
        }
        return list
    }

    private let timedTrack = AppleMusicLocalLyrics.Track(title: "Fly Me", artist: "Frank", album: "It Might as Well Be Swing", duration: 148)
    private let fields = ["Fly Me", "Frank", "It Might as Well Be Swing", "[00:12.00]Fly me"]

    func testTheScriptChecksMusicIsRunningItself() async {
        var script = ""
        _ = await AppleMusicLocalLyrics.fetch(
            expecting: track,
            isMusicRunning: { true },
            runScript: { source in
                script = source
                return nil
            }
        )
        let check = script.range(of: "if application \"Music\" is running then")
        let tell = script.range(of: "tell application \"Music\"")
        XCTAssertNotNil(check, "The script must not reach Music without checking it is still running")
        XCTAssertLessThan(try XCTUnwrap(check).lowerBound, try XCTUnwrap(tell).lowerBound)
    }

    func testTheScriptReadsEveryFieldFromOneTrack() async {
        var script = ""
        _ = await AppleMusicLocalLyrics.fetch(
            expecting: track,
            isMusicRunning: { true },
            runScript: { source in
                script = source
                return nil
            }
        )
        // Reading `current track` once per field would let a track change
        // between reads mix two tracks into one reply.
        XCTAssertTrue(script.contains("set t to current track"))
        XCTAssertTrue(script.contains("{name of t, artist of t, album of t, lyrics of t, duration of t}"))
        XCTAssertFalse(script.contains("name of current track"))
        XCTAssertTrue(script.contains("if persistent ID of current track is not trackID then return"))
    }

    func testSameRecordingWithinToleranceAnswers() async throws {
        let resolution = await AppleMusicLocalLyrics.fetch(
            expecting: timedTrack,
            isMusicRunning: { true },
            runScript: { _ in self.reply(self.fields, duration: 147.6) }
        )
        XCTAssertEqual(try XCTUnwrap(resolution).availability, .timed)
    }

    func testAnotherRecordingWithTheSameTagsDoesNotAnswer() async {
        let resolution = await AppleMusicLocalLyrics.fetch(
            expecting: timedTrack,
            isMusicRunning: { true },
            runScript: { _ in self.reply(self.fields, duration: 214) }
        )
        XCTAssertNil(resolution, "A different recording's lyrics would be cached under this one's key")
    }

    func testUnknownLengthOnEitherSideStillMatches() {
        let noLength = AppleMusicLocalLyrics.Track(title: "Fly Me", artist: "Frank", album: "It Might as Well Be Swing")
        XCTAssertTrue(noLength.matches(timedTrack))
        XCTAssertTrue(timedTrack.matches(noLength))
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
