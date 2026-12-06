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
import Combine
import Defaults
import UniformTypeIdentifiers
import XCTest
@testable import Atoll

final class ClipboardPanelNavigationTests: XCTestCase {
    private let historyKey = "ClipboardHistory"
    private let pinnedKey = "ClipboardPinnedItems"
    private var originalPersistClipboardHistory = true
    private var originalHistory: Data?
    private var originalPinned: Data?
    private var temporaryDirectory: URL!

    override func setUp() {
        super.setUp()
        originalPersistClipboardHistory = Defaults[.persistClipboardHistory]
        originalHistory = UserDefaults.standard.data(forKey: historyKey)
        originalPinned = UserDefaults.standard.data(forKey: pinnedKey)

        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AtollClipboardNavTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(
            at: temporaryDirectory,
            withIntermediateDirectories: true
        )
        ClipboardManager.directoryOverride = temporaryDirectory
    }

    override func tearDown() {
        Defaults[.persistClipboardHistory] = originalPersistClipboardHistory
        restoreUserDefaultsData(originalHistory, forKey: historyKey)
        restoreUserDefaultsData(originalPinned, forKey: pinnedKey)

        ClipboardManager.directoryOverride = nil
        if let temporaryDirectory {
            try? FileManager.default.removeItem(at: temporaryDirectory)
        }
        temporaryDirectory = nil
        super.tearDown()
    }

