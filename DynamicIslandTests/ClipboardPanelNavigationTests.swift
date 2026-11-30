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

final class ClipboardPanelNavigationTests: XCTestCase {
    func testArrowKeysMapToMoveUpAndMoveDownIncludingFunctionFlags() {
        // macOS attaches .numericPad and .function flags to arrow key events.
        let arrowFlags: NSEvent.ModifierFlags = [.numericPad, .function]

        XCTAssertEqual(
            ClipboardPanel.keyAction(keyCode: 125, charactersIgnoringModifiers: nil, modifierFlags: arrowFlags),
            .moveDown
        )
        XCTAssertEqual(
            ClipboardPanel.keyAction(keyCode: 126, charactersIgnoringModifiers: nil, modifierFlags: arrowFlags),
            .moveUp
        )
    }

    func testControlNAndControlPMapToMoveDownAndMoveUp() {
        XCTAssertEqual(
            ClipboardPanel.keyAction(keyCode: 45, charactersIgnoringModifiers: "n", modifierFlags: .control),
            .moveDown
        )
        XCTAssertEqual(
            ClipboardPanel.keyAction(keyCode: 35, charactersIgnoringModifiers: "p", modifierFlags: .control),
            .moveUp
        )
    }

    func testReturnAndEscapeMapToConfirmAndClose() {
        XCTAssertEqual(
            ClipboardPanel.keyAction(keyCode: 36, charactersIgnoringModifiers: "\r", modifierFlags: []),
            .confirmSelection
        )
        XCTAssertEqual(
            ClipboardPanel.keyAction(keyCode: 76, charactersIgnoringModifiers: "\u{3}", modifierFlags: .numericPad),
            .confirmSelection
        )
        XCTAssertEqual(
            ClipboardPanel.keyAction(keyCode: 53, charactersIgnoringModifiers: "\u{1B}", modifierFlags: []),
            .close
        )
    }

    func testOrdinaryTypingAndOtherModifierCombosAreNotHijacked() {
        XCTAssertNil(ClipboardPanel.keyAction(keyCode: 45, charactersIgnoringModifiers: "n", modifierFlags: []))
        XCTAssertNil(ClipboardPanel.keyAction(keyCode: 35, charactersIgnoringModifiers: "p", modifierFlags: []))
        XCTAssertNil(ClipboardPanel.keyAction(keyCode: 45, charactersIgnoringModifiers: "N", modifierFlags: .shift))
        XCTAssertNil(ClipboardPanel.keyAction(keyCode: 45, charactersIgnoringModifiers: "n", modifierFlags: .command))
        XCTAssertNil(ClipboardPanel.keyAction(keyCode: 125, charactersIgnoringModifiers: nil, modifierFlags: [.shift, .numericPad, .function]))
    }

    func testNextSelectedIDMovesAndWrapsAcrossItems() {
        let a = UUID()
        let b = UUID()
        let c = UUID()
        let items = [a, b, c]

        XCTAssertEqual(ClipboardPanelNavigationModel.nextSelectedID(current: nil, in: items, direction: .down), a)
        XCTAssertEqual(ClipboardPanelNavigationModel.nextSelectedID(current: nil, in: items, direction: .up), c)
        XCTAssertEqual(ClipboardPanelNavigationModel.nextSelectedID(current: a, in: items, direction: .down), b)
        XCTAssertEqual(ClipboardPanelNavigationModel.nextSelectedID(current: c, in: items, direction: .down), a)
        XCTAssertEqual(ClipboardPanelNavigationModel.nextSelectedID(current: a, in: items, direction: .up), c)
        XCTAssertEqual(ClipboardPanelNavigationModel.nextSelectedID(current: b, in: items, direction: .up), a)
    }

    func testNextSelectedIDHandlesEmptyListAndMissingCurrentID() {
        let a = UUID()
        let b = UUID()
        let deleted = UUID()

        XCTAssertNil(ClipboardPanelNavigationModel.nextSelectedID(current: a, in: [], direction: .down))
        XCTAssertEqual(ClipboardPanelNavigationModel.nextSelectedID(current: deleted, in: [a, b], direction: .down), a)
        XCTAssertEqual(ClipboardPanelNavigationModel.nextSelectedID(current: deleted, in: [a, b], direction: .up), b)
    }

