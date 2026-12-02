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

#if os(macOS)
import AppKit
import XCTest
@testable import Atoll

final class ClipboardPanelPositionTests: XCTestCase {
    private let panelSize = ClipboardPanelMetrics.panelSize
    private let offset = ClipboardPanelMetrics.pointerHorizontalOffset
    // 1920x1055 visible area (25pt menu bar omitted at top) so both above and below can fit.
    private let screen = NSRect(x: 0, y: 0, width: 1920, height: 1055)

    func testAnchorsLeftAndDownByDefaultWithoutOverlappingPointer() {
        let pointer = NSPoint(x: 1000, y: 800)

        let origin = ClipboardPanel.originNearMouse(
            pointer,
            panelSize: panelSize,
            within: screen
        )

        XCTAssertEqual(origin, NSPoint(x: 1000 - panelSize.width - offset, y: 800 - panelSize.height))
        XCTAssertFalse(NSRect(origin: origin, size: panelSize).contains(pointer))
    }

    func testFlipsRightNearLeftEdgeWithoutOverlappingPointer() {
        let pointer = NSPoint(x: 150, y: 800)

        let origin = ClipboardPanel.originNearMouse(
            pointer,
            panelSize: panelSize,
            within: screen
        )

        XCTAssertEqual(origin, NSPoint(x: 150 + offset, y: 800 - panelSize.height))
        XCTAssertFalse(NSRect(origin: origin, size: panelSize).contains(pointer))
    }

    func testFlipsRightWhenLeftSpaceCannotFitPanelPlusOffset() {
        // Exactly panelSize.width from the left edge leaves no room for the pointer gap on the left.
        let pointer = NSPoint(x: panelSize.width, y: 800)

        let origin = ClipboardPanel.originNearMouse(
            pointer,
            panelSize: panelSize,
            within: screen
        )

        XCTAssertEqual(origin, NSPoint(x: pointer.x + offset, y: 800 - panelSize.height))
        XCTAssertFalse(NSRect(origin: origin, size: panelSize).contains(pointer))
    }

    func testAnchorsLeftAndUpNearBottomEdgeWithoutOverlappingPointer() {
        let pointer = NSPoint(x: 1000, y: 120)

        let origin = ClipboardPanel.originNearMouse(
            pointer,
            panelSize: panelSize,
            within: screen
        )

        XCTAssertEqual(origin, NSPoint(x: 1000 - panelSize.width - offset, y: 120))
        XCTAssertFalse(NSRect(origin: origin, size: panelSize).contains(pointer))
    }

    func testAnchorsRightAndUpNearBottomLeftCornerWithoutOverlappingPointer() {
        let pointer = NSPoint(x: 150, y: 120)

        let origin = ClipboardPanel.originNearMouse(
            pointer,
            panelSize: panelSize,
            within: screen
        )

        XCTAssertEqual(origin, NSPoint(x: 150 + offset, y: 120))
        XCTAssertFalse(NSRect(origin: origin, size: panelSize).contains(pointer))
    }

    func testFavorsTallerSideAndClampsInShortDisplayMiddleBandWithoutOverlap() {
        // 850pt visible height (< 2 * 480pt): middle pointer cannot fit wholly below or above.
        let laptopScreen = NSRect(x: 0, y: 25, width: 1440, height: 850)

        // Slightly above center: more space below (455pt) than above (395pt) -> clamps to bottom edge.
        let upperPointer = NSPoint(x: 500, y: 480)
        let upperMid = ClipboardPanel.originNearMouse(
            upperPointer,
            panelSize: panelSize,
            within: laptopScreen
        )
        XCTAssertEqual(upperMid, NSPoint(x: 500 - panelSize.width - offset, y: laptopScreen.minY))
        XCTAssertFalse(NSRect(origin: upperMid, size: panelSize).contains(upperPointer))

        // Slightly below center: more space above (465pt) than below (385pt) -> clamps to top edge.
        let lowerPointer = NSPoint(x: 500, y: 410)
        let lowerMid = ClipboardPanel.originNearMouse(
            lowerPointer,
            panelSize: panelSize,
            within: laptopScreen
        )
        XCTAssertEqual(lowerMid, NSPoint(x: 500 - panelSize.width - offset, y: laptopScreen.maxY - panelSize.height))
        XCTAssertFalse(NSRect(origin: lowerMid, size: panelSize).contains(lowerPointer))
    }

    func testClampsWhenPointerIsInsideMenuBarAboveVisibleFrame() {
        let laptopScreen = NSRect(x: 0, y: 25, width: 1440, height: 850)
        // Pointer inside menu bar / notch above visibleFrame.maxY (875).
        let pointer = NSPoint(x: 500, y: 895)

        let origin = ClipboardPanel.originNearMouse(
            pointer,
            panelSize: panelSize,
            within: laptopScreen
        )

        XCTAssertEqual(origin, NSPoint(x: 500 - panelSize.width - offset, y: laptopScreen.maxY - panelSize.height))
    }

