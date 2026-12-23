/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import AppKit
import Defaults
import Foundation
import SwiftUI

/// The size the open notch's content wants for a given tab.
///
/// Three places need this number and used to work it out separately: the
/// SwiftUI content frame in ``ContentView``, the `NSWindow` in
/// ``AppDelegate``, and ``DynamicIslandViewModel/notchSize``, which
/// ``NotchTimerView`` and the calendar measure their own content against.
///
/// They agreed only for as long as every tab wanted the same height. Each tab
/// that asked for its own was taught to them one at a time, and the ones that
/// were missed drifted: the view model never learned the timer or the terminal,
/// so on the timer tab the window stood at 250pt while `notchSize` stayed at
/// 200 and the tab sized its controls against 132pt of content space inside
/// 218pt of notch -- a band of empty notch under the controls.
///
/// Resolving the height here means a new tab height is added once rather than
/// three times, and cannot be added to two places out of three.
///
/// Scope: this answers for the *open* notch's tab content only. Each caller
/// keeps its own handling of the closed-notch surfaces -- sneak peek, the
/// recording HUD, the battery HUD -- because those differ per caller by
/// design, and its own outer padding.
@MainActor
func notchTabContentSize(
    from baseSize: CGSize,
    view: NotchViews,
    isNotchOpen: Bool,
    statsSecondRowProgress: CGFloat,
    closedNotchHeight: CGFloat = 0
) -> CGSize {
    var size = baseSize

    switch view {
    case .timer:
        size.height = TimerTabLayout.tabHeight(
            baseHeight: baseSize.height,
            closedNotchHeight: closedNotchHeight,
            isTimerActive: TimerManager.shared.isTimerActive,
            showsPresets: Defaults[.showTimerPresetsInNotchTab],
            presetCount: Defaults[.timerPresets].count,
            usesRuler: Defaults[.timerInputStyle] == .ruler
        )
    case .notes:
        size.height = max(size.height, DynamicIslandViewCoordinator.shared.notesLayoutState.preferredHeight)
    case .clipboard:
        // Clipboard has its own fixed height source; don't inherit whatever
        // notes layout state happens to be set.
        size.height = max(size.height, NotesLayoutState.list.preferredHeight)
    case .terminal:
        let screenHeight = NSScreen.main?.visibleFrame.height ?? 800
        let maxFraction = Defaults[.terminalMaxHeightFraction]
        size.height = min(screenHeight * maxFraction, max(300, screenHeight * maxFraction))
    case .extensionExperience:
        if let preferred = extensionTabPreferredHeight(baseSize: baseSize) {
            size.height = preferred
        }
    case .home:
        if Defaults[.enableMinimalisticUI],
           let preferred = extensionMinimalisticPreferredHeight(baseSize: baseSize) {
            size.height = preferred
        } else if isNotchOpen, standaloneCalendarActive(), Defaults[.showCalendarDatePicker] {
            // Gated on the open state for the SwiftUI content frame: a closed
            // notch draws nothing that needs the month's height. The window
            // asks as if open, so it does not resize as the notch opens or
            // closes (#956). Opening does not depend on this -- the view model
            // computes the expanded target and applies it before it sets
            // `notchState`.
            size.height = max(size.height, Defaults[.calendarViewMode].notchHeight)
        }
    case .shelf, .stats, .colorPicker, .llmUsage:
        // The usage tab was given its own height once and had it taken back
        // again upstream (5d4233f, "keep the usage tab at the normal tab
        // height"); it takes the standard height like these do.
        break
    }

    // The rail takes its width out of the content. The tab-count minimum in
    // `recommendedMinimumNotchWidth` already allows for it; the side lyrics
    // panel asks for an exact content width, so the rail goes on top of that.
    if view == .home, isNotchOpen, isLeadingTabRailActive() {
        let requiredWidth = homeContentRequiredNotchWidth()
        if requiredWidth > 0 {
            size.width = min(max(size.width, requiredWidth + tabRailWidth), maxAllowedNotchWidth())
        }
    }

    // Both of these no-op unless their own tab is the active one, so applying
    // them to every tab is the same as the per-tab returns they replaced.
    size = inlineLyricsAdjustedNotchSize(
        from: size,
        isHomeTabActive: view == .home && isNotchOpen
    )
    size = headerAdjustedNotchSize(
        from: size,
        isHomeTabActive: view == .home && isNotchOpen,
        closedNotchHeight: closedNotchHeight,
        isMinimalistic: Defaults[.enableMinimalisticUI]
    )

    return statsAdjustedNotchSize(
        from: size,
        isStatsTabActive: view == .stats,
        secondRowProgress: statsSecondRowProgress
    )
}

/// The timer tab's height, shared by ``notchTabContentSize`` and
/// ``NotchTimerView`` so the notch is as tall as the timer's columns and no
/// taller. The tab used to ask for a flat 250pt whenever it was shown, and the
/// view stretched its divider and preset list into that, leaving a band of
/// empty notch under three presets.
enum TimerTabLayout {
    /// Notch height around the columns other than the header row: the gap
    /// under the header and the view's and notch's bottom padding.
    static let chromeHeight: CGFloat = 36
    /// One preset card (44pt) plus its 2pt top and bottom row insets.
    static let presetRowHeight: CGFloat = 48
    /// Rows shown before the list scrolls; the half row shows there is more.
    static let maxVisiblePresetRows: CGFloat = 3.5
    /// The composer when its buttons sit under the duration fields (beside
    /// the presets) and the ruler picker, both taller than the side-by-side
    /// composer the standard height was laid out for.
    static let stackedComposerHeight: CGFloat = 142

    static func headerHeight(closedNotchHeight: CGFloat) -> CGFloat {
        max(24, closedNotchHeight)
    }

