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

final class NotchSizingTests: XCTestCase {
    private let base = CGSize(width: 640, height: 200)

    func testBaselineHeaderLeavesHomeHeightUnchanged() {
        let size = headerAdjustedNotchSize(
            from: base,
            isHomeTabActive: true,
            closedNotchHeight: openNotchHeaderBaselineHeight,
            isMinimalistic: false
        )
        XCTAssertEqual(size, base)
    }

    func testTallerHeaderGrowsHomeByTheDifference() {
        let size = headerAdjustedNotchSize(
            from: base,
            isHomeTabActive: true,
            closedNotchHeight: openNotchHeaderBaselineHeight + 9,
            isMinimalistic: false
        )
        XCTAssertEqual(size, CGSize(width: 640, height: 209))
    }

    func testShorterHeaderDoesNotShrinkHome() {
        let size = headerAdjustedNotchSize(
            from: base,
            isHomeTabActive: true,
            closedNotchHeight: 24,
            isMinimalistic: false
        )
        XCTAssertEqual(size, base)
    }

    func testOtherTabsAndMinimalisticAreNotAdjusted() {
        XCTAssertEqual(
            headerAdjustedNotchSize(from: base, isHomeTabActive: false, closedNotchHeight: 44, isMinimalistic: false),
            base
        )
        XCTAssertEqual(
            headerAdjustedNotchSize(from: base, isHomeTabActive: true, closedNotchHeight: 44, isMinimalistic: true),
            base
        )
    }

    private func timerTabHeight(active: Bool = false, presets: Bool, count: Int = 3, ruler: Bool = false) -> CGFloat {
        TimerTabLayout.tabHeight(
            baseHeight: base.height,
            closedNotchHeight: 32,
            isTimerActive: active,
            showsPresets: presets,
            presetCount: count,
            usesRuler: ruler
        )
    }

    func testTimerTabWithoutPresetsKeepsTheStandardHeight() {
        XCTAssertEqual(timerTabHeight(presets: false), base.height)
    }

    func testTimerTabGrowsOnlyAsFarAsItsPresetsNeed() {
        // Header 32 + chrome 36 + three 48pt rows; it used to ask for 250.
        XCTAssertEqual(timerTabHeight(presets: true, count: 3), 212)
        // One preset still leaves room for the stacked composer beside it.
        XCTAssertEqual(timerTabHeight(presets: true, count: 1), 32 + 36 + TimerTabLayout.stackedComposerHeight)
        XCTAssertEqual(timerTabHeight(presets: false, ruler: true), 32 + 36 + TimerTabLayout.stackedComposerHeight)
    }

    func testTimerTabCapsThePresetListAndDropsItWhileATimerRuns() {
        XCTAssertEqual(timerTabHeight(presets: true, count: 12), 32 + 36 + 3.5 * 48)
        XCTAssertEqual(timerTabHeight(active: true, presets: true, count: 12), base.height)
    }
}

final class NotchTopBleedTests: XCTestCase {
    // Exact geometry reported in Ebullioscopic/Atoll#1022 (AppKit coordinates, +Y up).
    private let builtIn = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    private let upper4K = CGRect(x: -96, y: 1117, width: 1920, height: 1080)
    private let baseWindowSize = CGSize(width: 690, height: 219)

    func testSingleDisplayKeepsFullBleed() {
        let bleed = notchTopScreenBleed(for: builtIn, windowWidth: baseWindowSize.width, otherScreenFrames: [])
        XCTAssertEqual(bleed, notchTopScreenBleedAmount)
    }

    func testUpperDisplayDirectlyAboveClearsLowerBleedAndEliminatesOverlap() {
        let lowerBleed = notchTopScreenBleed(
            for: builtIn,
            windowWidth: baseWindowSize.width,
            otherScreenFrames: [upper4K]
        )
        let upperBleed = notchTopScreenBleed(
            for: upper4K,
            windowWidth: baseWindowSize.width,
            otherScreenFrames: [builtIn]
        )
        XCTAssertEqual(lowerBleed, 0)
        XCTAssertEqual(upperBleed, notchTopScreenBleedAmount)

        let windowSize = CGSize(width: baseWindowSize.width, height: baseWindowSize.height + lowerBleed)
        let lowerFrame = notchWindowFrame(on: builtIn, size: windowSize, topBleed: lowerBleed)
        XCTAssertEqual(lowerFrame, CGRect(x: 519, y: 898, width: 690, height: 219))
        XCTAssertEqual(lowerFrame.maxY, builtIn.maxY)
        XCTAssertTrue(lowerFrame.intersection(upper4K).isEmpty)
    }

    func testSideBySideDisplaysKeepFullBleed() {
        let leftTall = CGRect(x: -1920, y: 0, width: 1920, height: 1440)
        let rightTall = CGRect(x: 1728, y: 0, width: 1920, height: 1440)
        XCTAssertEqual(
            notchTopScreenBleed(for: builtIn, windowWidth: baseWindowSize.width, otherScreenFrames: [leftTall, rightTall]),
            notchTopScreenBleedAmount
        )
    }

