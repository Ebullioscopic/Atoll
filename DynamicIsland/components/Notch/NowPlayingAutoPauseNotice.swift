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

/// The orange line under the player's controls while auto-pause holds the
/// music: which app paused it, and that it comes back on its own.
struct NowPlayingAutoPauseNotice: View {
    @ObservedObject private var manager = MediaAutoPauseManager.shared

    var body: some View {
        if let appName = manager.pausedByAppName {
            HStack(spacing: 5) {
                Image(systemName: "pause.fill")
                    .font(.system(size: 8.5, weight: .bold))
                Text("Paused by \(appName) · resumes when it stops")
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .foregroundStyle(Color.orange)
            .padding(.leading, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .transition(.opacity)
        }
    }
}
