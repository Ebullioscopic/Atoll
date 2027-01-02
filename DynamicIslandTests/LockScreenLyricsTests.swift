/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import Defaults
import XCTest
@testable import Atoll

final class LockScreenLyricsTests: XCTestCase {

    private func lines(_ timestamps: (TimeInterval, String)...) -> [LyricLine] {
        timestamps.map { LyricLine(timestamp: $0.0, text: $0.1) }
    }

    private let displays = [
        CGSize(width: 1280, height: 800), CGSize(width: 1470, height: 956),
        CGSize(width: 3440, height: 1440), CGSize(width: 1080, height: 1920)
    ]

    func testTheRowBeforeAShortBreakKeepsTheFocus() {
        // The line at 4 is blank for two seconds, too short to have a row.
        let rows = SyncedLyricsRows.rows(for: lines((1, "one"), (4, ""), (6, "two"), (9, "three")), duration: 20)
        XCTAssertEqual(rows.map(\.index), [0, 2, 3])
        XCTAssertEqual(LockScreenLyricsList.focus(in: rows, currentIndex: 0), 0)
        XCTAssertEqual(LockScreenLyricsList.focus(in: rows, currentIndex: 1), 0)
        XCTAssertEqual(LockScreenLyricsList.focus(in: rows, currentIndex: 2), 1)
        XCTAssertEqual(LockScreenLyricsList.focus(in: rows, currentIndex: 3), 2)
    }

    func testBeforeTheFirstLineTheFirstRowHasTheFocus() {
        let short = SyncedLyricsRows.rows(for: lines((2, "one"), (4, "two")), duration: 20)
        XCTAssertEqual(LockScreenLyricsList.focus(in: short, currentIndex: -1), 0)
        // An intro long enough to have a row of its own.
        let long = SyncedLyricsRows.rows(for: lines((12, "one"), (14, "two")), duration: 20)
        XCTAssertEqual(long.first?.index, -1)
        XCTAssertEqual(LockScreenLyricsList.focus(in: long, currentIndex: -1), 0)
    }

    func testEveryRowInSightIsBuilt() {
        for size in displays {
            let layout = LockScreenLyricsLayout(size: size)
            // Every line on one row and a break after each, which is when the
            // most rows fit.
            let line = NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: layout.fontSize, weight: .bold))
            let heights = (0..<120).map { $0.isMultiple(of: 2) ? line : layout.fontSize * 0.7 }
            for focus in [0, 60, 61, 119] {
                let tops = LyricsFocusLayout.tops(
                    heights: heights, focus: focus, anchor: LockScreenLyricsList.anchor, height: layout.lyricsHeight, spacing: layout.rowSpacing
                )
                let inSight = tops.indices.filter { tops[$0] + heights[$0] > 0 && tops[$0] < layout.lyricsHeight }
                let shown = LockScreenLyricsList.shown(focus: focus, count: 120, layout: layout)
                XCTAssertTrue(inSight.allSatisfy(shown.contains), "\(size), focus \(focus): \(inSight) in sight, \(shown) built")
                XCTAssertLessThan(shown.count, 40, "\(size)")
            }
        }
    }

    func testTheRowsBuiltStayWithinTheSong() {
        let layout = LockScreenLyricsLayout(size: CGSize(width: 1470, height: 956))
        XCTAssertEqual(LockScreenLyricsList.shown(focus: 2, count: 4, layout: layout), 0..<4)
        XCTAssertEqual(LockScreenLyricsList.shown(focus: 7, count: 4, layout: layout), 0..<4)
        XCTAssertTrue(LockScreenLyricsList.shown(focus: 0, count: 0, layout: layout).isEmpty)
    }

    func testTheRowInFocusKeepsItsPlace() {
        // Rows of one line and of two, in a column 600 high.
        let tops = LyricsFocusLayout.tops(heights: [40, 80, 40, 40], focus: 2, anchor: 0.42, height: 600, spacing: 30)
        XCTAssertEqual(tops[2], (600 - 40) * 0.42, accuracy: 0.001)
        XCTAssertEqual(tops[1], tops[2] - 30 - 80, accuracy: 0.001)
        XCTAssertEqual(tops[0], tops[1] - 30 - 40, accuracy: 0.001)
        XCTAssertEqual(tops[3], tops[2] + 40 + 30, accuracy: 0.001)
        // A taller row above the focus moves the rows above it, not the focus.
        let taller = LyricsFocusLayout.tops(heights: [40, 120, 40, 40], focus: 2, anchor: 0.42, height: 600, spacing: 30)
        XCTAssertEqual(taller[2], tops[2], accuracy: 0.001)
        XCTAssertEqual(taller[3], tops[3], accuracy: 0.001)
        // A focus past the end falls on the last row.
        XCTAssertEqual(LyricsFocusLayout.tops(heights: [40, 40], focus: 9, anchor: 0.42, height: 600, spacing: 30)[1], 560 * 0.42, accuracy: 0.001)
        XCTAssertTrue(LyricsFocusLayout.tops(heights: [], focus: 0, anchor: 0.42, height: 600, spacing: 30).isEmpty)
    }

    func testOnlyLinesToComeAreOutOfFocus() {
        XCTAssertEqual(LockScreenLyricsList.blur(distance: -3), 0)
        XCTAssertEqual(LockScreenLyricsList.blur(distance: 0), 0)
        XCTAssertGreaterThan(LockScreenLyricsList.blur(distance: 3), LockScreenLyricsList.blur(distance: 1))
        XCTAssertEqual(LockScreenLyricsList.blur(distance: 50), LockScreenLyricsList.blur(distance: 20))
    }

    func testEverythingFitsOnTheDisplay() {
        for size in displays {
            let layout = LockScreenLyricsLayout(size: size)
            XCTAssertLessThan(layout.artworkSide + layout.spacing + layout.lyricsWidth, size.width * 0.8, "\(size)")
            XCTAssertLessThan(layout.artworkSide * 1.7, size.height, "\(size)")
            XCTAssertLessThan(layout.lyricsHeight, size.height, "\(size)")
        }
    }

    func testABrightCoverIsDarkenedMoreThanADarkOne() {
        let white = ArtworkAuraLayerView.shade(forLuminance: 1)
        XCTAssertLessThan(1 - white, 0.25)
        XCTAssertLessThan(ArtworkAuraLayerView.shade(forLuminance: 0.05), ArtworkAuraLayerView.shade(forLuminance: 0.4))
    }

    func testTimes() {
        XCTAssertEqual(LockScreenLyricsView.time(0), "0:00")
        XCTAssertEqual(LockScreenLyricsView.time(212.3), "3:32")
        XCTAssertEqual(LockScreenLyricsView.time(3725), "1:02:05")
        XCTAssertEqual(LockScreenLyricsView.time(-1), "0:00")
    }

    func testOffUntilTurnedOn() {
        XCTAssertFalse(Defaults.Keys.lockScreenFullscreenLyrics.defaultValue)
    }
}