    func testDisplayBelowKeepsFullBleed() {
        let below = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        XCTAssertEqual(
            notchTopScreenBleed(for: builtIn, windowWidth: baseWindowSize.width, otherScreenFrames: [below]),
            notchTopScreenBleedAmount
        )
    }

    func testPartiallyOverlappingUpperDisplayClearsBleed() {
        // Window spans x = [519, 1209].
        let leftOverlap = CGRect(x: -480, y: 1117, width: 1000, height: 1080) // maxX = 520
        let rightOverlap = CGRect(x: 1208, y: 1117, width: 1000, height: 1080) // minX = 1208
        let leftTouchOnly = CGRect(x: -481, y: 1117, width: 1000, height: 1080) // maxX = 519
        let rightTouchOnly = CGRect(x: 1209, y: 1117, width: 1000, height: 1080) // minX = 1209

        XCTAssertEqual(
            notchTopScreenBleed(for: builtIn, windowWidth: baseWindowSize.width, otherScreenFrames: [leftOverlap]),
            0
        )
        XCTAssertEqual(
            notchTopScreenBleed(for: builtIn, windowWidth: baseWindowSize.width, otherScreenFrames: [rightOverlap]),
            0
        )
        XCTAssertEqual(
            notchTopScreenBleed(for: builtIn, windowWidth: baseWindowSize.width, otherScreenFrames: [leftTouchOnly]),
            notchTopScreenBleedAmount
        )
        XCTAssertEqual(
            notchTopScreenBleed(for: builtIn, windowWidth: baseWindowSize.width, otherScreenFrames: [rightTouchOnly]),
            notchTopScreenBleedAmount
        )
    }

    func testDiagonallyOffsetUpperDisplayUsesWindowSpanAndFallsBackWhenWidthUnset() {
        let farCorner = CGRect(x: 1600, y: 1117, width: 1920, height: 1080)
        // Narrower notch window [519, 1209] clears the diagonally offset display.
        XCTAssertEqual(
            notchTopScreenBleed(for: builtIn, windowWidth: baseWindowSize.width, otherScreenFrames: [farCorner]),
            notchTopScreenBleedAmount
        )
        // Degenerate / unset widths fall back to the full display width [0, 1728].
        XCTAssertEqual(
            notchTopScreenBleed(for: builtIn, windowWidth: nil, otherScreenFrames: [farCorner]),
            0
        )
        XCTAssertEqual(
            notchTopScreenBleed(for: builtIn, windowWidth: 0, otherScreenFrames: [farCorner]),
            0
        )
    }

    func testMirroredDisplaysKeepFullBleed() {
        XCTAssertEqual(
            notchTopScreenBleed(for: builtIn, windowWidth: baseWindowSize.width, otherScreenFrames: [builtIn]),
            notchTopScreenBleedAmount
        )
    }

    func testVerticalGapAndNegativeCoordinatesAndReconfiguration() {
        // 1pt gap still intersects the 4pt strip; 4pt gap only touches its edge.
        let onePointGap = CGRect(x: -96, y: 1118, width: 1920, height: 1080)
        let fourPointGap = CGRect(x: -96, y: 1121, width: 1920, height: 1080)
        XCTAssertEqual(
            notchTopScreenBleed(for: builtIn, windowWidth: baseWindowSize.width, otherScreenFrames: [onePointGap]),
            0
        )
        XCTAssertEqual(
            notchTopScreenBleed(for: builtIn, windowWidth: baseWindowSize.width, otherScreenFrames: [fourPointGap]),
            notchTopScreenBleedAmount
        )

        // Upper display set as primary (y = 0) with MacBook below it (y = -1117).
        let negativeBuiltIn = CGRect(x: 0, y: -1117, width: 1728, height: 1117)
        let primaryUpper = CGRect(x: -96, y: 0, width: 1920, height: 1080)
        XCTAssertEqual(
            notchTopScreenBleed(for: negativeBuiltIn, windowWidth: baseWindowSize.width, otherScreenFrames: [primaryUpper]),
            0
        )

        // Dynamic reconfiguration: above -> side-by-side -> back above.
        let sideBySide = CGRect(x: 1728, y: 0, width: 1920, height: 1080)
        XCTAssertEqual(notchTopScreenBleed(for: builtIn, windowWidth: baseWindowSize.width, otherScreenFrames: [upper4K]), 0)
        XCTAssertEqual(notchTopScreenBleed(for: builtIn, windowWidth: baseWindowSize.width, otherScreenFrames: [sideBySide]), notchTopScreenBleedAmount)
        XCTAssertEqual(notchTopScreenBleed(for: builtIn, windowWidth: baseWindowSize.width, otherScreenFrames: [upper4K]), 0)
    }
}
