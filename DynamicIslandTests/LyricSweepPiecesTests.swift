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

final class LyricSweepPiecesTests: XCTestCase {

    private func word(_ text: String, _ start: TimeInterval, _ end: TimeInterval) -> LyricWord {
        LyricWord(text: text, start: start, end: end)
    }

    // MARK: Fallback

    func testWithoutWordsTheEstimateIsUsed() {
        let text = "Fly me to the moon"
        XCTAssertNil(LyricSweepPieces.timed(words: nil, window: (10, 20)))
        XCTAssertNil(LyricSweepPieces.timed(words: [], window: (10, 20)))
        XCTAssertEqual(LyricSweepPieces.pieces(text: text, words: nil, window: (10, 20)),
                       LyricSweepPieces.estimated(text: text))
    }

    func testWithoutAWindowTheEstimateIsUsed() {
        let words = [word("Hi", 1, 2)]
        XCTAssertNil(LyricSweepPieces.timed(words: words, window: nil))
        XCTAssertEqual(LyricSweepPieces.pieces(text: "Hi", words: words, window: nil),
                       LyricSweepPieces.estimated(text: "Hi"))
    }

    func testEstimateWeighsWordsByLengthAsBefore() {
        let pieces = LyricSweepPieces.estimated(text: "ab  c")
        XCTAssertEqual(pieces.map(\.text), ["ab", "c"])
        XCTAssertEqual(pieces.map(\.spaceAfter), [true, false])
        // (2 + 1) / ((2 + 1) + (1 + 1))
        XCTAssertEqual(pieces[0].end, 0.6, accuracy: 0.0001)
        XCTAssertEqual(pieces[1].start, 0.6, accuracy: 0.0001)
        XCTAssertEqual(pieces[1].progress(at: 0.8), 0.5, accuracy: 0.0001)
    }

    // MARK: Latin

    func testLatinWordsKeepOneSpaceAndTheirTimings() throws {
        // As LRCParser and YRCParser serve them: trailing spaces on the words.
        let pieces = try XCTUnwrap(LyricSweepPieces.timed(
            words: [word("Fly ", 10, 11), word("me ", 11, 12), word("to", 12, 14)],
            window: (10, 20)
        ))
        XCTAssertEqual(pieces.map(\.text), ["Fly", "me", "to"])
        XCTAssertEqual(pieces.map(\.spaceAfter), [true, true, false])
        assertFractions(pieces.map(\.start), [0, 0.1, 0.2], accuracy: 0.0001)
        assertFractions(pieces.map(\.end), [0.1, 0.2, 0.4], accuracy: 0.0001)

        XCTAssertEqual(pieces[0].progress(at: 0.15), 1)
        XCTAssertEqual(pieces[1].progress(at: 0.15), 0.5, accuracy: 0.0001)
        XCTAssertEqual(pieces[2].progress(at: 0.15), 0)
    }

    func testSyllablesOfOneLatinWordStayOnePiece() throws {
        let pieces = try XCTUnwrap(LyricSweepPieces.timed(
            words: [word("beau", 0, 1), word("ti", 1, 2), word("ful ", 2, 3), word("day", 3, 4)],
            window: (0, 4)
        ))
        XCTAssertEqual(pieces.map(\.text), ["beautiful", "day"])
        XCTAssertEqual(pieces[0].segments.count, 3)
        // All of "beau" and half of "ti": 5 of 9 characters.
        XCTAssertEqual(pieces[0].progress(at: 1.5 / 4), 5.0 / 9.0, accuracy: 0.0001)
    }

    func testTextBeforeTheFirstTagIsSharedOutOverItsWords() throws {
        // Enhanced LRC: "Hello there " is one timed run before the first tag.
        let pieces = try XCTUnwrap(LyricSweepPieces.timed(
            words: [word("Hello there ", 0, 2), word("world", 2, 3)],
            window: (0, 4)
        ))
        XCTAssertEqual(pieces.map(\.text), ["Hello", "there", "world"])
        XCTAssertEqual(pieces.map(\.spaceAfter), [true, true, false])
        XCTAssertEqual(pieces[0].end, 0.25, accuracy: 0.0001)
        XCTAssertEqual(pieces[1].start, 0.25, accuracy: 0.0001)
        XCTAssertEqual(pieces[1].end, 0.5, accuracy: 0.0001)
    }

