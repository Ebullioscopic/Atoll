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
import AtollExtensionKit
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

    func testExtensionTabHasItsOwnTallerHeightCeiling() {
        // 420 is no longer the host's ceiling: 600 and 900 fit on a 1000pt
        // safe screen (1000 - 18pt shadow - 6pt top inset = 976pt).
        XCTAssertEqual(extensionTabClampedPreferredHeight(320, baseHeight: base.height, screenHeight: 1000, topInset: 6), 320)
        XCTAssertEqual(extensionTabClampedPreferredHeight(420, baseHeight: base.height, screenHeight: 1000, topInset: 6), 420)
        XCTAssertEqual(extensionTabClampedPreferredHeight(600, baseHeight: base.height, screenHeight: 1000, topInset: 6), 600)
        XCTAssertEqual(extensionTabClampedPreferredHeight(900, baseHeight: base.height, screenHeight: 1000, topInset: 6), 900)
        XCTAssertEqual(extensionTabClampedPreferredHeight(100, baseHeight: base.height, screenHeight: 1000, topInset: 6), base.height)
    }

    func testExtensionTabHeightClampsOnlyToTheScreen() {
        // 1000 - 18pt shadow - 6pt top inset = 976.
        XCTAssertEqual(extensionTabClampedPreferredHeight(1200, baseHeight: base.height, screenHeight: 1000, topInset: 6), 976)
        // 400 - 18pt shadow - 6pt top inset = 376.
        XCTAssertEqual(extensionTabClampedPreferredHeight(420, baseHeight: base.height, screenHeight: 400, topInset: 6), 376)
        // A screen too short for even the base keeps the base as its floor.
        XCTAssertEqual(extensionTabClampedPreferredHeight(420, baseHeight: base.height, screenHeight: 180, topInset: 6), base.height)
    }

    private func extensionDescriptor(
        preferredHeight: CGFloat?,
        title: String = "A股",
        footnote: String? = nil
    ) -> AtollNotchExperienceDescriptor {
        AtollNotchExperienceDescriptor(
            id: "test.extension",
            bundleIdentifier: "com.example.atoll-test",
            tab: .init(title: title, preferredHeight: preferredHeight, footnote: footnote)
        )
    }

    func testExtensionTabTallerThanKitLimitPassesHostValidation() {
        for height in [420, 460, 600, 900] as [CGFloat] {
            let descriptor = extensionDescriptor(preferredHeight: height)
            XCTAssertNoThrow(try ExtensionDescriptorValidator.validate(descriptor))
            XCTAssertEqual(descriptor.tab?.preferredHeight, height)
        }
        let tall = extensionDescriptor(preferredHeight: 600)
        XCTAssertFalse(tall.isValid, "the kit itself still rejects >420; the host policy accepts it")
        XCTAssertNoThrow(try ExtensionDescriptorValidator.validate(tall))
    }

    func testExtensionTabTallerThanKitLimitStillRejectsInvalidFields() {
        XCTAssertThrowsError(try ExtensionDescriptorValidator.validate(
            extensionDescriptor(preferredHeight: 600, title: "")
        ))
        XCTAssertThrowsError(try ExtensionDescriptorValidator.validate(
            extensionDescriptor(preferredHeight: 600, footnote: String(repeating: "x", count: 141))
        ))
        XCTAssertThrowsError(try ExtensionDescriptorValidator.validate(
            extensionDescriptor(preferredHeight: 100)
        ))
        XCTAssertThrowsError(try ExtensionDescriptorValidator.validate(
            extensionDescriptor(preferredHeight: .infinity)
        ))
        XCTAssertThrowsError(try ExtensionDescriptorValidator.validate(
            extensionDescriptor(preferredHeight: .nan)
        ))
    }
}
