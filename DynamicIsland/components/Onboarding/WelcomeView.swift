/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Originally from boring.notch project
 * Modified and adapted for Atoll (DynamicIsland)
 * See NOTICE for details.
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

struct WelcomeView: View {
    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 28)

            OnboardingHeader(
                title: "Welcome to Atoll",
                subtitle: "Turn the notch into a home for what's happening on your Mac."
            ) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 112, height: 112)
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
            }

            VStack(alignment: .leading, spacing: 18) {
                WelcomeFeatureRow(
                    systemName: "waveform",
                    tint: .orange,
                    title: "Live Activities",
                    detail: "Timers, downloads, Focus, and charging, right in the notch."
                )
                WelcomeFeatureRow(
                    systemName: "music.note",
                    tint: .pink,
                    title: "Media",
                    detail: "See what's playing and control it without switching apps."
                )
                WelcomeFeatureRow(
                    systemName: "speaker.wave.2.fill",
                    tint: .blue,
                    title: "HUDs",
                    detail: "Volume, brightness, and battery alerts that blend into the notch."
                )
                WelcomeFeatureRow(
                    systemName: "tray.full.fill",
                    tint: .teal,
                    title: "Shelf & Clipboard",
                    detail: "Drop files on the notch and get back anything you copied."
                )
            }
            .frame(maxWidth: 420, alignment: .leading)
            .padding(.top, 36)

            Spacer(minLength: 20)

            PrivacyPolicyLink()
        }
        .padding(.horizontal, 40)
        .padding(.top, 12)
    }
}

private struct WelcomeFeatureRow: View {
    let systemName: String
    let tint: Color
    let title: LocalizedStringKey
    let detail: LocalizedStringKey

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            OnboardingSymbolTile(systemName: systemName, tint: tint, size: 36)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    WelcomeView()
        .frame(width: 580, height: 560)
}
