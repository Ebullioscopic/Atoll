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

    func testMicrophoneMonitorIgnoresProcessTapOnlyProcesses() {
        XCTAssertFalse(
            MicrophoneMonitor.isProcessCapturingMicrophone(
                isRunningInput: true,
                isOwnProcess: false,
                inputDevices: []
            )
        )
    }

    func testMicrophoneMonitorIgnoresTapOnlyAggregateDevices() {
        XCTAssertFalse(
            MicrophoneMonitor.isProcessCapturingMicrophone(
                isRunningInput: true,
                isOwnProcess: false,
                inputDevices: [101],
                isMicrophoneDevice: { _ in false }
            )
        )
    }

    func testMicrophoneMonitorDetectsRealMicrophoneCapture() {
        XCTAssertTrue(
            MicrophoneMonitor.isProcessCapturingMicrophone(
                isRunningInput: true,
                isOwnProcess: false,
                inputDevices: [88],
                isMicrophoneDevice: { $0 == 88 }
            )
        )
    }

    func testMicrophoneMonitorFallsBackWhenInputDeviceQueryFails() {
        XCTAssertTrue(
            MicrophoneMonitor.isProcessCapturingMicrophone(
                isRunningInput: true,
                isOwnProcess: false,
                inputDevices: nil
            )
        )
    }

    func testMicrophoneMonitorIgnoresOwnProcessAndInactiveProcesses() {
        XCTAssertFalse(
            MicrophoneMonitor.isProcessCapturingMicrophone(
                isRunningInput: true,
                isOwnProcess: true,
                inputDevices: [88]
            )
        )
        XCTAssertFalse(
            MicrophoneMonitor.isProcessCapturingMicrophone(
                isRunningInput: false,
                isOwnProcess: false,
                inputDevices: [88]
            )
        )
    }

    func testTapBackedAggregateFallsBackWhenNestedQueriesFail() {
        XCTAssertTrue(
            MicrophoneMonitor.tapBackedAggregateHasMicrophoneInput(
                subDevices: nil,
                subDeviceHasInputChannels: { _ in false }
            )
        )
        XCTAssertTrue(
            MicrophoneMonitor.tapBackedAggregateHasMicrophoneInput(
                subDevices: [81, 88],
                subDeviceHasInputChannels: { $0 == 88 ? nil : false }
            )
        )
    }

    func testTapBackedAggregateExcludesConfirmedOutputOnlySubdevices() {
        XCTAssertFalse(
            MicrophoneMonitor.tapBackedAggregateHasMicrophoneInput(
                subDevices: [],
                subDeviceHasInputChannels: { _ in true }
            )
        )
        XCTAssertFalse(
            MicrophoneMonitor.tapBackedAggregateHasMicrophoneInput(
                subDevices: [81],
                subDeviceHasInputChannels: { _ in false }
            )
        )
    }
}
