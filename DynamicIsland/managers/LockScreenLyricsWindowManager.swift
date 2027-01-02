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
import Combine
import Defaults
import SkyLightWindow
import SwiftUI

/// Fills the lock screen with the lyrics of the song playing.
///
/// It covers the system's clock and the password field, so it has to be easy
/// to get out of: a click anywhere closes it, and it then stays closed until
/// the Mac is next locked or the album art in the player is clicked.
@MainActor
final class LockScreenLyricsWindowManager {
    static let shared = LockScreenLyricsWindowManager()

    private let animator = LockScreenPanelAnimator()
    private var isPresented: Bool { animator.isPresented }

    /// Whether the lyrics fill the screen, which leaves nothing for the notch
    /// to say about the song. Static so that asking does not create the
    /// manager: `MusicManager` asks, and the manager needs `MusicManager`.
    nonisolated(unsafe) private(set) static var isCoveringScreen = false

    private func setPresented(_ presented: Bool) {
        animator.isPresented = presented
        Self.isCoveringScreen = presented
    }

    private var window: NSWindow?
    private var hideTask: Task<Void, Never>?
    /// Counts every `show` and `hide`, so that a `show` still on its way to
    /// the screen can tell it has been overtaken.
    private var requests = 0
    private var wasClosed = false
    private var cancellables = Set<AnyCancellable>()
    private let musicManager = MusicManager.shared

    private init() {
        // Published before the value changes, so read on the next turn.
        Publishers.Merge4(
            musicManager.$syncedLyrics.map { _ in },
            musicManager.$isPlaying.removeDuplicates().map { _ in },
            musicManager.$isPlayerIdle.removeDuplicates().map { _ in },
            Defaults.publisher(keys: .lockScreenFullscreenLyrics, .enableLyrics, .enableLockScreenMediaWidget).map { _ in }
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] in self?.update() }
        .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.isPresented, let screen = self.screen else { return }
                self.window?.setFrame(screen.frame, display: true)
            }
            .store(in: &cancellables)
    }

    private var isAvailable: Bool {
        Defaults[.lockScreenFullscreenLyrics] && Defaults[.enableLyrics] && Defaults[.enableLockScreenMediaWidget]
            && LockScreenManager.shared.isLocked && musicManager.hasActiveSession
    }

    private var screen: NSScreen? {
        LockScreenDisplayContextProvider.shared.contextSnapshot()?.screen ?? NSScreen.main
    }

    func screenLocked() {
        wasClosed = false
        update()
    }

    func screenUnlocked() {
        hide()
    }

    /// Opens when the album art in the player is clicked. False when there is
    /// nothing to show here, which leaves the click to the player.
    func open() -> Bool {
        guard isAvailable, musicManager.hasTimedLyrics else { return false }
        wasClosed = false
        show()
        return true
    }

    func close() {
        wasClosed = true
        hide()
    }

    private func update() {
        if isPresented {
            // A song without lyrics keeps it open, for the next one to use.
            if !isAvailable { hide() }
        } else if isAvailable, !wasClosed, musicManager.isPlaying, musicManager.hasTimedLyrics {
            show()
        }
    }

    private func show() {
        guard !isPresented, let screen else { return }
        hideTask?.cancel()

        let window = self.window ?? makeWindow()
        self.window = window
        window.setFrame(screen.frame, display: true)
        if window.contentView is NSHostingView<LockScreenLyricsView> == false {
            window.contentView = NSHostingView(
                rootView: LockScreenLyricsView(animator: animator) { [weak self] in self?.close() }
            )
        }
        window.orderFrontRegardless()
        requests += 1
        let request = requests
        DispatchQueue.main.async { [weak self] in
            // Closed in the meantime, and `hide` is taking the window down.
            guard self?.requests == request else { return }
            // Unlocked in the meantime: `hide` found nothing to take down.
            guard let self, LockScreenManager.shared.isLocked else {
                window.orderOut(nil)
                self?.setPresented(false)
                return
            }
            self.setPresented(true)
        }
    }

    private func hide() {
        requests += 1
        setPresented(false)
        guard let window, window.isVisible else { return }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(LockScreenLyricsView.fadeDuration))
            guard !Task.isCancelled else { return }
            window.orderOut(nil)
            // Nothing is left animating behind the desktop.
            window.contentView = nil
            self?.hideTask = nil
        }
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        // Above the other lock screen widgets, which it takes the place of.
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        window.isMovable = false
        window.hasShadow = false
        window.animationBehavior = .none

        ScreenCaptureVisibilityManager.shared.register(window, scope: .entireInterface)
        SkyLightOperator.shared.delegateWindow(window)
        return window
    }
}
