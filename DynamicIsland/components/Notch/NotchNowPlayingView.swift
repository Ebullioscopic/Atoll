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

import Defaults
import SwiftUI

/// The Now Playing tab: the standard music player, with the per-app mixer in a
/// column on its right while per-app volume is on, and across the whole row
/// otherwise. No calendar or lyrics sit beside it.
///
/// It wraps the player the way ``NotchHomeView`` wrapped it -- the same
/// padding, blur and transition -- so the album art still flies in and out of
/// the closed notch through `albumArtNamespace`.
struct NotchNowPlayingView: View {
    @EnvironmentObject var vm: DynamicIslandViewModel
    @ObservedObject var coordinator = DynamicIslandViewCoordinator.shared
    @Default(.enablePerAppVolume) private var enablePerAppVolume
    let albumArtNamespace: Namespace.ID

    var body: some View {
        Group {
            if !coordinator.firstLaunch {
                MusicPlayerView(albumArtNamespace: albumArtNamespace, showsPinChip: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, enablePerAppVolume ? mixerReservedWidth : 0)
                    // An overlay, so the column takes the player's height and
                    // can never make the row -- and with it the notch -- taller.
                    .overlay(alignment: .trailing) {
                        if enablePerAppVolume {
                            mixer
                        }
                    }
                    .transition(.opacity.animation(.smooth.speed(0.9))
                        .combined(with: .move(edge: .top)))
                    .blur(radius: vm.notchState == .closed ? 30 : 0)
                    .padding(8)
            }
        }
        .transition(.opacity)
    }

    private var mixerReservedWidth: CGFloat {
        NowPlayingMixerLayout.spacing * 2
            + NowPlayingMixerLayout.separatorWidth
            + NowPlayingMixerLayout.columnWidth
    }

    private var mixer: some View {
        HStack(spacing: NowPlayingMixerLayout.spacing) {
            Rectangle()
                .fill(Color.white.opacity(0.1))
                .frame(width: NowPlayingMixerLayout.separatorWidth)
            NowPlayingMixerColumn()
                .frame(width: NowPlayingMixerLayout.columnWidth)
        }
        .frame(maxHeight: .infinity)
        // The notch is black whatever the system appearance; the shared row
        // uses semantic colours, which would turn black-on-black in light mode.
        .environment(\.colorScheme, .dark)
    }
}

/// The per-app mixer on Now Playing: apps playing now (green dot on the icon)
/// and apps moved off 100% or muted, playing or not.
///
/// The column exists only while the notch is open on this tab, so its
/// appearance is what turns the manager's live tracking on and off.
private struct NowPlayingMixerColumn: View {
    @EnvironmentObject private var vm: DynamicIslandViewModel
    @ObservedObject private var manager = PerAppVolumeManager.shared
    // Read here so the list re-filters when a level or a mute changes: the
    // manager keeps both in Defaults and publishes nothing for them.
    @Default(.perAppVolumeLevels) private var levels
    @Default(.perAppVolumeMuted) private var mutedApps
    @Default(.perAppVolumeHiddenApps) private var hiddenApps

    /// Apps already on screen, kept until the column closes. See
    /// ``PerAppVolumeManager/mixerApps(_:adjusted:hidden:keeping:)``.
    @State private var shownIdentifiers: Set<String> = []
    /// The order rows first appeared in, held until the column closes so a
    /// row never moves while it is on screen. See
    /// ``PerAppVolumeManager/stablyOrdered(_:following:)``.
    @State private var rowOrder: [String] = []
    /// Guards the reference count against an unpaired appear or disappear.
    @State private var isTracking = false

    @State private var contentHeight: CGFloat = 0
    @State private var viewportHeight: CGFloat = 0
    @State private var isHovering = false
    @State private var suppressionToken = UUID()
    @State private var isSuppressing = false

    private var rows: [AudioApp] {
        let listed = PerAppVolumeManager.mixerApps(
            manager.apps,
            adjusted: { identifier in
                PerAppVolumeManager.needsTap(
                    volume: levels[identifier] ?? 1.0,
                    isMuted: mutedApps.contains(identifier)
                )
            },
            hidden: hiddenApps,
            keeping: shownIdentifiers
        )
        return PerAppVolumeManager.stablyOrdered(listed, following: rowOrder)
    }

    var body: some View {
        let rows = rows

        VStack(alignment: .leading, spacing: 8) {
            header(count: rows.count)

            if rows.isEmpty && !manager.isPermissionBlocked {
                Text("No apps are playing audio.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list(rows)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear(perform: startTracking)
        .onDisappear(perform: stopTracking)
        .onChange(of: rows.map(\.id), initial: true) { _, identifiers in
            shownIdentifiers.formUnion(identifiers)
            rowOrder = PerAppVolumeManager.mergedOrder(rowOrder, appending: identifiers)
        }
    }

    private func header(count: Int) -> some View {
        HStack {
            Text("Mixer")
                .font(.system(size: 10, weight: .bold))
                .textCase(.uppercase)
                .tracking(0.4)
            Spacer()
            if count > 0 {
                Text(count == 1 ? "1 app" : "\(count) apps")
                    .font(.system(size: 10))
            }
        }
        .foregroundStyle(.secondary)
    }

    private func list(_ rows: [AudioApp]) -> some View {
        ScrollView(.vertical) {
            VStack(spacing: 8) {
                if manager.isPermissionBlocked {
                    PerAppVolumePermissionCallout(compact: true)
                }
                ForEach(rows) { app in
                    AppVolumeRow(app: app, style: .compact)
                }
            }
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { contentHeight = proxy.size.height }
                        .onChange(of: proxy.size.height) { _, height in contentHeight = height }
                }
            )
        }
        .scrollIndicators(.never)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { viewportHeight = proxy.size.height }
                    .onChange(of: proxy.size.height) { _, height in viewportHeight = height }
            }
        )
        .onHover { hovering in
            isHovering = hovering
            updateSuppression()
        }
        .onChange(of: contentHeight) { _, _ in updateSuppression() }
        .onChange(of: viewportHeight) { _, _ in updateSuppression() }
    }

    private func startTracking() {
        guard !isTracking else { return }
        isTracking = true
        manager.startTracking()
    }

    private func stopTracking() {
        guard isTracking else { return }
        isTracking = false
        manager.stopTracking()
        // Reopening starts from the manager's ranking again.
        shownIdentifiers = []
        rowOrder = []
        isHovering = false
        updateSuppression()
    }

    /// Keeps a scroll through a list that overflows from closing the notch or
    /// switching tabs. A list that fits has nothing to scroll, so it leaves
    /// those gestures alone.
    private func updateSuppression() {
        let shouldSuppress = isHovering && contentHeight > viewportHeight + 0.5
        guard shouldSuppress != isSuppressing else { return }
        isSuppressing = shouldSuppress
        vm.setScrollGestureSuppression(shouldSuppress, token: suppressionToken)
    }
}
