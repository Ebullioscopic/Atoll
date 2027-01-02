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
import Defaults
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

    func testExtensionTabUserHeightLimitNarrowsTallRequests() {
        // A 600pt user limit on a 1000pt screen (976pt available) wins for a
        // taller request, leaves shorter requests alone, and never drops below base.
        XCTAssertEqual(extensionTabClampedPreferredHeight(760, baseHeight: base.height, screenHeight: 1000, topInset: 6, userMaxHeight: 600), 600)
        XCTAssertEqual(extensionTabClampedPreferredHeight(530, baseHeight: base.height, screenHeight: 1000, topInset: 6, userMaxHeight: 600), 530)
        XCTAssertEqual(extensionTabClampedPreferredHeight(200, baseHeight: base.height, screenHeight: 1000, topInset: 6, userMaxHeight: 600), 200)
    }

    func testExtensionTabUserHeightLimitNeverBeatsTheScreenCeiling() {
        // 1000 - 18pt shadow - 6pt top inset = 976, even when the user allows 1400.
        XCTAssertEqual(extensionTabClampedPreferredHeight(1400, baseHeight: base.height, screenHeight: 1000, topInset: 6, userMaxHeight: 1400), 976)
        XCTAssertEqual(extensionTabClampedPreferredHeight(1200, baseHeight: base.height, screenHeight: 1000, topInset: 6, userMaxHeight: 760), 760)
    }

    func testExtensionTabUserHeightLimitBoundaries() {
        // A limit below the base still returns the base height.
        XCTAssertEqual(extensionTabClampedPreferredHeight(760, baseHeight: base.height, screenHeight: 1000, topInset: 6, userMaxHeight: 100), base.height)
        // nil leaves the screen ceiling in charge, same as omitting the limit.
        XCTAssertEqual(extensionTabClampedPreferredHeight(1200, baseHeight: base.height, screenHeight: 1000, topInset: 6, userMaxHeight: nil), 976)
        XCTAssertEqual(extensionTabClampedPreferredHeight(760, baseHeight: base.height, screenHeight: 1000, topInset: 6), 760)
    }

    func testExtensionTabHeightLimitDefaultsToOffAt760() {
        XCTAssertFalse(Defaults.Keys.extensionTabHeightLimitEnabled.defaultValue)
        XCTAssertEqual(Defaults.Keys.extensionTabHeightLimit.defaultValue, 760)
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

    func testExtensionTabPositiveFiniteHeightsPassKitAndHostValidation() {
        for height in [100, 420, 460, 600, 900, 2000] as [CGFloat] {
            let descriptor = extensionDescriptor(preferredHeight: height)
            XCTAssertTrue(descriptor.isValid, "kit should accept positive finite height \(height)")
            XCTAssertNoThrow(try ExtensionDescriptorValidator.validate(descriptor))
            XCTAssertEqual(descriptor.tab?.preferredHeight, height)
        }
    }

    func testExtensionTabRejectsInvalidHeightsAndOtherFields() {
        for height in [0, -1, CGFloat.infinity, CGFloat.nan] as [CGFloat] {
            let descriptor = extensionDescriptor(preferredHeight: height)
            XCTAssertFalse(descriptor.isValid, "kit should reject height \(height)")
            XCTAssertThrowsError(try ExtensionDescriptorValidator.validate(descriptor))
        }
        XCTAssertThrowsError(try ExtensionDescriptorValidator.validate(
            extensionDescriptor(preferredHeight: 600, title: "")
        ))
        XCTAssertThrowsError(try ExtensionDescriptorValidator.validate(
            extensionDescriptor(preferredHeight: 600, footnote: String(repeating: "x", count: 141))
        ))
    }
}

final class ForkUpdateChannelTests: XCTestCase {
    private let forkFeed = "https://raw.githubusercontent.com/iuin8/Atoll/update-channel/Updates/appcast.xml"

    func testForkIsTheOnlyAvailableChannelAndDefault() {
        XCTAssertEqual(UpdateChannel.availableChannels, [.fork])
        XCTAssertEqual(UpdateChannel.buildChannel, .fork)
        XCTAssertEqual(Defaults.Keys.updateChannel.defaultValue, .fork)
    }

    func testEveryChannelValueResolvesToTheForkOwnedFeed() {
        XCTAssertEqual(UpdateChannel.fork.feedURL.absoluteString, forkFeed)
        for channel in UpdateChannel.allCases {
            XCTAssertEqual(channel.feedURL.absoluteString, forkFeed, "legacy saved channel \(channel) must not reach upstream")
            XCTAssertFalse(channel.feedURL.absoluteString.contains("Ebullioscopic"), "upstream feed leaked for \(channel)")
        }
    }
}
