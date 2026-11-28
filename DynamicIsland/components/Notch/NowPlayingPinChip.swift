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

import SwiftUI

/// The pin chip beside the title on Now Playing.
///
/// Off ("Pin", grey) it pins the app the player is showing; on (the app's
/// name, orange) it unpins. Shown nowhere else: in the minimalistic layout and
/// the closed notch a saved pin still holds the keys, it just has no chip.
struct NowPlayingPinChip: View {
    @ObservedObject private var musicManager = MusicManager.shared

    var body: some View {
        // The app quitting, or its server going down, publishes nothing, so
        // the "not responding" look is re-read while the chip is on screen.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            chip(for: state)
        }
    }

    private var state: MediaPinChipState {
        MediaPinChipState.resolve(
            pinned: musicManager.pinnedSource,
            activeSource: musicManager.activeSource,
            nowPlayingBundleIdentifier: musicManager.isPlayerIdle ? nil : musicManager.bundleIdentifier,
            keysInterceptable: musicManager.playbackKeysInterceptable,
            pinnedAcceptsKeys: musicManager.pinnedSourceAcceptsCommands
        )
    }

    @ViewBuilder
    private func chip(for state: MediaPinChipState) -> some View {
        switch state {
        case .unpinned(let source):
            button(title: String(localized: "Pin"), isOn: false) {
                musicManager.pin(source)
            }
            .help(String(localized: "Pin \(source.pinDisplayName): the player and the play/pause and track keys stay on it, whichever app plays last"))
            .accessibilityLabel(String(localized: "Pin \(source.pinDisplayName)"))

        case .unavailable(let reason):
            // A label, not a disabled button: a disabled control shows no
            // tooltip, and the tooltip is the whole point here.
            label(title: String(localized: "Pin"), isOn: false)
                .opacity(0.45)
                .help(hint(for: reason))
                .accessibilityElement(children: .combine)
                .accessibilityHint(hint(for: reason))

        case .pinned(let source, let status):
            button(title: source.pinDisplayName, isOn: true, status: status) {
                musicManager.unpin()
            }
            .opacity(status == .notResponding ? 0.5 : 1)
            .help(hint(for: status, source: source))
            .accessibilityLabel(String(localized: "Unpin \(source.pinDisplayName)"))
        }
    }

    private func button(
        title: String,
        isOn: Bool,
        status: MediaPinKeyStatus = .routed,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            label(title: title, isOn: isOn, status: status)
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private func label(
        title: String,
        isOn: Bool,
        status: MediaPinKeyStatus = .routed
    ) -> some View {
        HStack(spacing: 4) {
            Image(systemName: isOn ? "pin.fill" : "pin")
                .font(.system(size: 9, weight: .semibold))
                .rotationEffect(.degrees(isOn ? 0 : 45))
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
            if status == .needsAccessibility {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 8.5, weight: .semibold))
            }
        }
        .foregroundStyle(isOn ? Color.orange : Color.white.opacity(0.55))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(isOn ? Color.orange.opacity(0.18) : Color.white.opacity(0.1))
        )
        .contentShape(Capsule(style: .continuous))
        .fixedSize()
    }

    private func hint(for reason: MediaPinUnavailableReason) -> String {
        switch reason {
        case .noSource:
            return String(localized: "Play something in Apple Music, Spotify or YouTube Music to pin it")
        case .noDedicatedController:
            return String(localized: "Only Apple Music, Spotify and YouTube Music can be pinned")
        case .notSupported(let source):
            return String(localized: "\(source.pinDisplayName) can't be pinned: only Apple Music, Spotify and YouTube Music can")
        }
    }

    private func hint(for status: MediaPinKeyStatus, source: MediaControllerType) -> String {
        switch status {
        case .routed:
            return String(localized: "Play/pause and track keys go to \(source.pinDisplayName). Click to unpin")
        case .notResponding:
            return String(localized: "\(source.pinDisplayName) isn't responding, so the keys go to macOS for now. Click to unpin")
        case .needsAccessibility:
            return String(localized: "The player stays on \(source.pinDisplayName), but the keys need Accessibility permission for Atoll. Click to unpin")
        }
    }
}
