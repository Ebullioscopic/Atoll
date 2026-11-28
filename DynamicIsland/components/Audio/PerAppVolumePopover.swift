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
import Defaults
import SwiftUI

/// Per-app volume sliders for whatever is currently making noise.
struct PerAppVolumePopover: View {
    @ObservedObject private var manager = PerAppVolumeManager.shared
    @Default(.perAppVolumeHiddenApps) private var hiddenApps
    /// Same rule as the Now Playing column: a row keeps its slot while the
    /// popover is open.
    @State private var rowOrder: [String] = []

    private var rows: [AudioApp] {
        PerAppVolumeManager.stablyOrdered(
            manager.apps.filter { !hiddenApps.contains($0.bundleIdentifier) },
            following: rowOrder
        )
    }

    var body: some View {
        let rows = rows

        VStack(alignment: .leading, spacing: 12) {
            header

            Divider()
                .padding(.horizontal, -8)

            if manager.isPermissionBlocked {
                permissionCallout
            }

            if rows.isEmpty {
                Text("No apps are playing audio.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(rows) { app in
                            AppVolumeRow(app: app)
                        }
                    }
                }
                .frame(maxHeight: 260)
            }
        }
        .padding(16)
        .frame(width: 300)
        .background(
            VisualEffectView(material: .hudWindow, blendingMode: .behindWindow)
                .cornerRadius(12)
        )
        .onAppear {
            manager.startTracking()
        }
        .onDisappear {
            manager.stopTracking()
            rowOrder = []
        }
        .onChange(of: rows.map(\.id), initial: true) { _, identifiers in
            rowOrder = PerAppVolumeManager.mergedOrder(rowOrder, appending: identifiers)
        }
    }

    private var header: some View {
        HStack {
            Image(systemName: "slider.vertical.3")
                .foregroundStyle(.secondary)
            Text("App Volume")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            Button("Reset All") {
                withAnimation(.smooth) {
                    manager.resetAll()
                }
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var permissionCallout: some View {
        PerAppVolumePermissionCallout()
    }
}

/// Why the sliders have no effect, shared by the popover and the Now Playing
/// mixer column (`compact`).
struct PerAppVolumePermissionCallout: View {
    var compact = false

    var body: some View {
        // A slider that silently does nothing is worse than no slider, so say
        // why rather than leaving the user dragging a dead control.
        HStack(alignment: .top, spacing: compact ? 6 : 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(compact ? .system(size: 10) : .body)
                .foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: compact ? 2 : 4) {
                Text("Atoll needs audio recording permission to change app volumes.")
                    .font(compact ? .system(size: 10) : .caption)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Privacy Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.plain)
                .font(compact ? .system(size: 10) : .caption)
                .foregroundStyle(.blue)
            }
        }
        .padding(compact ? 6 : 8)
        .background(Color.yellow.opacity(0.12))
        .cornerRadius(compact ? 6 : 8)
    }
}

/// One app's level and mute, shared by the header popover and the Now Playing
/// mixer column.
struct AppVolumeRow: View {
    enum Style {
        /// The popover's 300pt rows.
        case regular
        /// The Now Playing column: smaller type and icon, a green dot on the
        /// icon while the app plays, and "Muted" in place of the percentage.
        case compact
    }

    let app: AudioApp
    var style: Style = .regular

    @ObservedObject private var manager = PerAppVolumeManager.shared
    // Read so the row redraws when the mute set changes: the manager keeps it
    // in Defaults and publishes nothing when only a mute flips.
    @Default(.perAppVolumeMuted) private var mutedApps
    @State private var volume: Double = 1.0

    private var isCompact: Bool { style == .compact }

    var body: some View {
        HStack(spacing: isCompact ? 8 : 10) {
            icon
                .frame(width: isCompact ? 18 : 24, height: isCompact ? 18 : 24)
                .overlay(alignment: .topTrailing) {
                    if isCompact && app.isPlaying {
                        playingDot
                    }
                }

            VStack(alignment: .leading, spacing: isCompact ? 1 : 2) {
                HStack(spacing: 4) {
                    Text(app.name)
                        .font(.system(size: isCompact ? 11 : 12, weight: .medium))
                        .foregroundStyle(isCompact && isMuted ? .secondary : .primary)
                        .lineLimit(1)
                    if !isCompact && app.isPlaying {
                        Image(systemName: "waveform")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Group {
                        if isCompact && isMuted {
                            Text("Muted")
                        } else {
                            Text(PerAppVolumeManager.percentLabel(volume))
                        }
                    }
                    .font(isCompact ? .system(size: 10) : .caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                }

                Slider(value: $volume, in: 0...1)
                    .controlSize(.mini)
                    .disabled(isMuted)
                    .onChange(of: volume) { _, newValue in
                        manager.setVolume(newValue, for: app.bundleIdentifier)
                    }
            }

            Button {
                manager.setMuted(!isMuted, for: app.bundleIdentifier)
            } label: {
                Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: isCompact ? 10 : 11))
                    .foregroundStyle(isMuted ? .red : .secondary)
                    .frame(width: isCompact ? 16 : 20, height: isCompact ? 16 : 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isMuted ? "Unmute \(app.name)" : "Mute \(app.name)")
        }
        .contentShape(Rectangle())
        .contextMenu {
            // The level stays as it is; Settings lists hidden apps to bring
            // them back.
            Button("Hide from Mixer") {
                manager.hide(app.bundleIdentifier)
            }
        }
        .onAppear {
            // Seeded here rather than in the initialiser: the row is rebuilt
            // whenever the app list refreshes, and re-reading on every rebuild
            // would fight a drag that is still in progress.
            volume = manager.volume(for: app.bundleIdentifier)
        }
        .onChange(of: manager.resetRevision) { _, _ in
            // Reset All clears the stored level out from under the row, and
            // seeding on appear alone would leave the slider and the percentage
            // showing a value that no longer applies to anything.
            volume = manager.volume(for: app.bundleIdentifier)
        }
    }

    private var isMuted: Bool {
        mutedApps.contains(app.bundleIdentifier)
    }

    private var playingDot: some View {
        Circle()
            .fill(Color.green)
            .frame(width: 6, height: 6)
            .overlay(Circle().stroke(Color.black, lineWidth: 1.5))
            .offset(x: 2, y: -2)
            .accessibilityLabel("Playing")
    }

    @ViewBuilder
    private var icon: some View {
        // Cached: the row redraws on every app-list refresh while it is shown.
        if let image = AppIconAsNSImage(for: app.bundleIdentifier) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
        } else {
            Image(systemName: "app.dashed")
                .foregroundStyle(.secondary)
        }
    }
}

#Preview {
    PerAppVolumePopover()
}
