/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import AppKit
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

/// Only Atoll's own sizing may resize the notch window. A hosting view that is the
/// window's content view resizes it too, which crashed a closing notch (#977).
@MainActor
final class NotchWindowHostingTests: XCTestCase {
    func testHostingViewFillsTheWindowWithoutBeingItsContentView() {
        let window = DynamicIslandWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 222),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        let hostingView = NSView()

        window.embed(hostingView)

        XCTAssertFalse(window.contentView === hostingView)
        XCTAssertTrue(hostingView.window === window)
        XCTAssertEqual(hostingView.frame, NSRect(x: 0, y: 0, width: 640, height: 222))

        window.setFrame(NSRect(x: 0, y: 0, width: 460, height: 180), display: false)
        XCTAssertEqual(hostingView.frame, NSRect(x: 0, y: 0, width: 460, height: 180))
    }
}
