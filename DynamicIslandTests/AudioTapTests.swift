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

final class AudioTapTests: XCTestCase {
    private let targets = [
        "com.apple.Music",
        "com.spotify.client",
        "com.tidal.desktop",
    ]

    func testMatchesMainApplicationAudioProcess() {
        XCTAssertEqual(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "com.tidal.desktop",
                among: targets
            ),
            "com.tidal.desktop"
        )
    }

    func testMatchesSafariWebKitGPUHelperProcess() {
        XCTAssertEqual(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "com.apple.WebKit.GPU",
                among: AudioTap.targetBundleIDs
            ),
            "com.apple.Safari"
        )
        XCTAssertEqual(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "COM.APPLE.WEBKIT.GPU",
                among: AudioTap.targetBundleIDs,
                runningBundleIdentifiers: ["COM.APPLE.SAFARI"]
            ),
            "com.apple.Safari"
        )
    }

    func testDoesNotMatchSafariWebKitGPUWhenSafariIsNotRunning() {
        XCTAssertNil(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "com.apple.WebKit.GPU",
                among: AudioTap.targetBundleIDs,
                runningBundleIdentifiers: ["com.apple.mail", "com.google.Chrome"]
            )
        )
        XCTAssertNil(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "com.apple.WebKit.GPU",
                among: AudioTap.targetBundleIDs,
                runningBundleIdentifiers: []
            )
        )
    }

    func testDoesNotMatchSafariWebKitGPUForNonSafariTargets() {
        XCTAssertNil(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "com.apple.WebKit.GPU",
                among: targets
            )
        )
    }

    func testMatchesChromeAndHelpersInConfiguredTargets() {
        XCTAssertEqual(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "com.google.Chrome",
                among: AudioTap.targetBundleIDs
            ),
            "com.google.Chrome"
        )
        XCTAssertEqual(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "com.google.Chrome.helper",
                among: AudioTap.targetBundleIDs,
                runningBundleIdentifiers: []
            ),
            "com.google.Chrome"
        )
        XCTAssertEqual(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "com.google.Chrome.helper.renderer",
                among: AudioTap.targetBundleIDs
            ),
            "com.google.Chrome"
        )
        XCTAssertEqual(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "COM.GOOGLE.CHROME.HELPER",
                among: AudioTap.targetBundleIDs
            ),
            "com.google.Chrome"
        )
    }

    func testDoesNotMatchBrowserHelperLookalikesOrWebContent() {
        XCTAssertNil(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "com.google.Chromeish",
                among: AudioTap.targetBundleIDs
            )
        )
        XCTAssertNil(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "com.apple.WebKit.GPU.other",
                among: AudioTap.targetBundleIDs
            )
        )
        XCTAssertNil(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "com.apple.WebKit.WebContent",
                among: AudioTap.targetBundleIDs
            )
        )
        XCTAssertNil(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "",
                among: AudioTap.targetBundleIDs
            )
        )
    }

    func testEmptyTargetStringDoesNotMatchEmptyOrDottedProcessIdentifier() {
        XCTAssertNil(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "",
                among: [""]
            )
        )
        XCTAssertNil(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: ".foo",
                among: [""]
            )
        )
    }

    func testIsTargetApplicationMatchesOnlyTopLevelTargetApps() {
        XCTAssertTrue(
            AudioTapTargetMatcher.isTargetApplication(
                "com.apple.Safari",
                among: AudioTap.targetBundleIDs
            )
        )
        XCTAssertTrue(
            AudioTapTargetMatcher.isTargetApplication(
                "com.google.Chrome",
                among: AudioTap.targetBundleIDs
            )
        )
        XCTAssertTrue(
            AudioTapTargetMatcher.isTargetApplication(
                "COM.GOOGLE.CHROME",
                among: AudioTap.targetBundleIDs
            )
        )
        XCTAssertTrue(
            AudioTapTargetMatcher.isTargetApplication(
                "COM.APPLE.MUSIC",
                among: AudioTap.targetBundleIDs
            )
        )
        XCTAssertFalse(
            AudioTapTargetMatcher.isTargetApplication(
                "com.apple.WebKit.GPU",
                among: AudioTap.targetBundleIDs
            )
        )
        XCTAssertFalse(
            AudioTapTargetMatcher.isTargetApplication(
                "com.google.Chrome.helper",
                among: AudioTap.targetBundleIDs
            )
        )
        XCTAssertFalse(
            AudioTapTargetMatcher.isTargetApplication(
                "com.google.Chrome.helper.renderer",
                among: AudioTap.targetBundleIDs
            )
        )
        XCTAssertFalse(
            AudioTapTargetMatcher.isTargetApplication(
                "com.google.Chrome.framework.AlertNotificationService",
                among: AudioTap.targetBundleIDs
            )
        )
        XCTAssertFalse(
            AudioTapTargetMatcher.isTargetApplication(
                "com.tidal.desktop.player",
                among: AudioTap.targetBundleIDs
            )
        )
        XCTAssertFalse(
            AudioTapTargetMatcher.isTargetApplication(
                "",
                among: AudioTap.targetBundleIDs
            )
        )
        XCTAssertFalse(
            AudioTapTargetMatcher.isTargetApplication(
                "com.example.video-player",
                among: AudioTap.targetBundleIDs
            )
        )
        XCTAssertFalse(
            AudioTapTargetMatcher.isTargetApplication(
                "",
                among: [""]
            )
        )
        XCTAssertFalse(
            AudioTapTargetMatcher.isTargetApplication(
                ".foo",
                among: [""]
            )
        )
    }

    func testNormalizedTargetsFastPathMatchesExpectedTargets() {
        let normalizedTargets = AudioTapTargetMatcher.NormalizedTargets(AudioTap.targetBundleIDs)
        XCTAssertEqual(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "com.apple.WebKit.GPU",
                among: normalizedTargets,
                normalizedRunningBundleIdentifiers: ["com.apple.safari"]
            ),
            "com.apple.Safari"
        )
        XCTAssertNil(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "com.apple.WebKit.GPU",
                among: normalizedTargets,
                normalizedRunningBundleIdentifiers: ["com.apple.mail"]
            )
        )
        XCTAssertEqual(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "com.google.Chrome.helper",
                among: normalizedTargets,
                normalizedRunningBundleIdentifiers: []
            ),
            "com.google.Chrome"
        )
    }

    func testMatchesNestedPlayerAudioProcess() {
        XCTAssertEqual(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "com.tidal.desktop.player",
                among: targets
            ),
            "com.tidal.desktop"
        )
    }

    func testMatchesBundleIdentifiersCaseInsensitively() {
        XCTAssertEqual(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "COM.APPLE.MUSIC",
                among: targets
            ),
            "com.apple.Music"
        )
    }

    func testDoesNotMatchLookalikeBundleIdentifier() {
        XCTAssertNil(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "com.tidal.desktopish.player",
                among: targets
            )
        )
    }

    func testDoesNotMatchUnrelatedAudioProcess() {
        XCTAssertNil(
            AudioTapTargetMatcher.targetBundleIdentifier(
                for: "com.example.video-player",
                among: targets
            )
        )
    }

    func testTidalPreservationRecognizesBrowsers() {
        XCTAssertTrue(TidalController.isBrowserSource("com.google.Chrome"))
        XCTAssertTrue(TidalController.isBrowserSource("com.apple.Safari.WebContent"))
    }

    func testTidalPreservationDoesNotRecognizeOtherMusicApps() {
        XCTAssertFalse(TidalController.isBrowserSource("com.spotify.client"))
        XCTAssertFalse(TidalController.isBrowserSource("com.apple.Music"))
    }
}