    func testSpacesOnEitherSideOrOnTheirOwnAreNotDoubled() throws {
        let pieces = try XCTUnwrap(LyricSweepPieces.timed(
            words: [word(" Hello", 0, 1), word(" ", 1, 1.5), word(" world ", 1.5, 2)],
            window: (0, 2)
        ))
        XCTAssertEqual(pieces.map(\.text), ["Hello", "world"])
        XCTAssertEqual(pieces.map(\.spaceAfter), [true, false])
    }

    // MARK: CJK

    func testCJKSyllablesAreSeparatePiecesWithNoSpace() throws {
        let pieces = try XCTUnwrap(LyricSweepPieces.timed(
            words: [word("我", 0, 1), word("爱", 1, 2), word("你", 2, 3)],
            window: (0, 4)
        ))
        XCTAssertEqual(pieces.map(\.text), ["我", "爱", "你"])
        XCTAssertEqual(pieces.map(\.spaceAfter), [false, false, false])
        assertFractions(pieces.map(\.end), [0.25, 0.5, 0.75], accuracy: 0.0001)
    }

    func testCJKPunctuationStaysOnTheSyllableBeforeIt() throws {
        let pieces = try XCTUnwrap(LyricSweepPieces.timed(
            words: [word("你", 0, 1), word("好", 1, 2), word("，", 2, 2.2), word("再", 2.2, 3)],
            window: (0, 4)
        ))
        XCTAssertEqual(pieces.map(\.text), ["你", "好，", "再"])
    }

    func testSpacedCJKKeepsItsSpaces() throws {
        let pieces = try XCTUnwrap(LyricSweepPieces.timed(
            words: [word("사", 0, 1), word("랑 ", 1, 2), word("해", 2, 3)],
            window: (0, 3)
        ))
        XCTAssertEqual(pieces.map(\.text), ["사", "랑", "해"])
        XCTAssertEqual(pieces.map(\.spaceAfter), [false, true, false])
    }

    // MARK: Gaps, clamping, order

    func testAGapBetweenWordsHolds() throws {
        let pieces = try XCTUnwrap(LyricSweepPieces.timed(
            words: [word("a ", 10, 11), word("b", 15, 16)],
            window: (10, 20)
        ))
        // At 13 s: "a" is done and "b" has not started -- nothing moves.
        for progress in [0.11, 0.3, 0.49] {
            XCTAssertEqual(pieces[0].progress(at: progress), 1)
            XCTAssertEqual(pieces[1].progress(at: progress), 0)
        }
        XCTAssertEqual(pieces[1].progress(at: 0.55), 0.5, accuracy: 0.0001)
    }

    func testTimingsAreClampedToTheWindowAndMonotonic() throws {
        let pieces = try XCTUnwrap(LyricSweepPieces.timed(
            // Starts before the line, ends after it, and one starts too early.
            words: [word("early ", 5, 12), word("late ", 11, 30), word("out", 9, 40)],
            window: (10, 20)
        ))
        XCTAssertEqual(pieces[0].start, 0)
        XCTAssertEqual(pieces[0].end, 0.2, accuracy: 0.0001)
        XCTAssertEqual(pieces[1].start, 0.2, accuracy: 0.0001)
        XCTAssertEqual(pieces[1].end, 1)
        XCTAssertEqual(pieces[2].start, 1)
        XCTAssertEqual(pieces[2].end, 1)
        for (earlier, later) in zip(pieces, pieces.dropFirst()) {
            XCTAssertLessThanOrEqual(earlier.end, later.start)
        }
    }

    // MARK: Lines and single-Text surfaces

    func testLineLookupUsesTheSweepWindowAndChecksTheText() throws {
        let lines = [
            LyricLine(timestamp: 10, text: "Fly me", words: [word("Fly ", 10, 11), word("me", 11, 12)]),
            LyricLine(timestamp: 20, text: "plain"),
        ]
        let pieces = try XCTUnwrap(LyricSweepPieces.timed(lineAt: 0, in: lines, duration: 60))
        XCTAssertEqual(pieces.last?.end ?? 0, 0.2, accuracy: 0.0001)
        XCTAssertNil(LyricSweepPieces.timed(lineAt: 1, in: lines, duration: 60))
        XCTAssertNil(LyricSweepPieces.timed(lineAt: 5, in: lines, duration: 60))
        XCTAssertNotNil(LyricSweepPieces.timed(lineAt: 0, in: lines, duration: 60, showing: " Fly me "))
        XCTAssertNil(LyricSweepPieces.timed(lineAt: 0, in: lines, duration: 60, showing: "Something else"))
    }