    private func restoreUserDefaultsData(_ data: Data?, forKey key: String) {
        if let data {
            UserDefaults.standard.set(data, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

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

    // MARK: - Preview Dwell & Hover Bridge

    @MainActor
    private func waitForPreviewedItemID(
        on model: ClipboardPanelNavigationModel,
        toEqual expected: UUID?,
        timeout: TimeInterval = 1.0,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if model.previewedItemId == expected { return }
        let expectation = XCTestExpectation(
            description: "previewedItemId becomes \(String(describing: expected))"
        )
        var cancellable: AnyCancellable?
        cancellable = model.$previewedItemId
            .sink { value in
                if value == expected {
                    expectation.fulfill()
                }
            }
        defer { cancellable?.cancel() }
        wait(for: [expectation], timeout: timeout)
        XCTAssertEqual(model.previewedItemId, expected, file: file, line: line)
    }

    @MainActor
    private func assertPreviewedItemIDStays(
        on model: ClipboardPanelNavigationModel,
        equalTo expected: UUID?,
        for duration: TimeInterval,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(model.previewedItemId, expected, file: file, line: line)
        let unexpectedChange = XCTestExpectation(
            description: "previewedItemId remains \(String(describing: expected))"
        )
        unexpectedChange.isInverted = true
        var cancellable: AnyCancellable?
        cancellable = model.$previewedItemId
            .dropFirst()
            .sink { value in
                if value != expected {
                    unexpectedChange.fulfill()
                }
            }
        defer { cancellable?.cancel() }
        wait(for: [unexpectedChange], timeout: duration)
        XCTAssertEqual(model.previewedItemId, expected, file: file, line: line)
    }

    @MainActor
    func testPreviewDwellOpensAfterDelayAndSwitchesImmediatelyOnceVisible() {
        let model = ClipboardPanelNavigationModel(previewOpenDelay: 0.05, previewDismissGraceDelay: 0.05)
        let first = ClipboardItem(stringData: "First item", type: .text)
        let second = ClipboardItem(stringData: "Second item", type: .text)
        model.updateVisibleItems([first, second])

        model.setHoveredItem(first.id)
        XCTAssertNil(model.previewedItemId, "preview should wait for the dwell delay before opening")

        waitForPreviewedItemID(on: model, toEqual: first.id)

        // Once open, moving hover to another row should update immediately without re-waiting.
        model.setHoveredItem(second.id)
        XCTAssertEqual(model.previewedItemId, second.id)
    }

    @MainActor
    func testPreviewHoverBridgeKeepsPreviewOpenWhileHoveringPreviewPanel() {
        let model = ClipboardPanelNavigationModel(previewOpenDelay: 0, previewDismissGraceDelay: 0.05)
        let item = ClipboardItem(stringData: "Inspect me", type: .text)
        model.updateVisibleItems([item])

        model.setHoveredItem(item.id)
        XCTAssertEqual(model.previewedItemId, item.id)

        // Pointer leaves row to cross the gap into the preview panel.
        model.setHoveredItem(nil)
        model.setPreviewPanelHovered(true)
        assertPreviewedItemIDStays(on: model, equalTo: item.id, for: 0.15)

        // Pointer leaves preview panel while not hovering any row -> dismisses after grace period.
        model.setPreviewPanelHovered(false)
        waitForPreviewedItemID(on: model, toEqual: nil)
    }

    @MainActor
    func testPreviewKeyboardNavigationTriggersPreviewAndAdvancesOnRemoval() {
        let model = ClipboardPanelNavigationModel(previewOpenDelay: 0, previewDismissGraceDelay: 0)
        let first = ClipboardItem(stringData: "One", type: .text)
        let second = ClipboardItem(stringData: "Two", type: .text)
        let third = ClipboardItem(stringData: "Three", type: .text)
        model.updateVisibleItems([first, second, third])

        model.move(.down)
        XCTAssertEqual(model.selectedItemId, second.id)
        XCTAssertEqual(model.previewedItemId, second.id)

        // Removing the keyboard-previewed item advances to the next selected item.
        model.updateVisibleItems([first, third])
        XCTAssertEqual(model.selectedItemId, first.id)
        XCTAssertEqual(model.previewedItemId, first.id)

        // Emptying the list closes the preview cleanly.
        model.updateVisibleItems([])
        XCTAssertNil(model.previewedItemId)
    }

    // MARK: - Text Wrapping, Search & Codable Compatibility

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
        XCTAssertTrue(item.isFullPreviewTruncated)
        XCTAssertEqual(item.fullPreviewText.count, ClipboardItem.fullPreviewCharacterLimit)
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
            "stringData": "Legacy entry with full string data preserved past fifty characters for wrapping."
        }
        """

        let decoded = try JSONDecoder().decode(ClipboardItem.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.type, .text)
        XCTAssertNil(decoded.sourceAppBundleID)
        XCTAssertNil(decoded.sourceAppName)
        XCTAssertNil(decoded.contentHash)
        XCTAssertGreaterThan(decoded.listDisplayText.count, 50)
    }

    func testClipboardItemPreservesStableIDAcrossCodableRoundTrip() throws {
        let original = ClipboardItem(
            stringData: "Round-trip identity check",
            type: .text,
            sourceAppBundleID: "com.apple.Safari",
            sourceAppName: "Safari"
        )

        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ClipboardItem.self, from: encoded)

        XCTAssertEqual(decoded.id, original.id)
        XCTAssertEqual(decoded.sourceAppBundleID, "com.apple.Safari")
        XCTAssertEqual(decoded.sourceAppName, "Safari")
    }

    func testEnclosingAppInfoResolvesNestedHelperBundleToTopLevelApp() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AtollEnclosingAppTest-\(UUID().uuidString)")
        let outerApp = root.appendingPathComponent("SampleHost.app")
        let outerContents = outerApp.appendingPathComponent("Contents")
        let nestedHelper = outerContents
            .appendingPathComponent("Frameworks")
            .appendingPathComponent("SampleHost Helper (Renderer).app")
        try FileManager.default.createDirectory(at: nestedHelper, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.example.samplehost",
            "CFBundleDisplayName": "Sample Host"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: outerContents.appendingPathComponent("Info.plist"))

        let resolved = ClipboardManager.enclosingAppInfo(for: nestedHelper)
        XCTAssertEqual(resolved?.bundleID, "com.example.samplehost")
        XCTAssertEqual(resolved?.name, "Sample Host")
    }

    func testIgnoredSourceBundleIDsIncludeSystemScreenshotProcesses() {
        XCTAssertTrue(ClipboardManager.ignoredSourceBundleIDs.contains("com.apple.screencaptureui"))
        XCTAssertTrue(ClipboardManager.ignoredSourceBundleIDs.contains("com.apple.dock"))
        XCTAssertFalse(ClipboardManager.ignoredSourceBundleIDs.contains("com.apple.Safari"))
    }

    func testListDisplayTextEdgeCasesForWhitespaceAndLongURL() {
        let whitespaceOnly = ClipboardItem(stringData: "   \n\t  ", type: .text)
        XCTAssertEqual(whitespaceOnly.listDisplayText, whitespaceOnly.preview)

        let longURL = "https://example.com/" + String(repeating: "a", count: 500)
        let urlItem = ClipboardItem(stringData: longURL, type: .url)
        XCTAssertEqual(urlItem.listDisplayText.count, ClipboardItem.listDisplayCharacterLimit)
        XCTAssertTrue(urlItem.listDisplayText.hasPrefix("https://example.com/"))
    }

    func testFullPreviewTextTrimsOuterWhitespaceAndCollapsesBlankLines() {
        let webCopy = "\n\n\n   \n  AI Mode   \n\n\n\n\n   \nGoogle offered in: हिन्दी   \n\n\n"
        let item = ClipboardItem(stringData: webCopy, type: .text)
        XCTAssertEqual(item.fullPreviewText, "AI Mode\n\nGoogle offered in: हिन्दी")
        // Original stringData must remain untouched for lossless pasting.
        XCTAssertEqual(item.stringData, webCopy)

        let indentedCode = "\n\nfunc greet() {\n    let msg = \"hi\"   \n\n\n\n    print(msg)\n}\n\n"
        XCTAssertEqual(
            ClipboardItem.normalizeForFullPreview(indentedCode),
            "func greet() {\n    let msg = \"hi\"\n\n    print(msg)\n}"
        )

        let whitespaceOnly = ClipboardItem(stringData: "   \n\t  ", type: .text)
        XCTAssertEqual(whitespaceOnly.fullPreviewText, "   \n\t  ")

        // Trimming leading whitespace below the cap must not report truncation.
        let paddedShort = String(repeating: " ", count: ClipboardItem.fullPreviewCharacterLimit + 10) + "hello"
        let paddedContent = ClipboardItem.fullPreviewRepresentation(for: paddedShort)
        XCTAssertEqual(paddedContent.text, "hello")
        XCTAssertFalse(paddedContent.isTruncated)
        XCTAssertEqual(paddedContent.totalCharacterCount, 5)

        // A single line longer than maxLength truncates cleanly to the budget.
        let longLine = String(repeating: "a", count: 500)
        let truncated = ClipboardItem.fullPreviewRepresentation(for: longLine, maxLength: 100)
        XCTAssertEqual(truncated.text.count, 100)
        XCTAssertTrue(truncated.isTruncated)
        XCTAssertEqual(truncated.totalCharacterCount, 500)
    }

    func testPreviewTextStatsSummaryHandlesSingleMultiLineAndEmptyStrings() {
        XCTAssertEqual(ClipboardPreviewPanel.textStatsSummary(for: ""), "0 chars · 0 words")
        XCTAssertEqual(ClipboardPreviewPanel.textStatsSummary(for: "   \t  "), "6 chars · 0 words")
        XCTAssertEqual(ClipboardPreviewPanel.textStatsSummary(for: "Hello Swift world"), "17 chars · 3 words")
        XCTAssertEqual(
            ClipboardPreviewPanel.textStatsSummary(for: "Line one\nLine two\nLine three"),
            "28 chars · 6 words · 3 lines"
        )
        // Extended grapheme clusters count as one character each (using singular labels for 1).
        XCTAssertEqual(ClipboardPreviewPanel.textStatsSummary(for: "🇺🇸"), "1 char · 1 word")
        XCTAssertEqual(ClipboardPreviewPanel.textStatsSummary(for: "e\u{0301}"), "1 char · 1 word")
        // Standalone CR and CRLF each count as one line break.
        XCTAssertEqual(ClipboardPreviewPanel.textStatsSummary(for: "first\rsecond"), "12 chars · 2 words · 2 lines")
        XCTAssertEqual(ClipboardPreviewPanel.textStatsSummary(for: "first\r\nsecond"), "12 chars · 2 words · 2 lines")
    }

    func testPreviewColorParsingSupportsHexAndRGB() {
        XCTAssertNotNil(ClipboardPreviewPanel.parsedColor(from: "#FF0000"))
        XCTAssertNotNil(ClipboardPreviewPanel.parsedColor(from: "#0f8"))
        XCTAssertNotNil(ClipboardPreviewPanel.parsedColor(from: "#0A84FFCC"))
        XCTAssertNotNil(ClipboardPreviewPanel.parsedColor(from: "rgb(10, 20, 30)"))
        XCTAssertNotNil(ClipboardPreviewPanel.parsedColor(from: "rgba(10, 20, 30, 0.5)"))
        XCTAssertNil(ClipboardPreviewPanel.parsedColor(from: "Not a color"))
        XCTAssertNil(ClipboardPreviewPanel.parsedColor(from: "#GGGGGG"))
    }

    func testPreviewFrameNarrowsToAvoidCoveringMainPanelOnCompactDisplay() {
        let visible = NSRect(x: 0, y: 0, width: 1024, height: 768)
        let centeredMain = NSRect(x: 322, y: 150, width: 380, height: 480)
        let preview = ClipboardPreviewPanel.frame(
            beside: centeredMain,
            previewSize: NSSize(width: 360, height: 480),
            within: visible,
            gap: 8
        )
        XCTAssertTrue(visible.contains(preview), "preview must stay inside visible frame")
        XCTAssertFalse(preview.intersects(centeredMain), "preview must not overlap the main panel when narrowed width fits")
        XCTAssertGreaterThanOrEqual(preview.width, ClipboardPreviewPanel.minimumPreviewWidth)
    }

    func testDragItemProviderSupportsPersistedInMemoryAndMultiFileItems() throws {
        let png = makeTestPNG(width: 24, height: 24, color: .systemGreen)

        // Session-only in-memory image (no disk file) should produce a PNG drag provider
        // without toggling global persistence settings.
        var memImage = ClipboardItem(imageData: png)
        memImage.imageFileName = nil
        ClipboardItem.storeInMemoryImage(png, for: memImage.id)
        let memProvider = memImage.dragItemProvider()
        XCTAssertTrue(memProvider.hasItemConformingToTypeIdentifier(UTType.png.identifier))

        // Persisted on-disk image (in the isolated temporary directory) should also produce a PNG drag provider.
        var persistedImage = ClipboardItem(imageData: png)
        let persistedFileName = "test_drag_\(persistedImage.id.uuidString).png"
        try png.write(to: ClipboardManager.clipboardDataDirectory.appendingPathComponent(persistedFileName))
        persistedImage.imageFileName = persistedFileName
        let persistedProvider = persistedImage.dragItemProvider()
        XCTAssertTrue(persistedProvider.hasItemConformingToTypeIdentifier(UTType.png.identifier))

        // Image whose backing file is missing and has no in-memory bytes must fall back to preview text.
        let missingJSON = """
        {
            "type": "image",
            "timestamp": 725846400,
            "preview": "Image (missing)",
            "isPinned": false,
            "imageFileName": "does_not_exist_\(UUID().uuidString).png"
        }
        """
        let missingImage = try JSONDecoder().decode(ClipboardItem.self, from: Data(missingJSON.utf8))
        let missingProvider = missingImage.dragItemProvider()
        XCTAssertFalse(missingProvider.hasItemConformingToTypeIdentifier(UTType.png.identifier))
        XCTAssertTrue(missingProvider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier))

        // Multi-file entries remain marked non-draggable.
        let multiFile = ClipboardItem(fileURLs: ["file:///tmp/a.txt", "file:///tmp/b.txt"])
        XCTAssertTrue(multiFile.isMultiFile)
        let singleFile = ClipboardItem(fileURLs: ["file:///tmp/a.txt"])
        XCTAssertFalse(singleFile.isMultiFile)
    }

    @MainActor
    func testConfirmSelectionReturnsFalseWhenEmptyAndInvokesCopyCallbackWithoutTouchingPasteboard() {
        var copiedItems: [ClipboardItem] = []
        var shouldSucceed = true
        let model = ClipboardPanelNavigationModel(
            previewOpenDelay: 0,
            previewDismissGraceDelay: 0,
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

    @MainActor
    func testHoverToKeyboardTriggerSwitchReplacesPendingDwellWork() {
        let model = ClipboardPanelNavigationModel(previewOpenDelay: 0.05, previewDismissGraceDelay: 0.05)
        let onlyItem = ClipboardItem(stringData: "Only item", type: .text)
        model.updateVisibleItems([onlyItem])

        model.setHoveredItem(onlyItem.id)
        model.move(.down) // Switches trigger to .keyboard for the same item ID.
        model.setHoveredItem(nil) // Pointer leaves before dwell fires.

        waitForPreviewedItemID(on: model, toEqual: onlyItem.id)
    }

    func testDragLeaseKeepsEvictedImageFileAliveUntilLazyMaterializationFinishes() throws {
        let png = makeTestPNG(width: 24, height: 24, color: .systemOrange)
        var item = ClipboardItem(imageData: png)
        let fileName = "leased_drag_\(item.id.uuidString).png"
        let backingURL = ClipboardManager.clipboardDataDirectory.appendingPathComponent(fileName)
        try png.write(to: backingURL)
        item.imageFileName = fileName

        // Creating the drag provider acquires a lease without eagerly copying to temp storage.
        let provider = item.dragItemProvider()

        // Evict the backing file via the lease-aware removal path while the drag is still in flight.
        ClipboardItem.removeImageFileIfUnleased(at: backingURL)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: backingURL.path),
            "backing file must stay alive until the lazy drag provider materializes or releases"
        )

        let materialized = XCTestExpectation(description: "lazy drag materialization succeeds after eviction")
        var loadedData: Data?
        provider.loadFileRepresentation(forTypeIdentifier: UTType.png.identifier) { url, error in
            XCTAssertNil(error)
            if let url {
                loadedData = try? Data(contentsOf: url)
            }
            materialized.fulfill()
        }
        wait(for: [materialized], timeout: 2.0)

        XCTAssertEqual(loadedData, png)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: backingURL.path),
            "deferred deletion must remove the evicted backing file once materialization finishes"
        )
    }

    // MARK: - Performance Optimizations Regression Tests

    func testImageContentHashDeduplicatesWithoutDiskRead() {
        let pngA = makeTestPNG(width: 32, height: 32, color: .systemBlue)
        let pngB = makeTestPNG(width: 32, height: 32, color: .systemRed)

        let item1 = ClipboardItem(imageData: pngA)
        let item2 = ClipboardItem(imageData: pngA)
        let item3 = ClipboardItem(imageData: pngB)
        defer {
            for item in [item1, item2, item3] {
                if let fileName = item.imageFileName {
                    try? FileManager.default.removeItem(
                        at: ClipboardManager.clipboardDataDirectory.appendingPathComponent(fileName)
                    )
                }
            }
        }

        XCTAssertNotNil(item1.contentHash)
        XCTAssertEqual(item1.contentHash, item2.contentHash)
        XCTAssertNotEqual(item1.contentHash, item3.contentHash)
        XCTAssertTrue(ClipboardManager.shared.isSameContent(item1, item2))
        XCTAssertFalse(ClipboardManager.shared.isSameContent(item1, item3))
    }

    func testEncodeAsPNGConvertsTIFFPayloadToCompactPNG() throws {
        let image = NSImage(size: NSSize(width: 64, height: 64))
        image.lockFocus()
        NSColor.systemTeal.drawSwatch(in: NSRect(x: 0, y: 0, width: 64, height: 64))
        image.unlockFocus()
        let tiff = try XCTUnwrap(image.tiffRepresentation)

        let png = try XCTUnwrap(ClipboardManager.encodeAsPNG(tiff))
        XCTAssertEqual(Array(png.prefix(4)), [0x89, 0x50, 0x4E, 0x47], "output must start with PNG magic header")
        XCTAssertLessThan(png.count, tiff.count)
    }

    func testClipboardImageCacheDownsamplesCachesAndPrunes() async {
        let cache = ClipboardImageCache()
        let png = makeTestPNG(width: 1200, height: 800, color: .systemIndigo)
        let item = ClipboardItem(imageData: png)
        defer {
            if let fileName = item.imageFileName {
                try? FileManager.default.removeItem(
                    at: ClipboardManager.clipboardDataDirectory.appendingPathComponent(fileName)
                )
            }
        }

        let thumb = await cache.loadThumbnail(for: item)
        XCTAssertNotNil(thumb)
        XCTAssertLessThanOrEqual(max(thumb?.size.width ?? 0, thumb?.size.height ?? 0), CGFloat(ClipboardImageCache.thumbnailMaxPixelSize))

        // Warm synchronous lookup must hit cache immediately.
        XCTAssertNotNil(
            cache.cachedImage(
                for: item.id,
                maxPixelSize: ClipboardImageCache.thumbnailMaxPixelSize
            )
        )

        // Pruning drops the cached thumbnail in the isolated cache without touching shared cache entries.
        cache.prune(keeping: [])
        XCTAssertNil(
            cache.cachedImage(
                for: item.id,
                maxPixelSize: ClipboardImageCache.thumbnailMaxPixelSize
            )
        )
    }

    private func makeTestPNG(width: Int, height: Int, color: NSColor) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.drawSwatch(in: NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }
}
#endif
