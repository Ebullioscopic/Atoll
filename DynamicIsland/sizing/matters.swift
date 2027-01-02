/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Originally from boring.notch project
 * Modified and adapted for Atoll (DynamicIsland)
 * See NOTICE for details.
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

import Defaults
import Foundation
import SwiftUI

let downloadSneakSize: CGSize = .init(width: 65, height: 1)
let batterySneakSize: CGSize = .init(width: 160, height: 1)

/// Layout budgets applied to the home view only while the side lyrics panel is active
enum SideLyricsLayout {
    /// Room the standard player needs for its album art and five-button control row
    static let minimumPlayerWidth: CGFloat = 380

    /// Room the webcam mirror needs to stay usable next to the player
    static let minimumMirrorWidth: CGFloat = 220

    /// Spacing between the player, mirror, and lyrics panel columns
    static let hStackSpacing: CGFloat = 20

    /// Combined home-view and notch content insets surrounding those columns
    static let combinedInset: CGFloat = 40
}

/// Whether the home view puts the compact calendar beside the music player
/// while the player is on screen (#920).
func calendarShownBesidePlayer() -> Bool {
    Defaults[.showCalendar] && Defaults[.showCalendarBesideMusicPlayer]
}

func sideLyricsRequiredNotchWidth() -> CGFloat {
    guard Defaults[.enableLyrics],
          !calendarShownBesidePlayer(),
          !Defaults[.enableMinimalisticUI],
          Defaults[.showStandardMediaControls],
          (!Defaults[.autoHideInactiveNotchMediaPlayer] || MusicManager.shared.hasActiveSession)
    else { return 0 }

    let panelWidth = max(0, Defaults[.lyricsPanelWidth])
    let offsetDistance = abs(Defaults[.lyricsPanelOffset])
    let mirrorWidth = Defaults[.showMirror] && WebcamManager.shared.cameraAvailable
        ? SideLyricsLayout.minimumMirrorWidth + SideLyricsLayout.hStackSpacing
        : 0

    // Include the home-view and notch content insets so the player receives
    // the same usable width it had before the panel was added.
    return SideLyricsLayout.minimumPlayerWidth
        + panelWidth
        + SideLyricsLayout.hStackSpacing
        + offsetDistance
        + mirrorWidth
        + SideLyricsLayout.combinedInset
}

/// Columns the home view gives the calendar and the mirror when both sit
/// beside the standard music player, so neither squeezes the player (#447, #800).
enum HomeWidgetsLayout {
    /// Width the compact calendar keeps beside the player and the mirror
    static let calendarWidth: CGFloat = 215

    /// Width of the square mirror preview beside the player and the calendar
    static let mirrorWidth: CGFloat = 130
}

/// Whether the music player, the compact calendar and the mirror are all on the home view.
/// Mirrors the conditions ``NotchHomeView`` lays them out under.
func homeWidgetsShareHomeView() -> Bool {
    calendarShownBesidePlayer()
        && Defaults[.showMirror]
        && WebcamManager.shared.cameraAvailable
        && !Defaults[.enableMinimalisticUI]
        && Defaults[.showStandardMediaControls]
        && (!Defaults[.autoHideInactiveNotchMediaPlayer] || MusicManager.shared.hasActiveSession)
}

/// Width the open notch needs for the home view's columns, or 0 when the
/// configured width always suffices.
func homeContentRequiredNotchWidth() -> CGFloat {
    let widgetsWidth = homeWidgetsShareHomeView()
        ? SideLyricsLayout.minimumPlayerWidth
            + HomeWidgetsLayout.calendarWidth
            + HomeWidgetsLayout.mirrorWidth
            + SideLyricsLayout.hStackSpacing * 2
            + SideLyricsLayout.combinedInset
        : 0
    return max(sideLyricsRequiredNotchWidth(), widgetsWidth)
}

var openNotchSize: CGSize {
    let storedWidth = Defaults[.openNotchWidth]
    let minWidth = currentRecommendedMinimumNotchWidth()
    let maxWidth = maxAllowedNotchWidth()
    let width = min(max(storedWidth, minWidth, homeContentRequiredNotchWidth()), maxWidth)
    return .init(width: width, height: 200)
}

