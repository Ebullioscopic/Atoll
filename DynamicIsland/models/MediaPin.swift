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
import Foundation

/// Pinning a music app: the player stays on it, and the keyboard's
/// play/pause and track keys go to it, whoever played audio last.
extension MediaControllerType {
    /// Whether this source can hold the media keys.
    ///
    /// Only controllers that address their own app qualify: Apple Music and
    /// Spotify through AppleScript, YouTube Music through its API Server. The
    /// others send MediaRemote commands, which macOS delivers to whichever app
    /// played last -- the very app a pin exists to get past.
    var canBePinned: Bool {
        switch self {
        case .appleMusic, .spotify, .youtubeMusic:
            return true
        case .nowPlaying, .amazonMusic, .netEaseCloudMusic, .qqMusic, .tidal, .cider:
            return false
        }
    }

    /// The app this source drives, or nil for the system's Now Playing.
    var appBundleIdentifier: String? {
        switch self {
        case .nowPlaying: return nil
        case .appleMusic: return AppleMusicFavoriting.bundleIdentifier
        case .spotify: return SpotifyController.bundleIdentifier
        case .youtubeMusic: return YouTubeMusicConfiguration.default.bundleIdentifier
        case .amazonMusic: return AmazonMusicController.bundleIdentifier
        case .netEaseCloudMusic: return NetEaseCloudMusicController.bundleIdentifier
        case .qqMusic: return QQMusicController.bundleIdentifier
        case .tidal: return TidalController.bundleIdentifier
        case .cider: return CiderController.bundleIdentifier
        }
    }

    /// The dedicated source for an app the system's Now Playing reports.
    static func dedicated(forBundleIdentifier bundleIdentifier: String) -> MediaControllerType? {
        allCases.first { $0.appBundleIdentifier == bundleIdentifier }
    }

    /// The name the chip shows: the app's own, as installed, so the th-ch
    /// client reads "YouTube Music" (or whatever its build calls itself).
    @MainActor
    var pinDisplayName: String {
        if let cached = Self.displayNameCache[self] { return cached }
        var name = localizedName
        if let bundleIdentifier = appBundleIdentifier,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            let installed = FileManager.default.displayName(atPath: url.path)
            let trimmed = installed.hasSuffix(".app") ? String(installed.dropLast(4)) : installed
            if !trimmed.isEmpty { name = trimmed }
        }
        Self.displayNameCache[self] = name
        return name
    }

    @MainActor private static var displayNameCache: [MediaControllerType: String] = [:]
}

/// What the pin chip on the Now Playing tab shows.
enum MediaPinChipState: Equatable {
    /// Nothing pinned; a click pins this source.
    case unpinned(MediaControllerType)
    /// Nothing pinned, and the current source cannot be.
    case unavailable(MediaPinUnavailableReason)
    /// A click unpins.
    case pinned(MediaControllerType, MediaPinKeyStatus)

    static func resolve(
        pinned: MediaControllerType?,
        activeSource: MediaControllerType?,
        nowPlayingBundleIdentifier: String?,
        keysInterceptable: Bool,
        pinnedAcceptsKeys: Bool
    ) -> MediaPinChipState {
        if let pinned {
            let status: MediaPinKeyStatus
            if !keysInterceptable {
                status = .needsAccessibility
            } else if !pinnedAcceptsKeys {
                status = .notResponding
            } else {
                status = .routed
            }
            return .pinned(pinned, status)
        }

        switch pinCandidate(activeSource: activeSource, nowPlayingBundleIdentifier: nowPlayingBundleIdentifier) {
        case .success(let candidate):
            return .unpinned(candidate)
        case .failure(let reason):
            return .unavailable(reason)
        }
    }

    /// The source a click on the chip pins: the active controller when it is
    /// a pinnable one, or the dedicated controller for the app the system's
    /// Now Playing names.
    static func pinCandidate(
        activeSource: MediaControllerType?,
        nowPlayingBundleIdentifier: String?
    ) -> Result<MediaControllerType, MediaPinUnavailableReason> {
        guard let activeSource else { return .failure(.noSource) }
        if activeSource != .nowPlaying {
            return activeSource.canBePinned ? .success(activeSource) : .failure(.notSupported(activeSource))
        }
        guard let bundleIdentifier = nowPlayingBundleIdentifier else { return .failure(.noSource) }
        guard let dedicated = MediaControllerType.dedicated(forBundleIdentifier: bundleIdentifier) else {
            return .failure(.noDedicatedController)
        }
        return dedicated.canBePinned ? .success(dedicated) : .failure(.notSupported(dedicated))
    }
}

enum MediaPinUnavailableReason: Error, Equatable {
    /// Nothing is playing, so there is no app to pin.
    case noSource
    /// The system's Now Playing names an app Atoll has no controller for.
    case noDedicatedController
    /// The app has a controller, but one that cannot address it alone.
    case notSupported(MediaControllerType)
}

enum MediaPinKeyStatus: Equatable {
    /// The keys go to the pinned app.
    case routed
    /// The app is closed or not answering: keys go to macOS until it is back.
    case notResponding
    /// No event tap without Accessibility: the player stays pinned, the keys
    /// stay with macOS.
    case needsAccessibility
}
