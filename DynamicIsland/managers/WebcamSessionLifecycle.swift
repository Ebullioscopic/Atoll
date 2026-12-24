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

import Foundation

/// Action produced by ``WebcamSessionLifecycle`` transitions so ``WebcamManager``
/// can keep `AVCaptureSession` strictly scoped to visible mirror previews.
enum WebcamSessionAction: Equatable {
    case none
    case start(generation: UInt64)
    case restart(generation: UInt64)
    case stop
}

/// Pure state machine governing when the mirror camera capture session is allowed
/// to start, restart, or must be torn down.
///
/// Tracks visible mirror preview tokens and a monotonic session generation so
/// in-flight async setup from an earlier request cannot start a zombie session
/// after the preview disappears, the Settings window closes, or the user reverts
/// Mirror Camera to "None" (`""`).
struct WebcamSessionLifecycle {
    /// Stored preference value representing the unselected ("None") state.
    static let noneCameraID = ""

    /// Active mirror preview surfaces currently visible on screen.
    private(set) var visiblePreviewTokens: Set<UUID> = []

    /// Whether a capture session is currently requested (configuring or running).
    private(set) var isSessionActive: Bool = false

    /// Monotonic token incremented on every start, restart, or stop to invalidate
    /// in-flight async work from earlier sessions.
    private(set) var generation: UInt64 = 0

    /// Camera ID currently running or being configured for the active session.
    private(set) var activeCameraID: String?

    var hasVisiblePreview: Bool {
        !visiblePreviewTokens.isEmpty
    }

    static func isNoneSelection(_ cameraID: String) -> Bool {
        cameraID.isEmpty
    }

    /// Returns `true` when an existing capture session created at `sessionGeneration`
    /// is owned by (or older than) a stop recorded at `stopGeneration`, ensuring a
    /// stale queued stop never tears down a session started by a newer generation.
    static func shouldTearDownSession(sessionGeneration: UInt64?, stopGeneration: UInt64) -> Bool {
        guard let sessionGeneration else { return false }
        return Int64(bitPattern: stopGeneration &- sessionGeneration) >= 0
    }

    /// Picks the configured camera if connected, otherwise falls back to the first
    /// available camera when capture is explicitly requested from a visible preview.
    static func resolveCameraID(selectedCameraID: String, availableCameraIDs: [String]) -> String? {
        guard !availableCameraIDs.isEmpty else { return nil }
        if !selectedCameraID.isEmpty,
           let matched = availableCameraIDs.first(where: { $0 == selectedCameraID }) {
            return matched
        }
        return availableCameraIDs.first
    }

    func canStartSession(
        isMirrorEnabled: Bool,
        isMinimalisticUIEnabled: Bool,
        isCameraAvailable: Bool
    ) -> Bool {
        isMirrorEnabled && !isMinimalisticUIEnabled && isCameraAvailable && hasVisiblePreview
    }

    /// Requests starting the capture session. Refuses to start when no mirror
    /// preview is visible or the mirror feature is disabled.
    mutating func requestStart(
        isMirrorEnabled: Bool,
        isMinimalisticUIEnabled: Bool,
        isCameraAvailable: Bool
    ) -> WebcamSessionAction {
        guard canStartSession(
            isMirrorEnabled: isMirrorEnabled,
            isMinimalisticUIEnabled: isMinimalisticUIEnabled,
            isCameraAvailable: isCameraAvailable
        ) else {
            return requestStop()
        }

        if isSessionActive {
            return .none
        }

        generation &+= 1
        isSessionActive = true
        activeCameraID = nil
        return .start(generation: generation)
    }

    /// Unconditionally invalidates the current generation and requests teardown
    /// if a session was active.
    mutating func requestStop() -> WebcamSessionAction {
        let wasActive = isSessionActive
        generation &+= 1
        isSessionActive = false
        activeCameraID = nil
        return wasActive ? .stop : .none
    }

    /// Updates visibility for a single mirror preview surface. When the last
    /// visible preview disappears, any active capture session is stopped.
    mutating func setPreviewVisible(_ isVisible: Bool, token: UUID) -> WebcamSessionAction {
        if isVisible {
            visiblePreviewTokens.insert(token)
            return .none
        }

        visiblePreviewTokens.remove(token)
        if !hasVisiblePreview {
            return requestStop()
        }
        return .none
    }

    /// Handles changes to `selectedCameraID` from Settings.
    ///
    /// - Selecting "None" (`""`) immediately stops and releases any capture session.
    /// - Selecting a camera never starts capture on its own; it only restarts an
    ///   already-active session while a mirror preview is currently visible.
    mutating func handleCameraSelectionChange(
        selectedCameraID: String,
        isMirrorEnabled: Bool,
        isMinimalisticUIEnabled: Bool,
        isCameraAvailable: Bool
    ) -> WebcamSessionAction {
        if Self.isNoneSelection(selectedCameraID) {
            return requestStop()
        }

        guard canStartSession(
            isMirrorEnabled: isMirrorEnabled,
            isMinimalisticUIEnabled: isMinimalisticUIEnabled,
            isCameraAvailable: isCameraAvailable
        ) else {
            return requestStop()
        }

        guard isSessionActive else {
            return .none
        }

        if activeCameraID == selectedCameraID {
            return .none
        }

        generation &+= 1
        activeCameraID = selectedCameraID
        return .restart(generation: generation)
    }

    /// Turning off Dynamic mirror always tears down capture immediately.
    mutating func handleMirrorEnabledChange(_ isMirrorEnabled: Bool) -> WebcamSessionAction {
        guard !isMirrorEnabled else { return .none }
        return requestStop()
    }

    /// Turning on Minimalistic UI hides the mirror view and tears down capture.
    mutating func handleMinimalisticUIChange(_ isMinimalisticUIEnabled: Bool) -> WebcamSessionAction {
        guard isMinimalisticUIEnabled else { return .none }
        return requestStop()
    }

    /// Closing the Settings window tears down any capture session that does not
    /// have a visible mirror preview backing it.
    mutating func handleSettingsWindowClosed() -> WebcamSessionAction {
        guard !hasVisiblePreview else { return .none }
        return requestStop()
    }

    /// Returns `true` only if `candidate` still matches the active session.
    func isCurrentGeneration(_ candidate: UInt64) -> Bool {
        isSessionActive && generation == candidate
    }

    /// Records the resolved camera ID once `candidate` enters the running state,
    /// ignoring stale completions from superseded generations.
    mutating func markSessionDidStart(generation candidate: UInt64, cameraID: String) {
        guard isCurrentGeneration(candidate) else { return }
        activeCameraID = cameraID
    }

    /// Clears `isSessionActive` when hardware setup fails or disconnects, while
    /// ignoring stale notifications from superseded generations.
    mutating func markSessionDidStop(generation candidate: UInt64) {
        guard generation == candidate else { return }
        isSessionActive = false
        activeCameraID = nil
    }
}