/// Maximum notch width based on the current screen's point width.
/// Prevents the notch from extending beyond the screen on scaled displays.
func maxAllowedNotchWidth(for screenName: String? = nil) -> CGFloat {
    let screen: NSScreen?
    if let screenName {
        screen = NSScreen.screen(named: screenName)
    } else {
        screen = NSScreen.main
    }
    guard let screenWidth = screen?.frame.width, screenWidth > 0 else {
        return 900
    }
    return max(screenWidth - 60, 400)
}

/// Convenience for the main screen.
func maxAllowedNotchWidth() -> CGFloat {
    maxAllowedNotchWidth(for: nil)
}

// MARK: - Tab-Based Notch Width

/// Counts the number of currently enabled standard notch tabs.
/// Mirrors the tab-building logic in ``TabSelectionView``.
func enabledStandardTabCount() -> Int {
    var count = 0

    // Home tab
    if Defaults[.showStandardMediaControls] || Defaults[.showCalendar] || Defaults[.showMirror] {
        count += 1
    }

    // Shelf tab
    if Defaults[.dynamicShelf] {
        count += 1
    }

    // Timer tab (only in .tab display mode)
    if Defaults[.enableTimerFeature] && Defaults[.timerDisplayMode] == .tab {
        count += 1
    }

    // Stats tab
    if Defaults[.enableStatsFeature] {
        count += 1
    }

    // Notes / Clipboard tab
    if Defaults[.enableNotes] || (ClipboardProviderManager.usesBuiltInClipboard && Defaults[.clipboardDisplayMode] == .separateTab) {
        count += 1
    }

    // Terminal tab
    if Defaults[.enableTerminalFeature] {
        count += 1
    }

    return count
}

/// Width the leading tab rail occupies: the icons plus the gap to the content.
let tabRailWidth: CGFloat = 42

/// Whether the open notch draws its tabs as a leading rail. Minimalistic mode
/// has no tab bar at all, so the rail never shows there.
func isLeadingTabRailActive() -> Bool {
    Defaults[.tabBarPosition] == .left && !Defaults[.enableMinimalisticUI]
}

/// Returns the recommended minimum notch width for the given tab count.
func recommendedMinimumNotchWidth(forTabCount count: Int) -> CGFloat {
    // A rail spends height per tab rather than width, so the tab count stops
    // driving the width. What the leading position still needs is the 640pt of
    // content a header of up to four tabs leaves, plus the width the rail takes
    // out of it — a constant 682pt, under the 690 and 770 a header row asks for
    // at five and six tabs.
    if isLeadingTabRailActive() { return 640 + tabRailWidth }
    if count >= 6 { return 770 }
    if count >= 5 { return 690 }
    return 640
}

/// Returns the recommended minimum notch width for the current tab configuration.
func currentRecommendedMinimumNotchWidth() -> CGFloat {
    recommendedMinimumNotchWidth(forTabCount: enabledStandardTabCount())
}

/// Enforces the minimum notch width based on current tab count.
/// Also clamps to screen width so the notch never exceeds the display.
/// Only adjusts when not in minimalistic mode.
func enforceMinimumNotchWidth() {
    guard !Defaults[.enableMinimalisticUI] else { return }
    let minWidth = currentRecommendedMinimumNotchWidth()
    let maxWidth = maxAllowedNotchWidth()
    var width = Defaults[.openNotchWidth]
    if width < minWidth { width = minWidth }
    if width > maxWidth { width = maxWidth }
    if Defaults[.openNotchWidth] != width {
        Defaults[.openNotchWidth] = width
    }
}
private let minimalisticBaseOpenNotchSize: CGSize = .init(width: 420, height: 180)
// 10pt top padding + 40pt lyrics content; keep in sync with MinimalisticMusicPlayerView.calculateDynamicHeight
private let minimalisticLyricsExtraHeight: CGFloat = 50
let minimalisticTimerCountdownTopPadding: CGFloat = 12
let minimalisticTimerCountdownContentHeight: CGFloat = 82
let minimalisticTimerCountdownBlockHeight: CGFloat = minimalisticTimerCountdownTopPadding + minimalisticTimerCountdownContentHeight
let statsSecondRowContentHeight: CGFloat = 120
let statsGridSpacingHeight: CGFloat = 12
let statsAdditionalRowHeight: CGFloat = statsSecondRowContentHeight + statsGridSpacingHeight
/// Height the month calendar needs to show every week row at a readable size.
/// 6 rows at ~27pt plus the title row, weekday row and the notch's own chrome.
let calendarFullMonthNotchHeight: CGFloat = 340
let notchShadowPaddingStandard: CGFloat = 18
let notchShadowPaddingMinimalistic: CGFloat = 12

