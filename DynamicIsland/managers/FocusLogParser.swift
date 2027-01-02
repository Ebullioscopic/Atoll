/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

import Foundation

enum FocusLogEvent: Equatable {
    case metadata(identifier: String?, name: String?, isActive: Bool?)
    case deactivated(identifier: String?)
}

enum FocusNotificationParsing {
    static let identifierPattern: NSRegularExpression? = {
        let pattern = "com\\.apple\\.(?:focus|donotdisturb|sleep)[A-Za-z0-9_.-]*"
        return try? NSRegularExpression(pattern: pattern, options: [])
    }()

    static let identifierDetailPatterns: [NSRegularExpression] = {
        let patterns = [
            "modeIdentifier:\\s*'([^'\\s]+)'",
            "activityIdentifier:\\s*([A-Za-z0-9._-]+)",
            "semanticModeIdentifier:\\s*([A-Za-z0-9._-]+)"
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0, options: []) }
    }()

    static let namePatterns: [NSRegularExpression] = {
        let patterns = [
            "(?i)(?:focusModeName|focusMode|displayName|name)\\s*=\\s*\"([^\"]+)\"",
            "(?i)(?:focusModeName|focusMode|displayName|name)\\s*=\\s*([^;\\n]+)",
            "activityDisplayName:\\s*([^;>\\n]+)",
            "semanticType:\\s*([A-Za-z][A-Za-z0-9 _-]+)",
            "modeIdentifier:\\s*'com\\.apple\\.focus\\.([A-Za-z0-9._-]+)'"
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0, options: []) }
    }()

    static let subsystemTagPattern: NSRegularExpression? = {
        try? NSRegularExpression(pattern: "\\[[A-Za-z0-9_.-]+:[A-Za-z0-9_.-]+\\]", options: [])
    }()

    static let deactivationPatterns: [NSRegularExpression] = {
        let patterns = [
            "(?i)active mode assertion\\s*[:=]\\s*\\(?null\\)?(?![A-Za-z0-9._-])",
            "(?i)\\bactiveModeIdentifier\\s*[:=]\\s*(?:\\(null\\)|nil)(?![A-Za-z0-9._-])",
            "(?i)\\bsemanticModeIdentifier\\s*[:=]\\s*(?:\\(null\\)|nil)(?![A-Za-z0-9._-])"
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0, options: []) }
    }()

    static let startingPattern: NSRegularExpression? = {
        try? NSRegularExpression(pattern: "(?i)\\bstarting\\s*[:=]\\s*([01])(?![0-9])", options: [])
    }()
}

enum FocusMetadataDecoder {
    static func cleanedString(_ string: String) -> String {
        var trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        trimmed = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
        return trimmed
    }

    static func normalizedIdentifier(_ string: String?) -> String? {
        guard let string else { return nil }
        let cleaned = cleanedString(string)
        let lower = cleaned.lowercased()
        guard !cleaned.isEmpty, lower != "(null)", lower != "nil" else { return nil }
        return cleaned
    }

    static func normalizedName(_ string: String?) -> String? {
        guard let string else { return nil }
        let cleaned = cleanedString(string)
        guard !cleaned.isEmpty, cleaned.lowercased() != "(null)" else { return nil }
        return cleaned
    }

    static func extractIdentifier(from description: String) -> String? {
        let fullRange = NSRange(description.startIndex..<description.endIndex, in: description)

        if let regex = FocusNotificationParsing.identifierPattern,
           let match = regex.firstMatch(in: description, options: [], range: fullRange),
           match.numberOfRanges > 0,
           let identifierRange = Range(match.range(at: 0), in: description),
           let candidate = normalizedIdentifier(String(description[identifierRange])) {
            return candidate
        }

        for regex in FocusNotificationParsing.identifierDetailPatterns {
            if let match = regex.firstMatch(in: description, options: [], range: fullRange),
               match.numberOfRanges > 1,
               let identifierRange = Range(match.range(at: 1), in: description),
               let candidate = normalizedIdentifier(String(description[identifierRange])) {
                return candidate
            }
        }

        return nil
    }

    static func extractName(from description: String) -> String? {
        let fullRange = NSRange(description.startIndex..<description.endIndex, in: description)

        for regex in FocusNotificationParsing.namePatterns {
            if let match = regex.firstMatch(in: description, options: [], range: fullRange),
               match.numberOfRanges > 1,
               let nameRange = Range(match.range(at: 1), in: description),
               let candidate = normalizedName(String(description[nameRange])) {
                return candidate
            }
        }

        return nil
    }
}

enum FocusLogLineParser {
    static func parse(_ line: String) -> FocusLogEvent? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("Filtering the log data") || trimmed.hasPrefix("Timestamp") {
            return nil
        }

