import Foundation

/// Stable preference identifiers; independent of the displayed tab labels.
enum NotchOpenDestination: String, CaseIterable {
    case automatic, lastUsed, home, shelf, timer, stats, llmUsage, notes, terminal

    var isFixed: Bool { self != .automatic && self != .lastUsed }

    static func selected(_ raw: String, rememberLast: Bool) -> Self {
        guard !raw.isEmpty else { return rememberLast ? .lastUsed : .automatic }
        return Self(rawValue: raw) ?? .automatic
    }

    /// Returns nil for the existing automatic and last-used paths.
    func resolved(available: [Self]) -> Self? {
        guard isFixed else { return nil }
        return available.contains(self) ? self : (available.contains(.home) ? .home : available.first)
    }
}

/// How long "Remember last tab" keeps the last tab once the notch has closed.
/// After that the notch opens to Home again, as it does with "Automatic".
enum RememberedTabTimeout {
    /// Stored value for "Never": the last tab is kept until another one is picked.
    static let never: TimeInterval = 0

    /// Choices offered in Settings, in seconds.
    static let presets: [TimeInterval] = [2, 5, 10, 30, 60, 300]

    /// True once the notch has stayed closed for `timeout`. Nothing expires
    /// with "Never", or before the notch has closed for the first time.
    static func hasExpired(closedAt: Date?, now: Date, timeout: TimeInterval) -> Bool {
        guard timeout > 0, let closedAt else { return false }
        return now.timeIntervalSince(closedAt) >= timeout
    }

    /// "2 seconds", "1 minute", in the user's language.
    static func label(for timeout: TimeInterval) -> String {
        Duration.seconds(timeout).formatted(.units(allowed: [.minutes, .seconds], width: .wide))
    }
}

struct StandardNotchTabAvailability {
    var home: Bool
    var shelf: Bool
    var timer: Bool
    var stats: Bool
    var llmUsage: Bool
    var notes: Bool
    var terminal: Bool

    var available: [NotchOpenDestination] {
        let tabs: [(NotchOpenDestination, Bool)] = [(.home, home), (.shelf, shelf), (.timer, timer), (.stats, stats),
         (.llmUsage, llmUsage), (.notes, notes), (.terminal, terminal)]
        return tabs.compactMap { $0.1 ? $0.0 : nil }
    }
}