@MainActor
func minimalisticOpenNotchSize(isDynamicIslandMode: Bool) -> CGSize {
    var size = minimalisticBaseOpenNotchSize

    if isDynamicIslandMode {
        size.width = 340 // Reduced from 420 for a narrower pill
        size.height = 144 // Exact height of the minimalistic music player view
    }

    if Defaults[.enableLyrics] && !MusicManager.shared.isAdvertisement {
        size.height += minimalisticLyricsExtraHeight
    }
    
    let reminderCount = ReminderLiveActivityManager.shared.activeWindowReminders.count
    if reminderCount > 0 {
        let reminderHeight = ReminderLiveActivityManager.additionalHeight(forRowCount: reminderCount)
        size.height += reminderHeight
    }

    if DynamicIslandViewCoordinator.shared.timerLiveActivityEnabled && TimerManager.shared.isExternalTimerActive {
        size.height += minimalisticTimerCountdownBlockHeight
    }

    return size
}
let cornerRadiusInsets: (opened: (top: CGFloat, bottom: CGFloat), closed: (top: CGFloat, bottom: CGFloat)) = (opened: (top: 19, bottom: 24), closed: (top: 6, bottom: 14))
let minimalisticCornerRadiusInsets: (opened: (top: CGFloat, bottom: CGFloat), closed: (top: CGFloat, bottom: CGFloat)) = (opened: (top: 35, bottom: 35), closed: cornerRadiusInsets.closed)

// MARK: - Terminal tab clip (notch surface)

/// Padding on the terminal block inside the notch. Inner corner radius = outer shell radius on that edge, minus the matching edge padding.
let notchTerminalContentEdgePadding: (top: CGFloat, horizontal: CGFloat, bottom: CGFloat) = (4, 8, 8)

/// Inner margin (all edges) between the SwiftTerm view's glyphs and the terminal block edge.
/// Applied to the LocalProcessTerminalView frame only; the frosted blur underlay stays full-bleed.
let notchTerminalInnerTextInset: CGFloat = 6

/// Bottom radii for the shell (outer) and the terminal ``clipShape`` (inner), per design: inner = outer shell bottom radius − `notchTerminalContentEdgePadding.bottom`.
func notchTerminalBottomCornerRadii(
    isDynamicIslandMode: Bool,
    notchState: NotchState,
    cornerRadiusScaling: Bool,
    enableMinimalisticUI: Bool,
    closedNotchHeight: CGFloat
) -> (outerBottom: CGFloat, innerBottom: CGFloat) {
    let p = notchTerminalContentEdgePadding.bottom
    if isDynamicIslandMode {
        let outer: CGFloat
        if notchState == .open {
            outer = enableMinimalisticUI
                ? minimalisticCornerRadiusInsets.opened.top
                : dynamicIslandPillCornerRadiusInsets.opened
        } else {
            outer = max(closedNotchHeight / 2, dynamicIslandPillCornerRadiusInsets.closed.standard)
        }
        return (outer, max(0, outer - p))
    }
    let active: (opened: (top: CGFloat, bottom: CGFloat), closed: (top: CGFloat, bottom: CGFloat)) = {
        if enableMinimalisticUI {
            return (opened: minimalisticCornerRadiusInsets.opened, closed: cornerRadiusInsets.closed)
        }
        return cornerRadiusInsets
    }()
    let outerBottom: CGFloat
    if notchState == .open && cornerRadiusScaling {
        outerBottom = active.opened.bottom
    } else {
        outerBottom = active.closed.bottom
    }
    return (outerBottom, max(0, outerBottom - p))
}

/// Height of the inline lyrics line shown under the artist name on the home tab.
///
/// The player column is laid out inside a greedy `GeometryReader`, so the lyrics
/// line takes its space out of the gap above the transport controls instead of
/// growing the notch. Handing that height back keeps the controls from being
/// crowded when lyrics are on.
let inlineLyricsLineHeight: CGFloat = 18