    func testKeyInterceptionYieldsWhileIMEMarkedTextIsActive() {
        let arrowFlags: NSEvent.ModifierFlags = [.numericPad, .function]

        XCTAssertNil(
            ClipboardPanel.keyAction(keyCode: 125, charactersIgnoringModifiers: nil, modifierFlags: arrowFlags, hasMarkedText: true)
        )
        XCTAssertNil(
            ClipboardPanel.keyAction(keyCode: 126, charactersIgnoringModifiers: nil, modifierFlags: arrowFlags, hasMarkedText: true)
        )
        XCTAssertNil(
            ClipboardPanel.keyAction(keyCode: 45, charactersIgnoringModifiers: "n", modifierFlags: .control, hasMarkedText: true)
        )
        XCTAssertNil(
            ClipboardPanel.keyAction(keyCode: 35, charactersIgnoringModifiers: "p", modifierFlags: .control, hasMarkedText: true)
        )
        XCTAssertNil(
            ClipboardPanel.keyAction(keyCode: 36, charactersIgnoringModifiers: "\r", modifierFlags: [], hasMarkedText: true)
        )
        XCTAssertNil(
            ClipboardPanel.keyAction(keyCode: 53, charactersIgnoringModifiers: "\u{1B}", modifierFlags: [], hasMarkedText: true)
        )
    }

    func testToggleSuppressionMatchesSameClickMouseUpRegardlessOfHoldDuration() throws {
        let downEvent = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 100.0,
                windowNumber: 42,
                context: nil,
                eventNumber: 77,
                clickCount: 1,
                pressure: 1.0
            )
        )
        let dismissingClick = try XCTUnwrap(ClipboardPanelManager.LocalDismissClick(mouseDownEvent: downEvent))

        // Fast release of the same click -> suppressed.
        let fastUpEvent = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: .zero,
            modifierFlags: [],
            timestamp: 100.05,
            windowNumber: 42,
            context: nil,
            eventNumber: 77,
            clickCount: 1,
            pressure: 0.0
        )
        XCTAssertTrue(
            ClipboardPanelManager.shouldSuppressToggle(
                currentEvent: fastUpEvent,
                dismissingClick: dismissingClick
            )
        )

        // Long press (2.5 seconds later) of the same click -> still suppressed.
        let longPressUpEvent = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: .zero,
            modifierFlags: [],
            timestamp: 102.5,
            windowNumber: 42,
            context: nil,
            eventNumber: 77,
            clickCount: 1,
            pressure: 0.0
        )
        XCTAssertTrue(
            ClipboardPanelManager.shouldSuppressToggle(
                currentEvent: longPressUpEvent,
                dismissingClick: dismissingClick
            )
        )

        // Unrelated subsequent click (different eventNumber) -> not suppressed.
        let nextClickUpEvent = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: .zero,
            modifierFlags: [],
            timestamp: 100.10,
            windowNumber: 42,
            context: nil,
            eventNumber: 78,
            clickCount: 1,
            pressure: 0.0
        )
        XCTAssertFalse(
            ClipboardPanelManager.shouldSuppressToggle(
                currentEvent: nextClickUpEvent,
                dismissingClick: dismissingClick
            )
        )

        // Unrelated window -> not suppressed.
        let otherWindowUpEvent = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: .zero,
            modifierFlags: [],
            timestamp: 100.05,
            windowNumber: 99,
            context: nil,
            eventNumber: 77,
            clickCount: 1,
            pressure: 0.0
        )
        XCTAssertFalse(
            ClipboardPanelManager.shouldSuppressToggle(
                currentEvent: otherWindowUpEvent,
                dismissingClick: dismissingClick
            )
        )

        // Keyboard shortcut right after outside click -> not suppressed.
        let keyEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command, .shift],
            timestamp: 100.05,
            windowNumber: 42,
            context: nil,
            characters: "v",
            charactersIgnoringModifiers: "v",
            isARepeat: false,
            keyCode: 9
        )
        XCTAssertFalse(
            ClipboardPanelManager.shouldSuppressToggle(
                currentEvent: keyEvent,
                dismissingClick: dismissingClick
            )
        )

        // No prior dismissing click -> not suppressed.
        XCTAssertFalse(
            ClipboardPanelManager.shouldSuppressToggle(
                currentEvent: fastUpEvent,
                dismissingClick: nil
            )
        )
    }
}
#endif