    func testRowsCarryPiecesOnlyForWordTimedLines() {
        let lines = [
            LyricLine(timestamp: 10, text: "Fly me", words: [word("Fly ", 10, 11), word("me", 11, 12)]),
            LyricLine(timestamp: 20, text: "plain"),
        ]
        let pieces = SyncedLyricsRows.timedPieces(for: lines, duration: 60)
        XCTAssertEqual(Array(pieces.keys), [0])
    }

    func testCharacterProgressFollowsTheWords() throws {
        let pieces = try XCTUnwrap(LyricSweepPieces.timed(
            words: [word("ab ", 0, 1), word("cd", 3, 4)],
            window: (0, 4)
        ))
        // "ab" + space + "cd" = 5 characters. Holding in the gap at 3 of 5.
        XCTAssertEqual(LyricSweepPieces.characterProgress(pieces, at: 0.5), 3.0 / 5.0, accuracy: 0.0001)
        XCTAssertEqual(LyricSweepPieces.characterProgress(pieces, at: 0.7), 3.0 / 5.0, accuracy: 0.0001)
        XCTAssertEqual(LyricSweepPieces.characterProgress(pieces, at: 1), 1)
        XCTAssertEqual(LyricSweepPieces.characterProgress(nil, at: 0.42), 0.42)
    }

    // MARK: CJK runs inside one timed word

    func testALongUntaggedKanaPrefixSplitsIntoCharacters() throws {
        // Enhanced LRC: "あいうえお" is untimed text before the first tag, so
        // it arrives as one timed run. It must still wrap and sweep per kana.
        let pieces = try XCTUnwrap(LyricSweepPieces.timed(
            words: [word("あいうえお", 0, 5), word("か", 5, 6)],
            window: (0, 10)
        ))
        XCTAssertEqual(pieces.map(\.text), ["あ", "い", "う", "え", "お", "か"])
        XCTAssertEqual(pieces.map(\.spaceAfter), Array(repeating: false, count: 6))
        assertFractions(pieces.map(\.start), [0, 0.1, 0.2, 0.3, 0.4, 0.5], accuracy: 0.0001)
        assertFractions(pieces.map(\.end), [0.1, 0.2, 0.3, 0.4, 0.5, 0.6], accuracy: 0.0001)
    }

    func testAMultiCharacterYRCWordSplitsIntoCharacters() throws {
        let pieces = try XCTUnwrap(LyricSweepPieces.timed(
            words: [word("我爱你", 0, 3)],
            window: (0, 3)
        ))
        XCTAssertEqual(pieces.map(\.text), ["我", "爱", "你"])
        assertFractions(pieces.map(\.end), [1.0 / 3, 2.0 / 3, 1], accuracy: 0.0001)
    }

    func testMixedScriptsSplitAtTheSwitchWithNoSpace() throws {
        let pieces = try XCTUnwrap(LyricSweepPieces.timed(
            words: [word("日本語word", 0, 7)],
            window: (0, 7)
        ))
        XCTAssertEqual(pieces.map(\.text), ["日", "本", "語", "word"])
        XCTAssertEqual(pieces.map(\.spaceAfter), [false, false, false, false])
        // "word" keeps its four characters' share of the word's time.
        XCTAssertEqual(pieces[3].start, 3.0 / 7, accuracy: 0.0001)
        XCTAssertEqual(pieces[3].end, 1, accuracy: 0.0001)
        XCTAssertEqual(pieces[3].segments.count, 1)
    }

    func testPunctuationStaysOnThePieceBeforeIt() throws {
        let pieces = try XCTUnwrap(LyricSweepPieces.timed(
            words: [word("你好，世界！", 0, 6), word("Hi, there!", 6, 8)],
            window: (0, 8)
        ))
        XCTAssertEqual(pieces.map(\.text), ["你", "好，", "世", "界！", "Hi,", "there!"])
        XCTAssertEqual(pieces.map(\.spaceAfter), [false, false, false, false, true, false])
    }