/// Grows the open notch by one lyrics line when the home tab renders inline lyrics.
///
/// The extra height is applied whenever inline lyrics are enabled rather than only
/// while a line is on screen, so the notch keeps a stable height between lyric lines.
///
/// Minimalistic UI is excluded: its player draws lyrics whenever they are enabled,
/// regardless of the calendar, and sizes itself for them through its own resize
/// publisher. Adding this line there would reserve room for a line the standard
/// player is not drawing.
/// Whether the home tab's calendar is the full-width ``StandaloneCalendarView``
/// rather than the narrow ``CalendarView`` shown beside the music player. Only
/// the standalone variant owns a month grid, and only it can spend extra height.
///
/// Mirrors ``NotchHomeView.shouldShowMusicPlayer``, which stays the layout's own
/// source of truth because SwiftUI tracks its `@Default` reads for invalidation.
func standaloneCalendarActive() -> Bool {
    guard Defaults[.showCalendar],
          !Defaults[.enableMinimalisticUI]
    else {
        return false
    }

    let playerVisible = Defaults[.showStandardMediaControls]
        && (!Defaults[.autoHideInactiveNotchMediaPlayer] || MusicManager.shared.hasActiveSession)
    return !playerVisible
}

func inlineLyricsAdjustedNotchSize(
    from baseSize: CGSize,
    isHomeTabActive: Bool
) -> CGSize {
    // The same conditions `sideLyricsRequiredNotchWidth` tests, for the same
    // reason: the extra line belongs to the standard player, so it is only
    // owed when that player is on screen to draw it. Without the last two the
    // notch grew for a line nobody could see whenever the player was switched
    // off, or hidden by auto-hide with nothing playing.
    guard isHomeTabActive,
          !Defaults[.enableMinimalisticUI],
          Defaults[.enableLyrics],
          calendarShownBesidePlayer(),
          Defaults[.showStandardMediaControls],
          (!Defaults[.autoHideInactiveNotchMediaPlayer] || MusicManager.shared.hasActiveSession)
    else {
        return baseSize
    }

    var adjustedSize = baseSize
    adjustedSize.height += inlineLyricsLineHeight
    return adjustedSize
}

/// Header height the 200pt open notch was laid out for. The open header is as
/// tall as the closed notch, so a taller one -- a scaled ("More Space")
/// resolution, a taller menu bar, or a custom notch height -- takes its extra
/// height straight out of the music player below it.
let openNotchHeaderBaselineHeight: CGFloat = 32

/// Grows the open home tab by however much its header is taller than the
/// baseline, so the player keeps the room its controls and time labels need
/// instead of drawing one over the other. Minimalistic UI sizes its own player.
func headerAdjustedNotchSize(
    from baseSize: CGSize,
    isHomeTabActive: Bool,
    closedNotchHeight: CGFloat,
    isMinimalistic: Bool
) -> CGSize {
    guard isHomeTabActive, !isMinimalistic else { return baseSize }
    var adjustedSize = baseSize
    adjustedSize.height += max(0, closedNotchHeight - openNotchHeaderBaselineHeight)
    return adjustedSize
}

func statsAdjustedNotchSize(
    from baseSize: CGSize,
    isStatsTabActive: Bool,
    secondRowProgress: CGFloat
) -> CGSize {
    guard isStatsTabActive, Defaults[.enableStatsFeature] else {
        return baseSize
    }

    let enabledGraphsCount = [
        Defaults[.showCpuGraph],
        Defaults[.showMemoryGraph],
        Defaults[.showGpuGraph],
        Defaults[.showNetworkGraph],
        Defaults[.showDiskGraph]
    ].filter { $0 }.count

    guard enabledGraphsCount >= 4 else {
        return baseSize
    }

    let clampedProgress = max(0, min(secondRowProgress, 1))
    guard clampedProgress > 0 else {
        return baseSize
    }

    var adjustedSize = baseSize
    let extraHeight = (statsSecondRowContentHeight + statsGridSpacingHeight) * clampedProgress
    adjustedSize.height += extraHeight
    return adjustedSize
}