    func testHandlesScreenSmallerThanPanelWithoutInvertingBounds() {
        let tinyScreen = NSRect(x: 100, y: 50, width: 300, height: 400)
        let pointer = NSPoint(x: 250, y: 300)

        let origin = ClipboardPanel.originNearMouse(
            pointer,
            panelSize: panelSize,
            within: tinyScreen
        )

        XCTAssertEqual(origin, NSPoint(x: tinyScreen.minX, y: tinyScreen.minY))
    }

    func testResolvesSecondaryDisplayContainingPointer() {
        let primary = (
            frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: NSRect(x: 0, y: 25, width: 1440, height: 850)
        )
        let secondary = (
            frame: NSRect(x: 1440, y: 0, width: 1920, height: 1080),
            visibleFrame: NSRect(x: 1440, y: 0, width: 1920, height: 1055)
        )

        let resolved = ClipboardPanel.targetVisibleFrame(
            for: NSPoint(x: 2000, y: 600),
            screens: [primary, secondary],
            fallbackVisibleFrame: primary.visibleFrame
        )

        XCTAssertEqual(resolved, secondary.visibleFrame)
    }

    func testResolvesDisplayWhenPointerRestsOnOuterMaxEdge() {
        let display = (
            frame: NSRect(x: -1920, y: 0, width: 1920, height: 1080),
            visibleFrame: NSRect(x: -1920, y: 0, width: 1920, height: 1055)
        )

        let resolved = ClipboardPanel.targetVisibleFrame(
            for: NSPoint(x: -100, y: 1080),
            screens: [display],
            fallbackVisibleFrame: nil
        )

        XCTAssertEqual(resolved, display.visibleFrame)
    }

    // MARK: - Side Preview Panel Positioning

    func testPreviewPanelPlacesOnLeftByDefaultAlignedToTop() {
        let previewSize = ClipboardPanelMetrics.previewSize
        let gap = ClipboardPanelMetrics.previewGap
        let mainFrame = NSRect(x: 900, y: 300, width: panelSize.width, height: panelSize.height)

        let previewFrame = ClipboardPreviewPanel.frame(
            beside: mainFrame,
            previewSize: previewSize,
            within: screen,
            gap: gap
        )

        XCTAssertEqual(
            previewFrame,
            NSRect(
                x: mainFrame.minX - gap - previewSize.width,
                y: mainFrame.maxY - previewSize.height,
                width: previewSize.width,
                height: previewSize.height
            )
        )
        XCTAssertFalse(previewFrame.intersects(mainFrame))
    }

    func testPreviewPanelFlipsRightWhenLeftSpaceIsInsufficient() {
        let previewSize = ClipboardPanelMetrics.previewSize
        let gap = ClipboardPanelMetrics.previewGap
        // Main panel near the left edge: not enough room for previewSize.width + gap on the left.
        let mainFrame = NSRect(x: 120, y: 300, width: panelSize.width, height: panelSize.height)

        let previewFrame = ClipboardPreviewPanel.frame(
            beside: mainFrame,
            previewSize: previewSize,
            within: screen,
            gap: gap
        )

        XCTAssertEqual(
            previewFrame,
            NSRect(
                x: mainFrame.maxX + gap,
                y: mainFrame.maxY - previewSize.height,
                width: previewSize.width,
                height: previewSize.height
            )
        )
        XCTAssertFalse(previewFrame.intersects(mainFrame))
    }

    func testPreviewPanelFavorsWiderSideAndClampsOnNarrowScreen() {
        let narrowScreen = NSRect(x: 0, y: 0, width: 640, height: 800)
        let previewSize = ClipboardPanelMetrics.previewSize
        // More room on the right (210pt) than on the left (50pt), though neither fits 360pt cleanly.
        let mainFrame = NSRect(x: 50, y: 200, width: panelSize.width, height: panelSize.height)

        let previewFrame = ClipboardPreviewPanel.frame(
            beside: mainFrame,
            previewSize: previewSize,
            within: narrowScreen,
            gap: ClipboardPanelMetrics.previewGap
        )

        XCTAssertEqual(previewFrame.minX, narrowScreen.maxX - previewSize.width)
        XCTAssertGreaterThanOrEqual(previewFrame.minX, narrowScreen.minX)
        XCTAssertLessThanOrEqual(previewFrame.maxX, narrowScreen.maxX)
    }

    func testPreviewPanelClampsVerticallyWithinVisibleFrame() {
        let shortScreen = NSRect(x: 0, y: 25, width: 1440, height: 600)
        let previewSize = ClipboardPanelMetrics.previewSize
        let mainFrame = NSRect(x: 700, y: 180, width: panelSize.width, height: panelSize.height)

        let previewFrame = ClipboardPreviewPanel.frame(
            beside: mainFrame,
            previewSize: previewSize,
            within: shortScreen,
            gap: ClipboardPanelMetrics.previewGap
        )

        XCTAssertLessThanOrEqual(previewFrame.maxY, shortScreen.maxY)
        XCTAssertGreaterThanOrEqual(previewFrame.minY, shortScreen.minY)
    }
}
#endif