    func testPunctuationDoesNotHideASwitchOfScript() throws {
        let pieces = try XCTUnwrap(LyricSweepPieces.timed(
            words: [word("你,hello ", 0, 6), word("hi,你", 6, 10)],
            window: (0, 10)
        ))
        XCTAssertEqual(pieces.map(\.text), ["你,", "hello", "hi,", "你"])
        XCTAssertEqual(pieces.map(\.spaceAfter), [false, true, false, false])
    }

    func testPunctuationKeepsOrdinaryRunsTogether() throws {
        let pieces = try XCTUnwrap(LyricSweepPieces.timed(
            words: [word("hello,world", 0, 2), word("你,好", 2, 4)],
            window: (0, 4)
        ))
        // Latin stays one piece across the comma; CJK still splits after it.
        XCTAssertEqual(pieces.map(\.text), ["hello,world", "你,", "好"])
    }

    // MARK: Measured edge for single-Text lines

    func testTheEdgeLandsOnTheMeasuredGlyphs() throws {
        let text = "iiii WWWW"
        let pieces = try XCTUnwrap(LyricSweepPieces.timed(
            words: [word("iiii ", 0, 1), word("WWWW", 2, 3)],
            window: (0, 4)
        ))
        let track = try XCTUnwrap(LyricSweepTrack(pieces: pieces, text: text, fontSize: 14, weight: .semibold))
        let glyphs = try XCTUnwrap(LyricSweepTrack.glyphs(of: text, fontSize: 14, weight: .semibold))
        XCTAssertEqual(glyphs.count, 8)

        // "iiii" sung, holding in the gap: the edge rests at the end of the
        // fourth "i" -- far short of the 5/9 a character count would give.
        let afterFirstWord = track.edge(at: 0.375)
        XCTAssertEqual(afterFirstWord, glyphs[3].end, accuracy: 0.0001)
        XCTAssertLessThan(afterFirstWord, 0.3)
        XCTAssertGreaterThan(LyricSweepPieces.characterProgress(pieces, at: 0.375), 0.5)

        // Halfway through "WWWW": halfway across the measured "WW|WW".
        XCTAssertEqual(track.edge(at: 0.625), glyphs[5].end, accuracy: 0.0001)
        XCTAssertEqual(track.edge(at: 0), 0)
        XCTAssertEqual(track.edge(at: 1), 1)
    }

    func testTheEdgeFallsBackWithoutAMatchingTrack() throws {
        let pieces = try XCTUnwrap(LyricSweepPieces.timed(words: [word("ab ", 0, 1), word("cd", 3, 4)], window: (0, 4)))
        // The text on screen is not the timed words: no track, counted instead.
        XCTAssertNil(LyricSweepTrack(pieces: pieces, text: "something else", fontSize: 14, weight: .semibold))
        XCTAssertEqual(LyricSweepTrack.progress(nil, pieces: pieces, at: 0.5), 3.0 / 5.0, accuracy: 0.0001)
        // No word timing at all: plain line progress.
        XCTAssertNil(LyricSweepTrack(pieces: nil, text: "ab cd", fontSize: 14, weight: .semibold))
        XCTAssertEqual(LyricSweepTrack.progress(nil, pieces: nil, at: 0.42), 0.42)
    }

    func testMeasurementIsCachedPerTextAndFace() throws {
        let first = try XCTUnwrap(LyricSweepTrack.glyphs(of: "Fly me", fontSize: 10, weight: .medium))
        XCTAssertEqual(LyricSweepTrack.glyphs(of: "Fly me", fontSize: 10, weight: .medium), first)
        // One span per non-space character, as fractions of the whole line.
        XCTAssertEqual(first.count, 5)
        XCTAssertEqual(first.first?.start ?? -1, 0, accuracy: 0.0001)
        XCTAssertEqual(first.last?.end ?? 0, 1, accuracy: 0.0001)
        for (earlier, later) in zip(first, first.dropFirst()) {
            XCTAssertLessThanOrEqual(earlier.end, later.start + 0.0001)
        }
    }
}

private func assertFractions(_ lhs: [Double], _ rhs: [Double], accuracy: Double,
                            file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(lhs.count, rhs.count, file: file, line: line)
    for (a, b) in zip(lhs, rhs) {
        XCTAssertEqual(a, b, accuracy: accuracy, file: file, line: line)
    }
}