func notchShadowPaddingValue(isMinimalistic: Bool) -> CGFloat {
    isMinimalistic ? notchShadowPaddingMinimalistic : notchShadowPaddingStandard
}

/// Room the window must leave around a closed HUD surface (battery, recording)
/// beyond the surface itself: the notch's side insets, which are the closed
/// bottom corner radius on each side, plus the 8pt the surface grows on hover.
/// A window narrower than its content used to be widened by AppKit from its
/// left edge, pushing the notch off-centre.
let closedHUDWindowAllowance = CGSize(width: cornerRadiusInsets.closed.bottom * 2 + 8, height: 8)

func addShadowPadding(to size: CGSize, isMinimalistic: Bool) -> CGSize {
    CGSize(width: size.width, height: size.height + notchShadowPaddingValue(isMinimalistic: isMinimalistic))
}

/// Determines whether a specific screen should render the Dynamic Island pill
/// shape instead of the standard notch shape.
///
/// Returns `true` only when ALL of these conditions are met:
/// 1. The user has selected `.dynamicIsland` in `externalDisplayStyle`
/// 2. The screen does NOT have a physical notch (safeAreaInsets.top == 0)
///
/// Screens with a physical notch always use the standard notch shape.
func shouldUseDynamicIslandMode(for screen: NSScreen) -> Bool {
    guard Defaults[.externalDisplayStyle] == .dynamicIsland else {
        return false
    }

    // Physical notch screens always use standard notch shape
    return screen.safeAreaInsets.top <= 0
}

func shouldUseDynamicIslandMode(for screenName: String?) -> Bool {
    guard Defaults[.externalDisplayStyle] == .dynamicIsland else {
        return false
    }

    var selectedScreen: NSScreen? = NSScreen.main
    if let screenName {
        selectedScreen = NSScreen.screen(named: screenName)
    }

    guard let screen = selectedScreen else {
        // No screen found — fallback to standard notch
        return false
    }

    return shouldUseDynamicIslandMode(for: screen)
}

/// Corner radius insets for the Dynamic Island pill shape.
/// - closed: half the closed notch height for a true capsule look
/// - opened: generous radius for smooth expanded pill
let dynamicIslandPillCornerRadiusInsets: (opened: CGFloat, closed: (standard: CGFloat, minimalistic: CGFloat)) = (
    opened: 24,
    closed: (standard: 16, minimalistic: 16)
)

/// Extra window height past `screen.maxY` on physical-notch displays.
let notchTopScreenBleedAmount: CGFloat = 4

/// Returns the effective top screen bleed for a notch window on `screenFrame`
/// in AppKit global coordinates (`+Y` up).
///
/// Returns `0` when the bleed strip directly above the window overlaps any
/// frame in `otherScreenFrames`, preventing the black anti-gap strip from
/// bleeding onto an upper display. Falls back to `screenFrame.width` when
/// `windowWidth` is `nil` or non-positive.
func notchTopScreenBleed(
    for screenFrame: CGRect,
    windowWidth: CGFloat? = nil,
    otherScreenFrames: [CGRect],
    baseBleed: CGFloat = notchTopScreenBleedAmount
) -> CGFloat {
    guard baseBleed > 0, screenFrame.width > 0, screenFrame.height > 0 else {
        return max(0, baseBleed)
    }

    let spanWidth: CGFloat
    if let windowWidth, windowWidth > 0 {
        spanWidth = min(windowWidth.rounded(), screenFrame.width)
    } else {
        spanWidth = screenFrame.width
    }

    let bleedStrip = CGRect(
        x: (screenFrame.midX - (spanWidth / 2)).rounded(),
        y: screenFrame.maxY,
        width: spanWidth,
        height: baseBleed
    )

    return otherScreenFrames.contains { $0.intersects(bleedStrip) } ? 0 : baseBleed
}

/// Computes the rounded AppKit window frame anchored to the top-center of
/// `screenFrame`, extending upward by `topBleed`.
func notchWindowFrame(on screenFrame: CGRect, size: CGSize, topBleed: CGFloat) -> CGRect {
    let clampedWidth = min(size.width, screenFrame.width).rounded()
    let maxHeight = screenFrame.height + topBleed
    let clampedHeight = min(size.height, maxHeight).rounded()
    let newX = (screenFrame.midX - (clampedWidth / 2)).rounded()
    let newY = (screenFrame.maxY + topBleed - clampedHeight).rounded()
    return CGRect(x: newX, y: newY, width: clampedWidth, height: clampedHeight)
}