    static func presetListHeight(count: Int) -> CGFloat {
        min(CGFloat(max(count, 0)), maxVisiblePresetRows) * presetRowHeight
    }

    /// Height of the columns under the header. A running timer replaces the
    /// composer and the presets with its own card, which fits the standard
    /// height.
    static func columnsHeight(
        baseHeight: CGFloat,
        closedNotchHeight: CGFloat,
        isTimerActive: Bool,
        showsPresets: Bool,
        presetCount: Int,
        usesRuler: Bool
    ) -> CGFloat {
        let header = headerHeight(closedNotchHeight: closedNotchHeight)
        var height = max(130, baseHeight - header - chromeHeight)
        guard !isTimerActive else { return height }
        if showsPresets || usesRuler {
            height = max(height, stackedComposerHeight)
        }
        if showsPresets {
            height = max(height, presetListHeight(count: presetCount))
        }
        return height
    }

    static func tabHeight(
        baseHeight: CGFloat,
        closedNotchHeight: CGFloat,
        isTimerActive: Bool,
        showsPresets: Bool,
        presetCount: Int,
        usesRuler: Bool
    ) -> CGFloat {
        headerHeight(closedNotchHeight: closedNotchHeight) + chromeHeight + columnsHeight(
            baseHeight: baseHeight,
            closedNotchHeight: closedNotchHeight,
            isTimerActive: isTimerActive,
            showsPresets: showsPresets,
            presetCount: presetCount,
            usesRuler: usesRuler
        )
    }
}

@MainActor
func extensionTabPreferredHeight(baseSize: CGSize) -> CGFloat? {
    guard let preferred = currentExtensionTabPayload()?.descriptor.tab?.preferredHeight else {
        return nil
    }
    // One window size serves every display, so stay within the shortest
    // screen. The window adds its shadow padding and top inset (or screen
    // bleed) outside the shape; the shape must fit in what remains below the
    // screen's top edge.
    let screenHeight = NSScreen.screens.map(\.frame.height).min()
        ?? NSScreen.main?.frame.height
        ?? 800
    return extensionTabClampedPreferredHeight(
        preferred,
        baseHeight: baseSize.height,
        screenHeight: screenHeight,
        topInset: max(notchTopScreenBleedAmount, dynamicIslandTopOffset)
    )
}

/// Tallest shape an extension tab may request.
///
/// Extension tabs used to share the stats tab's second-row budget
/// (`base + statsAdditionalRowHeight` = 332pt on the standard 200pt notch),
/// leaving ~272pt for a page under the 48pt tab bar and 12pt bottom inset.
/// 420pt is the largest height `AtollExtensionKit`'s tab descriptor accepts
/// (`preferredHeight <= 420`); it leaves 360pt for a page under the 48pt tab
/// bar and 12pt bottom inset, instead of the old 272pt from the stats budget.
let extensionTabMaxPreferredHeight: CGFloat = 420

/// Clamps an extension tab's requested shape height between the standard open
/// notch and the lower of ``extensionTabMaxPreferredHeight`` and the tallest
/// shape the screen can show after the window's shadow and top inset.
func extensionTabClampedPreferredHeight(
    _ preferred: CGFloat,
    baseHeight: CGFloat,
    screenHeight: CGFloat,
    topInset: CGFloat
) -> CGFloat {
    let minHeight = baseHeight
    let screenHeightLimit = screenHeight - notchShadowPaddingStandard - topInset
    let maxHeight = max(minHeight, min(extensionTabMaxPreferredHeight, screenHeightLimit))
    return min(max(preferred, minHeight), maxHeight)
}

@MainActor
func extensionMinimalisticPreferredHeight(baseSize: CGSize) -> CGFloat? {
    guard let configuration = ExtensionNotchExperienceManager.shared.minimalisticReplacementPayload()?.descriptor.minimalistic else {
        return nil
    }

    let minHeight = baseSize.height
    let maxHeight = baseSize.height + statsAdditionalRowHeight

    var contentHeight: CGFloat = 0
    var blockCount = 0

    if configuration.headline != nil {
        contentHeight += 24
        blockCount += 1
    }

    if configuration.subtitle != nil {
        contentHeight += 20
        blockCount += 1
    }

    if !configuration.sections.isEmpty {
        let sectionEstimate: CGFloat = 98
        contentHeight += CGFloat(configuration.sections.count) * sectionEstimate
        blockCount += configuration.sections.count
    }

    if let webDescriptor = configuration.webContent {
        contentHeight += webDescriptor.preferredHeight
        blockCount += 1
    }

    guard blockCount > 0 else { return nil }

    let spacingAllowance = CGFloat(max(blockCount - 1, 0)) * 16
    let topPadding: CGFloat = 10
    let bottomPadding: CGFloat = configuration.webContent == nil ? 10 : 0
    let estimatedHeight = contentHeight + spacingAllowance + topPadding + bottomPadding

    let clampedHeight = min(max(estimatedHeight, minHeight), maxHeight)
    return clampedHeight > minHeight ? clampedHeight : nil
}

@MainActor
func currentExtensionTabPayload() -> ExtensionNotchExperiencePayload? {
    guard Defaults[.enableThirdPartyExtensions],
          Defaults[.enableExtensionNotchExperiences],
          Defaults[.enableExtensionNotchTabs] else {
        return nil
    }
    if let selectedID = DynamicIslandViewCoordinator.shared.selectedExtensionExperienceID,
       let payload = ExtensionNotchExperienceManager.shared.payload(experienceID: selectedID) {
        return payload
    }
    return ExtensionNotchExperienceManager.shared.highestPriorityTabPayload()
}
