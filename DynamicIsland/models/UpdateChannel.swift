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

/// The update channel determines which Sparkle appcast feed the app checks.
enum UpdateChannel: String, CaseIterable, Identifiable, Codable, Defaults.Serializable {
    /// Self-hosted update channel owned by the iuin8/Atoll fork.
    case fork
    case stable
    case beta
    case alpha
    case nightly
    case dev

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fork:    return "Fork (iuin8/Atoll)"
        case .stable:  return String(localized: "Stable")
        case .beta:    return String(localized: "Beta")
        case .alpha:   return String(localized: "Alpha")
        case .nightly: return String(localized: "Nightly")
        case .dev:     return String(localized: "Dev")
        }
    }

    var description: String {
        switch self {
        case .fork:    return String(localized: "Updates published from the iuin8/Atoll fork")
        case .stable:  return String(localized: "Production releases, thoroughly tested")
        case .beta:    return String(localized: "Pre-release builds, mostly stable")
        case .alpha:   return String(localized: "Early testing builds, may have issues")
        case .nightly: return String(localized: "Bleeding edge, built daily from dev")
        case .dev:     return String(localized: "Local development build from Xcode")
        }
    }

    var feedURL: URL {
        // Every build of this fork resolves to our own channel branch. Legacy
        // saved channel values (stable/beta/alpha/nightly/dev) map here too so
        // an old preference can never pull an upstream build.
        return URL(string: "https://raw.githubusercontent.com/iuin8/Atoll/update-channel/Updates/appcast.xml")!
    }

    /// A color used for the channel badge in the UI.
    var badgeColor: NSColor {
        switch self {
        case .fork:    return .systemTeal
        case .stable:  return .systemGreen
        case .beta:    return .systemBlue
        case .alpha:   return .systemOrange
        case .nightly: return .systemPurple
        case .dev:     return .systemYellow
        }
    }

    /// An SF Symbol icon for the channel badge.
    var badgeIcon: String {
        switch self {
        case .fork:    return "arrow.triangle.branch"
        case .stable:  return "checkmark.seal.fill"
        case .beta:    return "testtube.2"
        case .alpha:   return "flask.fill"
        case .nightly: return "moon.stars.fill"
        case .dev:     return "hammer.fill"
        }
    }

    /// The channel this fork build belongs to. The fork ships only its own feed;
    /// legacy channel cases remain only so old saved values still decode and
    /// then resolve to the same fork-owned feed.
    static var buildChannel: UpdateChannel {
        return .fork
    }

    /// The fork exposes only its own channel; upstream channels are not selectable.
    static var availableChannels: [UpdateChannel] {
        return [.fork]
    }
}
