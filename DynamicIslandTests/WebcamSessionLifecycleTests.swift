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
import AVFoundation
import XCTest
@testable import Atoll

final class WebcamSessionLifecycleTests: XCTestCase {

    // MARK: - None selection & camera resolution

    func testNoneCameraIDMatchesDefaultEmptyString() {
        XCTAssertEqual(WebcamSessionLifecycle.noneCameraID, "")
        XCTAssertTrue(WebcamSessionLifecycle.isNoneSelection(""))
        XCTAssertFalse(WebcamSessionLifecycle.isNoneSelection("facetime-hd"))
    }

    func testResolveCameraIDPrefersSelectedCameraAndFallsBackGracefully() {
        let cameras = ["builtin-cam", "external-cam"]

        XCTAssertEqual(
            WebcamSessionLifecycle.resolveCameraID(selectedCameraID: "external-cam", availableCameraIDs: cameras),
            "external-cam"
        )
        XCTAssertEqual(
            WebcamSessionLifecycle.resolveCameraID(selectedCameraID: "", availableCameraIDs: cameras),
            "builtin-cam"
        )
        XCTAssertEqual(
            WebcamSessionLifecycle.resolveCameraID(selectedCameraID: "disconnected-cam", availableCameraIDs: cameras),
            "builtin-cam"
        )
        XCTAssertNil(
            WebcamSessionLifecycle.resolveCameraID(selectedCameraID: "external-cam", availableCameraIDs: [])
        )
    }

    // MARK: - Settings camera picker behavior (Issue #1010)

    func testSelectingCameraInSettingsDoesNotStartSessionWhenPreviewIsHidden() {
        var lifecycle = WebcamSessionLifecycle()

        let action = lifecycle.handleCameraSelectionChange(
            selectedCameraID: "facetime-hd",
            isMirrorEnabled: true,
            isMinimalisticUIEnabled: false,
            isCameraAvailable: true
        )

        XCTAssertEqual(action, .none)
        XCTAssertFalse(lifecycle.isSessionActive)
        XCTAssertFalse(lifecycle.hasVisiblePreview)
    }

    func testSelectingNoneImmediatelyStopsActiveSessionEvenWhilePreviewIsVisible() {
        var lifecycle = WebcamSessionLifecycle()
        let previewToken = UUID()

        XCTAssertEqual(lifecycle.setPreviewVisible(true, token: previewToken), .none)
        guard case .start(let generation) = lifecycle.requestStart(
            isMirrorEnabled: true,
            isMinimalisticUIEnabled: false,
            isCameraAvailable: true
        ) else {
            return XCTFail("Expected capture session to start while preview is visible")
        }
        XCTAssertTrue(lifecycle.isCurrentGeneration(generation))

        let stopAction = lifecycle.handleCameraSelectionChange(
            selectedCameraID: WebcamSessionLifecycle.noneCameraID,
            isMirrorEnabled: true,
            isMinimalisticUIEnabled: false,
            isCameraAvailable: true
        )

        XCTAssertEqual(stopAction, .stop)
        XCTAssertFalse(lifecycle.isSessionActive)
        XCTAssertFalse(lifecycle.isCurrentGeneration(generation))
    }

    func testSwitchingCameraWhilePreviewVisibleAndIdleDoesNotAutoStart() {
        var lifecycle = WebcamSessionLifecycle()
        let previewToken = UUID()
        XCTAssertEqual(lifecycle.setPreviewVisible(true, token: previewToken), .none)

        let action = lifecycle.handleCameraSelectionChange(
            selectedCameraID: "external-cam",
            isMirrorEnabled: true,
            isMinimalisticUIEnabled: false,
            isCameraAvailable: true
        )

        XCTAssertEqual(action, .none)
        XCTAssertFalse(lifecycle.isSessionActive)
    }

