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

    // MARK: - List Display, Search & Source App Attribution

    func testListDisplayTextDoesNotTruncateAtFiftyCharsAndNormalizesIndentation() {
        let text = "      ·      Multiple Inheritance:\nAirline ticketing (Passenger, LoyaltyMember, CrewProfile) demonstrating virtual base classes in C++20."
        let item = ClipboardItem(stringData: text, type: .text)

        XCTAssertEqual(item.preview.count, 50)
        XCTAssertGreaterThan(item.listDisplayText.count, 50)
        XCTAssertTrue(item.listDisplayText.hasPrefix("· Multiple Inheritance: Airline ticketing"))
        XCTAssertFalse(item.listDisplayText.contains("\n"))
        XCTAssertTrue(item.listDisplayText.hasSuffix("in C++20."))
    }

    func testListDisplayTextBoundsMassiveStrings() {
        let huge = String(repeating: "abcdef ", count: 5_000)
        let item = ClipboardItem(stringData: huge, type: .text)

        XCTAssertLessThanOrEqual(item.listDisplayText.count, ClipboardItem.listDisplayCharacterLimit)
    }

    func testMatchesSearchFindsTextPastFiftyCharsAndSourceAppName() {
        let longText = String(repeating: "a", count: 80) + " needleInHaystack"
        let item = ClipboardItem(
            stringData: longText,
            type: .text,
            sourceAppBundleID: "com.apple.Safari",
            sourceAppName: "Safari"
        )

        XCTAssertTrue(item.matchesSearch("needleinhaystack"))
        XCTAssertTrue(item.matchesSearch("safari"))
        XCTAssertFalse(item.matchesSearch("nonexistent-token"))
    }

    func testLegacyClipboardItemDecodesWithoutSourceAppFields() throws {
        // Legacy persisted JSON written before sourceAppBundleID / sourceAppName existed.
        let legacyJSON = """
        {
            "type": "text",
            "timestamp": 725846400,
            "preview": "Legacy entry",
            "isPinned": false,
            "stringData": "Legacy entry with full string data preserved past fifty characters for display."
        }
        """

        let decoded = try JSONDecoder().decode(ClipboardItem.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.type, .text)
        XCTAssertNil(decoded.sourceAppBundleID)
        XCTAssertNil(decoded.sourceAppName)
        XCTAssertGreaterThan(decoded.listDisplayText.count, 50)
    }

    func testListDisplayTextEdgeCasesForWhitespaceAndLongURL() {
        let whitespaceOnly = ClipboardItem(stringData: "   \n\t  ", type: .text)
        XCTAssertEqual(whitespaceOnly.listDisplayText, whitespaceOnly.preview)

        let longURL = "https://example.com/" + String(repeating: "a", count: 500)
        let urlItem = ClipboardItem(stringData: longURL, type: .url)
        XCTAssertEqual(urlItem.listDisplayText.count, ClipboardItem.listDisplayCharacterLimit)
        XCTAssertTrue(urlItem.listDisplayText.hasPrefix("https://example.com/"))
    }

    @MainActor
    func testConfirmSelectionReturnsFalseWhenEmptyAndInvokesCopyCallbackWithoutTouchingPasteboard() {
        var copiedItems: [ClipboardItem] = []
        var shouldSucceed = true
        let model = ClipboardPanelNavigationModel(
            copyItem: { item in
                copiedItems.append(item)
                return shouldSucceed
            }
        )
        model.updateVisibleItems([])
        XCTAssertFalse(model.confirmSelection())
        XCTAssertTrue(copiedItems.isEmpty)

        let item = ClipboardItem(stringData: "Confirm me", type: .text)
        model.updateVisibleItems([item])
        XCTAssertTrue(model.confirmSelection())
        XCTAssertEqual(copiedItems.map(\.id), [item.id])

        // If the copy fails, confirmSelection returns false so the panel stays open.
        shouldSucceed = false
        XCTAssertFalse(model.confirmSelection())
    }

    func testFallbackSourceAppRequiresConfirmedActiveAppAcrossWindow() {
        // Same frontmost app observed across the poll window -> confirmed source.
        let sameApp = ClipboardManager.resolvedFallbackSourceApp(
            observedBundleID: "com.apple.Safari",
            frontmostBundleID: "com.apple.Safari",
            frontmostName: "Safari"
        )
        XCTAssertEqual(sameApp.bundleID, "com.apple.Safari")
        XCTAssertEqual(sameApp.name, "Safari")

        // App switched before poll fired -> uncertain attribution stays nil instead of blaming the new app.
        let switched = ClipboardManager.resolvedFallbackSourceApp(
            observedBundleID: "com.apple.Safari",
            frontmostBundleID: "com.apple.Terminal",
            frontmostName: "Terminal"
        )
        XCTAssertNil(switched.bundleID)
        XCTAssertNil(switched.name)

        // Pending copy flushed on app deactivation -> attributed to the confirmed deactivating app.
        let deactivated = ClipboardManager.resolvedFallbackSourceApp(
            observedBundleID: "com.apple.Safari",
            frontmostBundleID: "com.apple.Terminal",
            frontmostName: "Terminal",
            deactivatingBundleID: "com.apple.Safari",
            deactivatingName: "Safari"
        )
        XCTAssertEqual(deactivated.bundleID, "com.apple.Safari")
        XCTAssertEqual(deactivated.name, "Safari")

        // No prior baseline observation (e.g. catch-up after wake) -> uncertain attribution stays nil.
        let unknownBaseline = ClipboardManager.resolvedFallbackSourceApp(
            observedBundleID: nil,
            frontmostBundleID: "com.apple.Terminal",
            frontmostName: "Terminal"
        )
        XCTAssertNil(unknownBaseline.bundleID)
        XCTAssertNil(unknownBaseline.name)
    }
}
#endif
