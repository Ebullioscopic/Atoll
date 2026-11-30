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

final class LRCParserTests: XCTestCase {

    func testReadsMinutesSecondsAndHundredths() {
        let lines = LRCParser.parse("[01:23.45]Hello")

        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines.first?.timestamp ?? 0, 83.45, accuracy: 0.0001)
    }

    func testFractionIsScaledByHowManyDigitsAreWritten() {
        // ".5" is five tenths, not five hundredths.
        XCTAssertEqual(LRCParser.parse("[00:10.5]a").first?.timestamp ?? 0, 10.5, accuracy: 0.0001)
        XCTAssertEqual(LRCParser.parse("[00:10.50]a").first?.timestamp ?? 0, 10.5, accuracy: 0.0001)
        XCTAssertEqual(LRCParser.parse("[00:10.500]a").first?.timestamp ?? 0, 10.5, accuracy: 0.0001)
    }

    func testMillisecondTimestampsAreNotDropped() {
        // Three-digit fractions are common and used to fail the whole match,
        // which silently discarded every line in the file.
        let lines = LRCParser.parse("[01:23.456]Hello")

        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines.first?.timestamp ?? 0, 83.456, accuracy: 0.0001)
        XCTAssertEqual(lines.first?.text, "Hello")
    }

    func testALineWithSeveralTimestampsIsEmittedAtEachOfThem() {
        // A repeated chorus is written once with one tag per repetition.
        let lines = LRCParser.parse("[00:12.00][00:45.30][01:30.00]Chorus")

        XCTAssertEqual(lines.map(\.text), ["Chorus", "Chorus", "Chorus"])
        XCTAssertEqual(lines.map(\.timestamp), [12.0, 45.3, 90.0])
    }

    func testTrailingTimestampsAreNotLeftInTheText() {
        let lines = LRCParser.parse("[00:12.00][00:45.30]Chorus")

        XCTAssertEqual(Set(lines.map(\.text)), ["Chorus"])
    }

    func testOffsetTagShiftsEveryLine() {
        // A positive offset means the lyrics should show earlier.
        let lines = LRCParser.parse("[offset:+500]\n[00:10.00]a\n[00:20.00]b")

        XCTAssertEqual(lines.map(\.timestamp), [9.5, 19.5])
    }

    func testNegativeOffsetDelaysEveryLine() {
        let lines = LRCParser.parse("[offset:-250]\n[00:10.00]a")

        XCTAssertEqual(lines.first?.timestamp ?? 0, 10.25, accuracy: 0.0001)
    }

    func testOffsetNeverPushesALineBeforeTheStartOfTheTrack() {
        let lines = LRCParser.parse("[offset:+5000]\n[00:01.00]a")

        XCTAssertEqual(lines.first?.timestamp, 0)
    }

    func testMetadataIsIgnored() {
        let lines = LRCParser.parse("[ar:Artist]\n[ti:Title]\n[00:20.00]real")

        XCTAssertEqual(lines.map(\.text), ["real"])
    }

    func testATimestampWithNoTextIsKeptAsAGapMarker() {
        // LRC marks where singing stops with a bare timestamp, and that is what
        // delimits an instrumental break -- dropping it loses the gap entirely.
        let lines = LRCParser.parse("[00:10.00]sung\n[00:12.00]\n[00:30.00]sung again")

        XCTAssertEqual(lines.map(\.timestamp), [10, 12, 30])
        XCTAssertEqual(lines.map(\.text), ["sung", "", "sung again"])
    }

    func testLinesComeBackInTimeOrder() {
        let lines = LRCParser.parse("[00:30.00]c\n[00:10.00]a\n[00:20.00]b")

        XCTAssertEqual(lines.map(\.text), ["a", "b", "c"])
    }

    func testEnhancedLRCWordTagsBecomeTimedWords() throws {
        let lines = LRCParser.parse("[00:12.00]<00:12.00>Fly <00:12.80>me <00:13.20>to<00:14.00>")

        let line = try XCTUnwrap(lines.first)
        XCTAssertEqual(line.text, "Fly me to")
        let words = try XCTUnwrap(line.words)
        XCTAssertEqual(words.map(\.text), ["Fly ", "me ", "to"])
        XCTAssertEqual(words[1].start, 12.8, accuracy: 0.0001)
        XCTAssertEqual(words[2].end, 14.0, accuracy: 0.0001)
    }

    func testOpenLastWordEndsAtTheNextLine() throws {
        let lines = LRCParser.parse("[00:12.00]<00:12.00>Fly <00:12.80>me\n[00:15.00]next")

        let words = try XCTUnwrap(lines.first?.words)
        XCTAssertEqual(words.last?.end ?? 0, 15.0, accuracy: 0.0001)
        XCTAssertNil(lines.last?.words)
    }

    func testTextBeforeTheFirstWordTagIsKept() throws {
        let lines = LRCParser.parse("[00:10.00]Hello <00:11.00>world<00:12.00>")

        let line = try XCTUnwrap(lines.first)
        XCTAssertEqual(line.text, "Hello world")
        let words = try XCTUnwrap(line.words)
        XCTAssertEqual(words.map(\.text), ["Hello ", "world"])
        XCTAssertEqual(words[0].start, 10, accuracy: 0.0001)
        XCTAssertEqual(words[0].end, 11, accuracy: 0.0001)
    }

    func testRepeatedLineTagsMoveTheWordTimings() throws {
        let lines = LRCParser.parse("[00:10.00][00:20.00]<00:10.00>Hi<00:11.00>")

        XCTAssertEqual(lines.count, 2)
        let second = try XCTUnwrap(lines.last?.words?.first)
        XCTAssertEqual(second.start, 20, accuracy: 0.0001)
        XCTAssertEqual(second.end, 21, accuracy: 0.0001)
        XCTAssertEqual(lines.first?.words?.first?.start ?? 0, 10, accuracy: 0.0001)
    }

    func testASpaceTimedOnItsOwnStillSeparatesWords() throws {
        let lines = LRCParser.parse("[00:10.00]<00:10.00>Hello<00:11.00> <00:12.00>world<00:13.00>")
        XCTAssertEqual(lines.first?.text, "Hello world")
    }

    func testRepeatSpacingIsMeasuredBeforeTheOffsetClamp() throws {
        // +5 s offset pulls the first occurrence below zero; the repeat must
        // still sit 10 s after where the first was written.
        let lines = LRCParser.parse("[offset:+5000]\n[00:01.00][00:11.00]<00:01.00>Hi<00:02.00>")

        let second = try XCTUnwrap(lines.last?.words?.first)
        XCTAssertEqual(second.start, 6, accuracy: 0.0001)
        XCTAssertEqual(second.end, 7, accuracy: 0.0001)
    }

    func testATagWithNoWordAfterItIsStillStripped() throws {
        let lines = LRCParser.parse("[00:10.00]Hello<00:12.00>\n[00:15.00]next")

        let line = try XCTUnwrap(lines.first)
        XCTAssertEqual(line.text, "Hello")
        XCTAssertNil(line.words, "No tag is followed by text, so no word is timed")
        XCTAssertTrue(line.isTimed)
    }

    func testALineOfTagsAloneShowsNoTags() throws {
        let lines = LRCParser.parse("[00:10.00]<00:10.00> <00:12.00>\n[00:15.00]next")

        let line = try XCTUnwrap(lines.first)
        XCTAssertEqual(line.text, "")
        XCTAssertNil(line.words)
        XCTAssertEqual(lines.map(\.text), ["", "next"])
    }

    func testASpaceTimedBeforeAnyWordStaysInTheText() throws {
        let line = try XCTUnwrap(LRCParser.parse("[00:10.00]Hi<00:10.50> <00:11.00>there<00:12.00>").first)

        XCTAssertEqual(line.text, "Hi there")
        XCTAssertEqual(line.words?.map(\.text).joined(), "Hi there")
    }
}