        // Strip unified-log `[subsystem:category]` tags so a subsystem such as
        // `[com.apple.donotdisturb:Resolver]` is never mistaken for a mode identifier.
        let message: String
        if let tagRegex = FocusNotificationParsing.subsystemTagPattern {
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            message = tagRegex.stringByReplacingMatches(in: trimmed, options: [], range: range, withTemplate: "")
        } else {
            message = trimmed
        }

        let fullRange = NSRange(message.startIndex..<message.endIndex, in: message)

        // Explicit null/nil mode markers indicate no active Focus mode.
        if FocusNotificationParsing.deactivationPatterns.contains(where: {
            $0.firstMatch(in: message, options: [], range: fullRange) != nil
        }) {
            return .deactivated(identifier: nil)
        }

        var updatedIdentifier: String?
        var updatedName: String?

        // Special-case parsing for donotdisturbd logs which include a full DNDMode description.
        // Example: <DNDMode: ... name: Lock In; modeIdentifier: com.apple.donotdisturb.mode.graduationcap.fill; ...>
        if message.contains("<DNDMode:") {
            func extractField(_ key: String) -> String? {
                guard let r = message.range(of: key) else { return nil }
                let suffix = message[r.upperBound...]
                guard let end = suffix.range(of: ";") else { return nil }
                return suffix[..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            }

            updatedIdentifier = FocusMetadataDecoder.normalizedIdentifier(extractField("modeIdentifier:"))
            updatedName = FocusMetadataDecoder.normalizedName(extractField("name:"))
        }

        if updatedIdentifier == nil {
            updatedIdentifier = FocusMetadataDecoder.extractIdentifier(from: message)
        }

        if updatedName == nil {
            updatedName = FocusMetadataDecoder.extractName(from: message)
        }

        // duetexpertd `semanticModeIdentifier` events report `starting: 0` when Focus ends
        // and `starting: 1` when Focus starts.
        if let startingRegex = FocusNotificationParsing.startingPattern,
           let match = startingRegex.firstMatch(in: message, options: [], range: fullRange),
           match.numberOfRanges > 1,
           let valueRange = Range(match.range(at: 1), in: message) {
            if message[valueRange] == "0" {
                return .deactivated(identifier: updatedIdentifier)
            }
            guard updatedIdentifier != nil || updatedName != nil else { return nil }
            return .metadata(identifier: updatedIdentifier, name: updatedName, isActive: true)
        }

        guard updatedIdentifier != nil || updatedName != nil else { return nil }
        return .metadata(identifier: updatedIdentifier, name: updatedName, isActive: nil)
    }
}

struct FocusLogStateTracker {
    private(set) var lastIdentifier: String?
    private(set) var lastName: String?

    mutating func clear() {
        lastIdentifier = nil
        lastName = nil
    }

    mutating func apply(_ event: FocusLogEvent) -> FocusLogEvent? {
        switch event {
        case .deactivated(let endedIdentifier):
            let normalizedEnded = FocusMetadataDecoder.normalizedIdentifier(endedIdentifier)
            if let ended = normalizedEnded,
               let current = FocusMetadataDecoder.normalizedIdentifier(lastIdentifier),
               current.caseInsensitiveCompare(ended) != .orderedSame {
                return nil
            }
            lastIdentifier = nil
            lastName = nil
            return .deactivated(identifier: normalizedEnded)

        case .metadata(let identifier, let name, let isActive):
            let nextIdentifier = FocusMetadataDecoder.normalizedIdentifier(identifier)
            let nextName = FocusMetadataDecoder.normalizedName(name)

            if let nextIdentifier {
                if let current = FocusMetadataDecoder.normalizedIdentifier(lastIdentifier),
                   current.caseInsensitiveCompare(nextIdentifier) != .orderedSame,
                   nextName == nil {
                    lastName = nil
                }
                lastIdentifier = nextIdentifier
            }

            if let nextName {
                lastName = nextName
            }

            guard lastIdentifier != nil || lastName != nil else { return nil }
            return .metadata(identifier: lastIdentifier, name: lastName, isActive: isActive)
        }
    }

    static func shouldDeactivate(
        endedIdentifier: String?,
        currentIdentifier: String,
        defaultIdentifier: String = "com.apple.donotdisturb.mode"
    ) -> Bool {
        guard let ended = FocusMetadataDecoder.normalizedIdentifier(endedIdentifier) else { return true }
        guard let current = FocusMetadataDecoder.normalizedIdentifier(currentIdentifier) else { return true }
        let lowerCurrent = current.lowercased()
        if lowerCurrent == "com.apple.focus" || lowerCurrent == defaultIdentifier.lowercased() {
            return true
        }
        return current.caseInsensitiveCompare(ended) == .orderedSame
    }
}
