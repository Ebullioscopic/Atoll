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
import Defaults

struct OnboardingFinishView: View {
    let onOpenSettings: () -> Void

    @Default(.focusMonitoringMode) private var focusMonitoringMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var didAppear = false

    var body: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 16)

            OnboardingHeader(
                title: "You're All Set!",
                subtitle: "You can now enjoy the app. If you want to tweak things further, you can always visit the settings."
            ) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 64))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .green)
                    .symbolEffect(.bounce, value: didAppear && !reduceMotion)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    OnboardingSymbolTile(systemName: "moon.fill", tint: .indigo)
                    Text("Focus detection mode")
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Picker("Focus detection mode", selection: $focusMonitoringMode) {
                        Text("Use without DevTools").tag(FocusMonitoringMode.withoutDevTools)
                        Text("Use DevTools").tag(FocusMonitoringMode.useDevTools)
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }
                .padding(12)
                .onboardingCardBackground()

                Text("This is optional. You can change it any time from the menu bar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
            }
            .frame(maxWidth: 480)

            Button(action: onOpenSettings) {
                Label("Customize in Settings", systemImage: "gearshape")
            }
            .controlSize(.large)

            Spacer(minLength: 16)

            PrivacyPolicyLink()
        }
        .padding(.horizontal, 40)
        .padding(.top, 12)
        .onAppear { didAppear = true }
    }
}

#Preview {
    OnboardingFinishView(onOpenSettings: { })
        .frame(width: 580, height: 560)
}
