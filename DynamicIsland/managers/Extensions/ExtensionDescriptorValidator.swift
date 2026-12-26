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

import Foundation
import AtollExtensionKit

struct ExtensionDescriptorValidator {
    static func validate(_ descriptor: AtollLiveActivityDescriptor) throws {
        guard descriptor.isValid else {
            throw ExtensionValidationError.invalidDescriptor("Missing mandatory fields")
        }
        guard descriptor.leadingIcon.isValid else {
            throw ExtensionValidationError.invalidDescriptor("Invalid leading icon data")
        }
        if let badge = descriptor.badgeIcon {
            guard badge.isValid else {
                throw ExtensionValidationError.invalidDescriptor("Invalid badge icon data")
            }
        }
        if descriptor.metadata.count > 32 {
            throw ExtensionValidationError.invalidDescriptor("Metadata keys must be ≤ 32")
        }
    }

    static func validate(_ descriptor: AtollLockScreenWidgetDescriptor) throws {
        guard descriptor.isValid else {
            throw ExtensionValidationError.invalidDescriptor("Missing mandatory fields")
        }
        guard descriptor.content.count <= 12 else {
            throw ExtensionValidationError.invalidDescriptor("Too many content elements")
        }
        guard descriptor.size.width <= 480, descriptor.size.height <= 280 else {
            throw ExtensionValidationError.invalidDescriptor("Widget exceeds size limits")
        }
    }

    static func validate(_ descriptor: AtollNotchExperienceDescriptor) throws {
        if let preferredHeight = descriptor.tab?.preferredHeight {
            guard preferredHeight.isFinite else {
                throw ExtensionValidationError.invalidDescriptor("Tab preferred height must be finite")
            }
        }

        // AtollExtensionKit's convenience check rejects tab heights above 420,
        // but that is not the host's window ceiling. For a taller request,
        // validate every other field through the kit using a copy normalized
        // to its limit, then accept the original descriptor unchanged.
        let validated: AtollNotchExperienceDescriptor
        if let tab = descriptor.tab,
           let preferredHeight = tab.preferredHeight,
           preferredHeight > 420 {
            let normalizedTab = AtollNotchExperienceDescriptor.TabConfiguration(
                title: tab.title,
                iconSymbolName: tab.iconSymbolName,
                badgeIcon: tab.badgeIcon,
                preferredHeight: 420,
                appearance: tab.appearance,
                sections: tab.sections,
                webContent: tab.webContent,
                allowWebInteraction: tab.allowWebInteraction,
                contentLayout: tab.contentLayout,
                footnote: tab.footnote
            )
            validated = AtollNotchExperienceDescriptor(
                id: descriptor.id,
                bundleIdentifier: descriptor.bundleIdentifier,
                priority: descriptor.priority,
                accentColor: descriptor.accentColor,
                metadata: descriptor.metadata,
                tab: normalizedTab,
                minimalistic: descriptor.minimalistic,
                durationHint: descriptor.durationHint
            )
        } else {
            validated = descriptor
        }

        guard validated.isValid else {
            throw ExtensionValidationError.invalidDescriptor("Missing mandatory fields")
        }
        if let durationHint = descriptor.durationHint {
            guard durationHint > 0, durationHint <= 21_600 else {
                throw ExtensionValidationError.invalidDescriptor("Duration hint must be between 0 and 6 hours")
            }
        }
    }
}