    func testSwitchingCameraWhilePreviewVisibleAndActiveRestartsWithNewGeneration() {
        var lifecycle = WebcamSessionLifecycle()
        let previewToken = UUID()
        XCTAssertEqual(lifecycle.setPreviewVisible(true, token: previewToken), .none)

        guard case .start(let firstGeneration) = lifecycle.requestStart(
            isMirrorEnabled: true,
            isMinimalisticUIEnabled: false,
            isCameraAvailable: true
        ) else {
            return XCTFail("Expected initial session start")
        }

        guard case .restart(let secondGeneration) = lifecycle.handleCameraSelectionChange(
            selectedCameraID: "external-cam",
            isMirrorEnabled: true,
            isMinimalisticUIEnabled: false,
            isCameraAvailable: true
        ) else {
            return XCTFail("Expected active session to restart for newly selected camera")
        }

        XCTAssertNotEqual(firstGeneration, secondGeneration)
        XCTAssertFalse(lifecycle.isCurrentGeneration(firstGeneration))
        XCTAssertTrue(lifecycle.isCurrentGeneration(secondGeneration))
        XCTAssertTrue(lifecycle.isSessionActive)
    }

    // MARK: - Preview visibility & gating

    func testRequestStartRefusesWhenPreviewHiddenOrMirrorDisabledOrMinimalistic() {
        var lifecycle = WebcamSessionLifecycle()
        let previewToken = UUID()

        // No visible preview
        XCTAssertEqual(
            lifecycle.requestStart(isMirrorEnabled: true, isMinimalisticUIEnabled: false, isCameraAvailable: true),
            .none
        )
        XCTAssertFalse(lifecycle.isSessionActive)

        // Preview visible, but showMirror is disabled
        _ = lifecycle.setPreviewVisible(true, token: previewToken)
        XCTAssertEqual(
            lifecycle.requestStart(isMirrorEnabled: false, isMinimalisticUIEnabled: false, isCameraAvailable: true),
            .none
        )
        XCTAssertFalse(lifecycle.isSessionActive)

        // Preview visible, but minimalistic UI is enabled
        XCTAssertEqual(
            lifecycle.requestStart(isMirrorEnabled: true, isMinimalisticUIEnabled: true, isCameraAvailable: true),
            .none
        )
        XCTAssertFalse(lifecycle.isSessionActive)

        // Preview visible, but no camera available
        XCTAssertEqual(
            lifecycle.requestStart(isMirrorEnabled: true, isMinimalisticUIEnabled: false, isCameraAvailable: false),
            .none
        )
        XCTAssertFalse(lifecycle.isSessionActive)
    }

    func testClosingLastVisiblePreviewTearsDownCaptureSession() {
        var lifecycle = WebcamSessionLifecycle()
        let primaryScreen = UUID()
        let secondaryScreen = UUID()

        _ = lifecycle.setPreviewVisible(true, token: primaryScreen)
        _ = lifecycle.setPreviewVisible(true, token: secondaryScreen)

        guard case .start(let generation) = lifecycle.requestStart(
            isMirrorEnabled: true,
            isMinimalisticUIEnabled: false,
            isCameraAvailable: true
        ) else {
            return XCTFail("Expected capture session to start")
        }

        // Hiding one screen while another mirror preview remains visible keeps capture running.
        XCTAssertEqual(lifecycle.setPreviewVisible(false, token: primaryScreen), .none)
        XCTAssertTrue(lifecycle.isSessionActive)
        XCTAssertTrue(lifecycle.isCurrentGeneration(generation))

        // Hiding the final visible preview must tear down the session immediately.
        XCTAssertEqual(lifecycle.setPreviewVisible(false, token: secondaryScreen), .stop)
        XCTAssertFalse(lifecycle.isSessionActive)
        XCTAssertFalse(lifecycle.hasVisiblePreview)
        XCTAssertFalse(lifecycle.isCurrentGeneration(generation))
    }

    // MARK: - Toggle & Settings window teardown

    func testDisablingMirrorStopsActiveSession() {
        var lifecycle = WebcamSessionLifecycle()
        let previewToken = UUID()
        _ = lifecycle.setPreviewVisible(true, token: previewToken)
        _ = lifecycle.requestStart(isMirrorEnabled: true, isMinimalisticUIEnabled: false, isCameraAvailable: true)

        XCTAssertEqual(lifecycle.handleMirrorEnabledChange(true), .none)
        XCTAssertTrue(lifecycle.isSessionActive)

        XCTAssertEqual(lifecycle.handleMirrorEnabledChange(false), .stop)
        XCTAssertFalse(lifecycle.isSessionActive)
    }

