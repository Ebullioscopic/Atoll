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
import Defaults

struct UserProfile: Identifiable, Hashable {
    let id: String
    let name: String
    let icon: String
    let description: String
    let gradient: [Color]
}

struct ProfileSelectionView: View {
    @Binding var selectedProfiles: Set<String>
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let profiles: [UserProfile] = [
        UserProfile(
            id: "developer",
            name: String(localized: "Developer"),
            icon: "terminal.fill",
            description: String(localized: "Code and debug with color picker, stats monitoring, and screen assistant."),
            gradient: [Color.blue, Color.purple]
        ),
        UserProfile(
            id: "designer",
            name: String(localized: "Designer"),
            icon: "paintbrush.fill",
            description: String(localized: "Create and design with color picker, mirror, and visual effects."),
            gradient: [Color.pink, Color.orange]
        ),
        UserProfile(
            id: "lightuse",
            name: String(localized: "Light Use"),
            icon: "sparkles",
            description: String(localized: "Simple and minimal interface with just the essentials for everyday tasks."),
            gradient: [Color.green, Color.mint]
        ),
        UserProfile(
            id: "student",
            name: String(localized: "Student"),
            icon: "book.fill",
            description: String(localized: "Stay organized with calendar, timer, and battery monitoring."),
            gradient: [Color.indigo, Color.cyan]
        )
    ]

    var body: some View {
        VStack(spacing: 24) {

            OnboardingHeader(
                title: "Choose Your Profile",
                subtitle: "Select one or more profiles to customize your experience"
            ) {
                OnboardingHeaderSymbol(systemName: "person.2.fill")
            }

            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                ForEach(0..<profiles.count / 2, id: \.self) { row in
                    GridRow {
                        ForEach(profiles[(row * 2)..<(row * 2 + 2)]) { profile in
                            ProfileCard(
                                profile: profile,
                                isSelected: selectedProfiles.contains(profile.id),
                                onTap: { toggleProfile(profile.id) }
                            )
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 480)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 40)
        .padding(.top, 28)
    }

    private func toggleProfile(_ profileId: String) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
            if selectedProfiles.contains(profileId) {
                selectedProfiles.remove(profileId)
            } else {
                selectedProfiles.insert(profileId)
            }
        }
    }
}

struct ProfileCard: View {
    let profile: UserProfile
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top) {
                    Image(systemName: profile.icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(
                            LinearGradient(colors: profile.gradient, startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )

                    Spacer()

                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                }

                Text(profile.name)
                    .font(.headline)
                    .foregroundStyle(.primary)

                Text(profile.description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(isSelected ? Color.accentColor.opacity(0.12) : .clear)
            .onboardingCardBackground(cornerRadius: 12)
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Profile Settings Configuration

func applyProfileSettings(_ profiles: Set<String>) {
    let wasMinimalistic = Defaults[.enableMinimalisticUI]

    // Clipboard is ALWAYS enabled (per user request)
    Defaults[.enableClipboardManager] = true
    
    // Developer Profile Settings
    let isDeveloper = profiles.contains("developer")
    if isDeveloper {
        Defaults[.enableColorPickerFeature] = true
        Defaults[.enableStatsFeature] = true
        Defaults[.enableTerminalFeature] = true
        Defaults[.enableTimerFeature] = true
        Defaults[.enableScreenAssistant] = true
        Defaults[.showMirror] = false
        Defaults[.enableMinimalisticUI] = false
    }
    
    // Designer Profile Settings
    let isDesigner = profiles.contains("designer")
    if isDesigner {
        Defaults[.enableColorPickerFeature] = true
        Defaults[.showMirror] = true
        Defaults[.lightingEffect] = true
        Defaults[.inlineHUD] = true
        Defaults[.enableStatsFeature] = false
        Defaults[.enableTimerFeature] = false
        Defaults[.enableMinimalisticUI] = false
        Defaults[.enableScreenAssistant] = false
    }
    
    // Light Use Profile Settings
    let isLightUse = profiles.contains("lightuse")
    if isLightUse {
        Defaults[.enableMinimalisticUI] = true
        Defaults[.enableColorPickerFeature] = false
        Defaults[.showMirror] = false
        Defaults[.enableStatsFeature] = false
        Defaults[.enableTimerFeature] = true
        Defaults[.inlineHUD] = true
        Defaults[.enableScreenAssistant] = false
        Defaults[.enableLyrics] = false
    }
    
    // Student Profile Settings
    let isStudent = profiles.contains("student")
    if isStudent {
        Defaults[.enableTimerFeature] = true
        Defaults[.showCalendar] = true
        Defaults[.enableColorPickerFeature] = false
        Defaults[.showMirror] = false
        Defaults[.enableStatsFeature] = false
        Defaults[.enableMinimalisticUI] = false
        Defaults[.enableScreenAssistant] = false
    }
    
    // If Light Use is NOT selected but others are, ensure minimalistic is OFF
    if !isLightUse && !profiles.isEmpty {
        Defaults[.enableMinimalisticUI] = false
    }
    
    // Turning Minimalistic UI on also switches to the simpler close animation,
    // as the Settings toggle does.
    if !wasMinimalistic && Defaults[.enableMinimalisticUI] {
        Defaults[.useModernCloseAnimation] = true
    }

    // Common settings for all profiles
    Defaults[.menubarIcon] = true
    Defaults[.enableHaptics] = true
    
    // Lyrics disabled by default for all profiles
    Defaults[.enableLyrics] = false
    
    // Weather widget defaults to inline style
    Defaults[.lockScreenWeatherWidgetStyle] = .inline
    
    // Auto-detect notch: Dynamic Island for non-notch Macs, standard notch otherwise
    if mainScreenHasNotch() {
        Defaults[.externalDisplayStyle] = .notch
    } else {
        Defaults[.externalDisplayStyle] = .dynamicIsland
    }
    
    // Lock screen glass: custom liquid glass v11 on macOS 26+
    if #available(macOS 26.0, *) {
        Defaults[.lockScreenGlassStyle] = .liquid
        Defaults[.lockScreenGlassCustomizationMode] = .customLiquid
        Defaults[.lockScreenMusicLiquidGlassVariant] = .v11
    }
    
    print("✅ Applied profile settings for: \(profiles.joined(separator: ", "))")
}

/// Returns `true` when the main screen has a physical notch (safe area insets > 0).
private func mainScreenHasNotch() -> Bool {
    guard let screen = NSScreen.main else { return false }
    return screen.safeAreaInsets.top > 0
}

#Preview {
    ProfileSelectionView(selectedProfiles: .constant(["developer"]))
        .frame(width: 580, height: 560)
}
