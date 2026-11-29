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

final class LyricsMotionTests: XCTestCase {

    // MARK: Syllables

    func testSpaceAfterCJKIsKept() {
        let syllables = LyricSyllables.build(text: "你 and 我", words: nil, window: (0, 3))
        XCTAssertEqual(syllables.map(\.text).joined(), "你 and 我")
    }

    func testMissingWindowStartsAtTheLine() throws {
        let syllables = LyricSyllables.build(text: "last line", words: nil, window: nil, lineStart: 30)
        let first = try XCTUnwrap(syllables.first)
        XCTAssertEqual(first.start, 30, accuracy: 0.0001)
        XCTAssertGreaterThan(syllables.last?.end ?? 0, 30)
    }

    func testGivenWindowIsUsed() throws {
        let syllables = LyricSyllables.build(text: "a b", words: nil, window: (10, 12), lineStart: 99)
        XCTAssertEqual(try XCTUnwrap(syllables.first).start, 10, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(syllables.last).end, 12, accuracy: 0.0001)
    }

    // MARK: Clock

    func testSmallStepBackIsHeld() {
        let clock = LyricClock()
        XCTAssertEqual(clock.time(10, isPlaying: true), 10)
        XCTAssertEqual(clock.time(9.9, isPlaying: true), 10)
    }

    func testJumpBackBecomesTheNewBaseline() {
        let clock = LyricClock()
        _ = clock.time(10, isPlaying: true)
        XCTAssertEqual(clock.time(2, isPlaying: true), 2)
        XCTAssertEqual(clock.time(2.1, isPlaying: true), 2.1)
        // A small correction after the jump is held against the new baseline.
        XCTAssertEqual(clock.time(2.05, isPlaying: true), 2.1)
    }

    // MARK: Apple Music local lyrics

    func testLocalLyricsTrackMustMatchArtistAndAlbum() {
        let started = AppleMusicLocalLyrics.Track(title: "Home", artist: "A", album: "One")
        XCTAssertTrue(started.matches(.init(title: "home", artist: "a", album: "One ")))
        XCTAssertFalse(started.matches(.init(title: "Home", artist: "B", album: "One")))
        XCTAssertFalse(started.matches(.init(title: "Home", artist: "A", album: "Two")))
    }

    // MARK: Seek feedback

    @MainActor
    func testReportSampledBeforeASeekDoesNotPullPlaybackBack() {
        let manager = MusicManager(startsControllerSetup: false)
        defer { manager.destroy() }
        var state = PlaybackState(bundleIdentifier: "test.player", title: "Song", artist: "Artist",
                                  album: "Album", currentTime: 60, duration: 180, lastUpdated: Date())
        manager.updateFromPlaybackState(state)
        XCTAssertEqual(manager.elapsedTime, 60)

        let clickedAt = Date()
        manager.seek(to: 10)
        XCTAssertEqual(manager.elapsedTime, 10)

        // A read that started before the click lands afterwards.
        state.currentTime = 61
        state.lastUpdated = clickedAt.addingTimeInterval(-0.1)
        manager.updateFromPlaybackState(state)
        XCTAssertEqual(manager.elapsedTime, 10)

        // The player's report of the new position goes through.
        state.currentTime = 10.2
        state.lastUpdated = Date().addingTimeInterval(0.01)
        manager.updateFromPlaybackState(state)
        XCTAssertEqual(manager.elapsedTime, 10.2)
    }

    @MainActor
    func testDelayedArtworkDoesNotPullPlaybackBackAfterASeek() {
        let manager = MusicManager(startsControllerSetup: false)
        defer { manager.destroy() }
        let readAt = Date()
        var state = PlaybackState(bundleIdentifier: "com.apple.Music", title: "Song", artist: "Artist",
                                  album: "Album", currentTime: 60, duration: 180, lastUpdated: readAt)
        manager.updateFromPlaybackState(state)

        manager.seek(to: 10)

        // The catalog artwork lands, republishing the position read before
        // the seek alongside it.
        state.artwork = Data("catalog-artwork".utf8)
        manager.updateFromPlaybackState(state)
        XCTAssertEqual(manager.elapsedTime, 10)
    }
}