    func testEnablingMinimalisticUIStopsActiveSession() {
        var lifecycle = WebcamSessionLifecycle()
        let previewToken = UUID()
        _ = lifecycle.setPreviewVisible(true, token: previewToken)
        _ = lifecycle.requestStart(isMirrorEnabled: true, isMinimalisticUIEnabled: false, isCameraAvailable: true)

        XCTAssertEqual(lifecycle.handleMinimalisticUIChange(false), .none)
        XCTAssertEqual(lifecycle.handleMinimalisticUIChange(true), .stop)
        XCTAssertFalse(lifecycle.isSessionActive)
    }

    func testClosingSettingsWindowTearsDownWhenNoPreviewIsVisible() {
        var lifecycle = WebcamSessionLifecycle()
        let previewToken = UUID()

        // Active with visible preview -> closing Settings leaves the visible notch preview alone.
        _ = lifecycle.setPreviewVisible(true, token: previewToken)
        _ = lifecycle.requestStart(isMirrorEnabled: true, isMinimalisticUIEnabled: false, isCameraAvailable: true)
        XCTAssertEqual(lifecycle.handleSettingsWindowClosed(), .none)
        XCTAssertTrue(lifecycle.isSessionActive)

        // Once preview is gone, closing Settings guarantees inactive state.
        XCTAssertEqual(lifecycle.setPreviewVisible(false, token: previewToken), .stop)
        XCTAssertEqual(lifecycle.handleSettingsWindowClosed(), .none)
        XCTAssertFalse(lifecycle.isSessionActive)
    }

    // MARK: - Generation invalidation (async race protection)

    func testStopInvalidatesInFlightGenerationAndPreventsStaleCompletionFromMutatingNewerSession() {
        var lifecycle = WebcamSessionLifecycle()
        let previewToken = UUID()
        _ = lifecycle.setPreviewVisible(true, token: previewToken)

        guard case .start(let firstGen) = lifecycle.requestStart(
            isMirrorEnabled: true,
            isMinimalisticUIEnabled: false,
            isCameraAvailable: true
        ) else {
            return XCTFail("Expected first start")
        }

        // Stop while firstGen setup is still in flight.
        XCTAssertEqual(lifecycle.requestStop(), .stop)
        XCTAssertFalse(lifecycle.isCurrentGeneration(firstGen))

        // Start a brand-new session before firstGen's failure callback returns.
        guard case .start(let secondGen) = lifecycle.requestStart(
            isMirrorEnabled: true,
            isMinimalisticUIEnabled: false,
            isCameraAvailable: true
        ) else {
            return XCTFail("Expected second start")
        }

        // Stale generation stop callback must not clear the newer active session.
        lifecycle.markSessionDidStop(generation: firstGen)
        XCTAssertTrue(lifecycle.isSessionActive)
        XCTAssertTrue(lifecycle.isCurrentGeneration(secondGen))

        // Current generation stop callback clears active state.
        lifecycle.markSessionDidStop(generation: secondGen)
        XCTAssertFalse(lifecycle.isSessionActive)
        XCTAssertFalse(lifecycle.isCurrentGeneration(secondGen))
    }