func notchTopScreenBleed(
    for screen: NSScreen,
    windowWidth: CGFloat? = nil,
    allScreens: [NSScreen] = NSScreen.screens
) -> CGFloat {
    guard !shouldUseDynamicIslandMode(for: screen) else {
        return 0
    }

    let otherFrames = allScreens
        .filter { $0 !== screen && ($0.displayID == nil || $0.displayID != screen.displayID) }
        .map(\.frame)

    return notchTopScreenBleed(
        for: screen.frame,
        windowWidth: windowWidth,
        otherScreenFrames: otherFrames,
        baseBleed: notchTopScreenBleedAmount
    )
}

func notchTopScreenBleed(for screenName: String?) -> CGFloat {
    let selectedScreen = screenName == nil ? NSScreen.main : NSScreen.screen(named: screenName)
    guard let screen = selectedScreen else {
        return notchTopScreenBleedAmount
    }
    return notchTopScreenBleed(for: screen)
}

/// Vertical offset from the top screen edge for the Dynamic Island pill.
/// Creates a visual gap so the pill floats below the menu bar, mimicking
/// the iPhone's Dynamic Island detachment from the physical screen edge.
/// Adjustable in General settings ("Island top margin"); 6 pt by default.
var dynamicIslandTopOffset: CGFloat {
    max(0, Defaults[.dynamicIslandTopMargin])
}

/// Extra horizontal padding applied OUTSIDE the pill clip shape in Dynamic
/// Island mode so the drop shadow has room to render without being clipped
/// by the outer frame constraint.
let dynamicIslandShadowInset: CGFloat = 14

enum MusicPlayerImageSizes {
    static let cornerRadiusInset: (opened: CGFloat, closed: CGFloat) = (opened: 13.0, closed: 4.0)
    static let size = (opened: CGSize(width: 90, height: 90), closed: CGSize(width: 20, height: 20))
}

func getScreenFrame(_ screen: String? = nil) -> CGRect? {
    var selectedScreen = NSScreen.main

    if let customScreen = screen {
        selectedScreen = NSScreen.screen(named: customScreen)
    }
    
    if let screen = selectedScreen {
        return screen.frame
    }
    
    return nil
}

func getClosedNotchSize(screen: String? = nil) -> CGSize {
    // Default notch size, to avoid using optionals
    var notchHeight: CGFloat = Defaults[.nonNotchHeight]
    var notchWidth: CGFloat = Defaults[.closedNotchWidth]

    var selectedScreen = NSScreen.main

    if let customScreen = screen {
        selectedScreen = NSScreen.screen(named: customScreen)
    }

    // Check if the screen is available
    if let screen = selectedScreen {
        // Calculate and set the exact width of the notch
        if let topLeftNotchpadding: CGFloat = screen.auxiliaryTopLeftArea?.width,
           let topRightNotchpadding: CGFloat = screen.auxiliaryTopRightArea?.width
        {
            notchWidth = screen.frame.width - topLeftNotchpadding - topRightNotchpadding + 4
            
            if Defaults[.customizePhysicalNotchWidth] {
                notchWidth = Defaults[.closedNotchWidth]
            }
        }

        // Check if the Mac has a notch
        if screen.safeAreaInsets.top > 0 {
            // This is a display WITH a notch - use notch height settings
            notchHeight = Defaults[.notchHeight]
            if Defaults[.notchHeightMode] == .matchRealNotchSize {
                notchHeight = screen.safeAreaInsets.top
            } else if Defaults[.notchHeightMode] == .matchMenuBar {
                notchHeight = screen.frame.maxY - screen.visibleFrame.maxY
            }
        } else {
            // This is a display WITHOUT a notch - use non-notch height settings
            notchHeight = Defaults[.nonNotchHeight]
            if Defaults[.nonNotchHeightMode] == .matchMenuBar {
                notchHeight = screen.frame.maxY - screen.visibleFrame.maxY
            }
        }
    }

    return .init(width: notchWidth, height: notchHeight)
}
