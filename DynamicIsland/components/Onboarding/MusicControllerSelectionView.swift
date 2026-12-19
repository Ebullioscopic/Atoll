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


struct MusicControllerSelectionView: View {
    @Binding var selection: MediaControllerType

    private var availableMediaControllers: [MediaControllerType] {
        if MusicManager.shared.isNowPlayingDeprecated {
            // Keep the current choice listed so the picker never goes blank.
            return MediaControllerType.allCases.filter { $0 != .nowPlaying || $0 == selection }
        } else {
            return MediaControllerType.allCases
        }
    }

    var body: some View {
        VStack(spacing: 24) {
            OnboardingHeader(
                title: "Choose a Music Source",
                subtitle: "Select the music source you want to use. You can change this later in the app settings."
            ) {
                OnboardingHeaderSymbol(systemName: "music.note.list")
            }
            .padding(.horizontal, 40)
            .padding(.top, 28)

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(availableMediaControllers) { controller in
                        if controller != availableMediaControllers.first {
                            Divider().padding(.leading, 44)
                        }
                        ControllerOptionView(
                            controller: controller,
                            isSelected: selection == controller,
                            onSelect: { selection = controller }
                        )
                    }
                }
                .onboardingCardBackground()
                .padding(.horizontal, 40)
                .padding(.bottom, 8)
            }
            .scrollIndicators(.automatic)
        }
    }
}

struct ControllerOptionView: View {
    let controller: MediaControllerType
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onSelect) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                        .frame(width: 20)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(controller.localizedName)
                            .font(.headline)
                        Text(controller.description)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            if controller == .youtubeMusic, let url = URL(string: "https://github.com/th-ch/youtube-music") {
                Link("View on GitHub: th-ch/youtube-music", destination: url)
                    .font(.subheadline)
                    .padding(.leading, 44)
                    .padding(.top, -6)
                    .padding(.bottom, 10)
            }
        }
        .background(isSelected ? Color.accentColor.opacity(0.12) : .clear)
    }
}


extension MediaControllerType {
    var description: String {
        switch self {
        case .nowPlaying:
            return String(localized: "Works with most media apps, including browsers, to detect what's playing. Note: This may be removed in a future macOS version.")
        case .netEaseCloudMusic:
            return String(localized: "Uses macOS Now Playing when the NetEase Cloud Music desktop app is the active media source.")
        case .qqMusic:
            return String(localized: "Uses macOS Now Playing when the QQ Music desktop app is the active media source.")
        case .yandexMusic:
            return String(localized: "Uses macOS Now Playing when the Yandex Music desktop app is the active media source.")
        case .spotify:
            return String(localized: "Connects directly to the Spotify app.")
        case .appleMusic:
            return String(localized: "Connects directly to the Apple Music app.")
        case .youtubeMusic:
            return String(localized: "Requires a third-party client with API plugin enabled.")
        case .amazonMusic:
            return String(localized: "Uses macOS Now Playing when the Amazon Music app is the active media source. Playback controls follow the system Now Playing target. Scrubbing the timeline may not work if the Amazon Music app does not support remote seek.")
        case .tidal:
            return String(localized: "Uses macOS Now Playing when the TIDAL app is the active media source. Playback controls follow the system Now Playing target. Scrubbing, shuffle, or repeat may not work if TIDAL does not support the corresponding remote command.")
        case .cider:
            return String(localized: "Uses macOS Now Playing when Cider is the active media source. Playback controls follow the system Now Playing target.")
        }
    }
}

#Preview {
    MusicControllerSelectionView(selection: .constant(.appleMusic))
        .frame(width: 580, height: 560)
}