    func testMarkSessionDidStartAvoidsRedundantRestartWhenPickerSynchronizesFallbackCamera() {
        var lifecycle = WebcamSessionLifecycle()
        let previewToken = UUID()
        _ = lifecycle.setPreviewVisible(true, token: previewToken)

        guard case .start(let firstGen) = lifecycle.requestStart(
            isMirrorEnabled: true,
            isMinimalisticUIEnabled: false,
            isCameraAvailable: true
        ) else {
            return XCTFail("Expected initial session start")
        }

        // Simulate fallback camera startup synchronizing Defaults[.selectedCameraID] to "builtin-cam".
        lifecycle.markSessionDidStart(generation: firstGen, cameraID: "builtin-cam")
        XCTAssertEqual(lifecycle.activeCameraID, "builtin-cam")

        // Synchronizing the picker to the already-running camera must not trigger a redundant restart.
        let syncAction = lifecycle.handleCameraSelectionChange(
            selectedCameraID: "builtin-cam",
            isMirrorEnabled: true,
            isMinimalisticUIEnabled: false,
            isCameraAvailable: true
        )
        XCTAssertEqual(syncAction, .none)
        XCTAssertTrue(lifecycle.isCurrentGeneration(firstGen))

        // Switching to a different camera must still restart cleanly.
        guard case .restart(let secondGen) = lifecycle.handleCameraSelectionChange(
            selectedCameraID: "external-cam",
            isMirrorEnabled: true,
            isMinimalisticUIEnabled: false,
            isCameraAvailable: true
        ) else {
            return XCTFail("Expected restart when switching to a different camera")
        }
        XCTAssertNotEqual(firstGen, secondGen)
        XCTAssertEqual(lifecycle.activeCameraID, "external-cam")

        // Choosing "None" after fallback synchronization must stop and clear active camera state.
        let stopAction = lifecycle.handleCameraSelectionChange(
            selectedCameraID: WebcamSessionLifecycle.noneCameraID,
            isMirrorEnabled: true,
            isMinimalisticUIEnabled: false,
            isCameraAvailable: true
        )
        XCTAssertEqual(stopAction, .stop)
        XCTAssertFalse(lifecycle.isSessionActive)
        XCTAssertNil(lifecycle.activeCameraID)
    }

    func testFailedRestartClearsActiveStateAndAllowsSubsequentStart() {
        var lifecycle = WebcamSessionLifecycle()
        let previewToken = UUID()
        _ = lifecycle.setPreviewVisible(true, token: previewToken)

        guard case .start(let firstGen) = lifecycle.requestStart(
            isMirrorEnabled: true,
            isMinimalisticUIEnabled: false,
            isCameraAvailable: true
        ) else {
            return XCTFail("Expected initial start")
        }
        lifecycle.markSessionDidStart(generation: firstGen, cameraID: "camera-a")

        guard case .restart(let secondGen) = lifecycle.handleCameraSelectionChange(
            selectedCameraID: "camera-b",
            isMirrorEnabled: true,
            isMinimalisticUIEnabled: false,
            isCameraAvailable: true
        ) else {
            return XCTFail("Expected restart for camera-b")
        }

        // Simulate camera-b startRunning() failing without throwing.
        lifecycle.markSessionDidStop(generation: secondGen)
        XCTAssertFalse(lifecycle.isSessionActive)
        XCTAssertFalse(lifecycle.isCurrentGeneration(secondGen))
        XCTAssertNil(lifecycle.activeCameraID)

        // A later start request must succeed cleanly.
        guard case .start(let thirdGen) = lifecycle.requestStart(
            isMirrorEnabled: true,
            isMinimalisticUIEnabled: false,
            isCameraAvailable: true
        ) else {
            return XCTFail("Expected fresh start after failed restart")
        }
        XCTAssertNotEqual(secondGen, thirdGen)
        XCTAssertTrue(lifecycle.isCurrentGeneration(thirdGen))
    }

    func testShouldTearDownSessionProtectsNewerGenerationFromStaleStop() {
        XCTAssertFalse(
            WebcamSessionLifecycle.shouldTearDownSession(sessionGeneration: nil, stopGeneration: 1)
        )
        XCTAssertTrue(
            WebcamSessionLifecycle.shouldTearDownSession(sessionGeneration: 1, stopGeneration: 2)
        )
        XCTAssertTrue(
            WebcamSessionLifecycle.shouldTearDownSession(sessionGeneration: 2, stopGeneration: 2)
        )
        XCTAssertFalse(
            WebcamSessionLifecycle.shouldTearDownSession(sessionGeneration: 3, stopGeneration: 2)
        )
    }

    // MARK: - AppKit preview layer replacement & multi-display teardown

    @MainActor
    func testCameraPreviewLayerViewAttachReplacesLayerIdentityOnRestart() {
        let hostView = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 120))
        let firstLayer = AVCaptureVideoPreviewLayer()
        let replacementLayer = AVCaptureVideoPreviewLayer()

        CameraPreviewLayerView.attach(firstLayer, to: hostView)
        XCTAssertTrue(hostView.wantsLayer)
        XCTAssertTrue(hostView.layer === firstLayer)
        XCTAssertEqual(firstLayer.frame, hostView.bounds)

        hostView.frame = NSRect(x: 0, y: 0, width: 160, height: 160)
        CameraPreviewLayerView.attach(replacementLayer, to: hostView)
        XCTAssertTrue(hostView.wantsLayer)
        XCTAssertTrue(hostView.layer === replacementLayer)
        XCTAssertEqual(replacementLayer.videoGravity, .resizeAspectFill)
        XCTAssertEqual(replacementLayer.frame, hostView.bounds)
    }

    @MainActor
    func testDynamicIslandViewModelDeallocatesAndReleasesMirrorPreviewToken() {
        let manager = WebcamManager.shared
        weak var weakVM: DynamicIslandViewModel?

        autoreleasepool {
            let vm = DynamicIslandViewModel(screen: nil)
            weakVM = vm
            manager.setPreviewVisible(true, token: vm.mirrorPreviewToken)
            XCTAssertTrue(manager.hasVisiblePreview)
        }

        XCTAssertNil(weakVM, "DynamicIslandViewModel must not be kept alive by a Combine retain cycle")
        XCTAssertFalse(manager.hasVisiblePreview)
    }

    @MainActor
    func testMultiDisplayTeardownAndLockScreenReleaseAllMirrorPreviewTokens() {
        let manager = WebcamManager.shared
        let primaryVM = DynamicIslandViewModel(screen: nil)
        let externalVM = DynamicIslandViewModel(screen: nil)
        defer {
            primaryVM.destroy()
            externalVM.destroy()
        }

        manager.setPreviewVisible(true, token: primaryVM.mirrorPreviewToken)
        manager.setPreviewVisible(true, token: externalVM.mirrorPreviewToken)
        XCTAssertTrue(manager.hasVisiblePreview)

        // Removing the external display destroys its view model and withdraws its token.
        externalVM.destroy()
        XCTAssertTrue(manager.hasVisiblePreview)

        // Locking the screen closes the remaining display's view model and releases the last token.
        primaryVM.closeForLockScreen()
        XCTAssertFalse(manager.hasVisiblePreview)
    }

    // MARK: - WebcamManager guardrails (no hardware activation when preview hidden)

    func testWebcamManagerRefusesStartWhenPreviewIsNotVisible() {
        let manager = WebcamManager.shared
        XCTAssertFalse(manager.hasVisiblePreview)

        manager.startSession()
        drainMainRunLoop()

        XCTAssertFalse(manager.isSessionRunning)
        XCTAssertNil(manager.previewLayer)
    }

    func testWebcamManagerSettingsSelectionAndWindowCloseDoNotStartHiddenSession() {
        let manager = WebcamManager.shared
        XCTAssertFalse(manager.hasVisiblePreview)

        manager.handleCameraSelectionChange(to: "simulated-camera-id")
        manager.handleCameraSelectionChange(to: WebcamSessionLifecycle.noneCameraID)
        manager.handleSettingsWindowClosed()
        drainMainRunLoop()

        XCTAssertFalse(manager.isSessionRunning)
        XCTAssertNil(manager.previewLayer)
    }

    func testWebcamManagerPreviewTokenTracksVisibilityAndReleasesCleanly() {
        let manager = WebcamManager.shared
        let token = UUID()
        XCTAssertFalse(manager.hasVisiblePreview)

        manager.setPreviewVisible(true, token: token)
        XCTAssertTrue(manager.hasVisiblePreview)

        manager.setPreviewVisible(false, token: token)
        XCTAssertFalse(manager.hasVisiblePreview)
        XCTAssertFalse(manager.isSessionRunning)
    }

    private func drainMainRunLoop() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
}
