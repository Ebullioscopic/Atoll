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

/// Wall-clock model of the mirrored Clock timer.
///
/// Clock only logs its remaining time while its timer view is on screen, so the
/// mirror keeps an end date and counts down from it. State changes come from the
/// timer daemon (`mobiletimerd`), which logs every add/update no matter which app
/// made it, so a pause or cancel is seen even when Clock is in the background.
struct ClockTimerMirror: Equatable {
    enum TimerState: Equatable {
        case running
        case paused
        case stopped
        case fired
        case other
    }

    struct TimerRecord: Equatable {
        let identifier: String
        let state: TimerState
        let title: String?
        let duration: TimeInterval?
        let fireDate: Date?

        init(identifier: String, state: TimerState, title: String? = nil, duration: TimeInterval? = nil, fireDate: Date? = nil) {
            self.identifier = identifier.uppercased()
            self.state = state
            self.title = title
            self.duration = duration
            self.fireDate = fireDate
        }
    }

    enum Event: Equatable {
        /// A timer was created (it starts running at the event time).
        case added(TimerRecord)
        /// The daemon stored a new state for a timer.
        case updated(TimerRecord)
        /// The daemon's scheduled alerts; only running timers are scheduled.
        case scheduled([TimerRecord])
        /// The soonest scheduled timer changed; nil when nothing is scheduled.
        case nextTimerChanged(String?)
        case nextTrigger(identifier: String, date: Date)
        /// Remaining time reported by Clock's on-screen timer (no identifier).
        case clockUIRemaining(TimeInterval)
    }

    enum Phase: Equatable {
        /// Running, waiting for the daemon's trigger date to learn when it ends.
        case awaitingEndDate
        case running(endDate: Date)
        case paused(remaining: TimeInterval)
        case finished
    }

    enum Effect: Equatable {
        case none
        case changed
        case ended(completed: Bool)
        /// Our timer left the schedule without a state change being logged.
        case needsVerification
    }

    /// Drift tolerated before a reported time replaces the computed end date.
    static let resyncThreshold: TimeInterval = 1.5
    /// How long a trigger date logged just before its state change stays usable.
    static let triggerFreshness: TimeInterval = 3

    private(set) var identifier: String?
    private(set) var title: String?
    private(set) var duration: TimeInterval = 0
    private(set) var phase: Phase?

    private var pendingTrigger: (identifier: String, date: Date, seenAt: Date)?

    var isTracking: Bool { identifier != nil && phase != nil }

    var isCountingDown: Bool {
        switch phase {
        case .running, .awaitingEndDate: return true
        default: return false
        }
    }

    func remaining(at now: Date) -> TimeInterval? {
        switch phase {
        case .running(let endDate): return max(0, endDate.timeIntervalSince(now))
        case .paused(let remaining): return remaining
        case .finished: return 0
        case .awaitingEndDate, nil: return nil
        }
    }

    static func == (lhs: ClockTimerMirror, rhs: ClockTimerMirror) -> Bool {
        lhs.identifier == rhs.identifier && lhs.title == rhs.title
            && lhs.duration == rhs.duration && lhs.phase == rhs.phase
    }

    mutating func reset() {
        identifier = nil
        title = nil
        duration = 0
        phase = nil
        pendingTrigger = nil
    }

    mutating func apply(_ event: Event, at time: Date) -> Effect {
        switch event {
        case .added(let record):
            return applyRecord(record, at: time, isNew: true)
        case .updated(let record):
            return applyRecord(record, at: time, isNew: false)
        case .scheduled(let records):
            return applyScheduled(records, at: time)
        case .nextTimerChanged(let next):
            guard isCountingDown else { return .none }
            if let next, next.uppercased() == identifier { return .none }
            // With nothing scheduled our timer cannot be running; a different
            // soonest timer says nothing, since several timers can run at once.
            return next == nil ? .needsVerification : .none
        case .nextTrigger(let id, let date):
            let id = id.uppercased()
            pendingTrigger = (id, date, time)
            guard id == identifier else { return .none }
            return applyEndDate(date, at: time)
        case .clockUIRemaining(let remaining):
            guard identifier != nil, remaining > 0 else { return .none }
            return applyEndDate(time.addingTimeInterval(remaining), at: time)
        }
    }

    /// Called when the bridge confirmed (via Clock's UI) that our timer is paused.
    mutating func confirmPaused(at time: Date) -> Effect {
        guard isCountingDown else { return .none }
        return pause(at: time)
    }

    /// Ends the mirror; `completed` is true when the timer had run out.
    mutating func end(at time: Date) -> Effect {
        guard isTracking else {
            reset()
            return .none
        }
        let completed: Bool
        switch phase {
        case .finished:
            completed = true
        case .running(let endDate):
            completed = endDate.timeIntervalSince(time) <= Self.resyncThreshold
        default:
            completed = false
        }
        reset()
        return .ended(completed: completed)
    }

    // MARK: - Transitions

    private mutating func applyRecord(_ record: TimerRecord, at time: Date, isNew: Bool) -> Effect {
        let isOurs = record.identifier == identifier

        if !isOurs {
            // Several timers can exist; keep following ours while it is active.
            guard record.state == .running, !(isTracking && phase != .finished) else { return .none }
            // Keep a trigger date logged just before this timer's state change.
            let trigger = pendingTrigger
            reset()
            pendingTrigger = trigger
            identifier = record.identifier
        }

        if let title = record.title {
            self.title = title
        }
        if let duration = record.duration, duration > 0 {
            self.duration = duration
        }

        switch record.state {
        case .running:
            return start(record, at: time, isNew: isNew)
        case .paused:
            return pause(at: time)
        case .fired:
            guard phase != .finished else { return .none }
            phase = .finished
            pendingTrigger = nil
            return .changed
        case .stopped:
            return end(at: time)
        case .other:
            return .none
        }
    }

    private mutating func start(_ record: TimerRecord, at time: Date, isNew: Bool) -> Effect {
        if let fireDate = record.fireDate {
            return setRunning(until: fireDate, at: time)
        }
        if let trigger = pendingTrigger, trigger.identifier == record.identifier,
           abs(trigger.seenAt.timeIntervalSince(time)) <= Self.triggerFreshness {
            return setRunning(until: trigger.date, at: time)
        }
        switch phase {
        case .running:
            return .none
        case .paused(let remaining):
            return setRunning(until: time.addingTimeInterval(remaining), at: time)
        case .awaitingEndDate:
            return .none
        case .finished, nil:
            if isNew, let duration = record.duration, duration > 0 {
                return setRunning(until: time.addingTimeInterval(duration), at: time)
            }
            // A resumed timer's remaining time is unknown until the daemon
            // logs its trigger date.
            phase = .awaitingEndDate
            return .none
        }
    }

    private mutating func pause(at time: Date) -> Effect {
        pendingTrigger = nil
        switch phase {
        case .running(let endDate):
            phase = .paused(remaining: max(0, endDate.timeIntervalSince(time)))
            return .changed
        case .awaitingEndDate:
            // Remaining time unknown; nothing trustworthy to show.
            return end(at: time)
        case .paused, .finished, nil:
            return .none
        }
    }

    private mutating func applyScheduled(_ records: [TimerRecord], at time: Date) -> Effect {
        for record in records where record.state == .running {
            if let fireDate = record.fireDate {
                pendingTrigger = (record.identifier, fireDate, time)
            }
        }

        if let identifier, isCountingDown {
            guard let ours = records.first(where: { $0.identifier == identifier }) else {
                return .needsVerification
            }
            if let fireDate = ours.fireDate {
                return applyEndDate(fireDate, at: time)
            }
            return .none
        }

        guard !isTracking || phase == .finished,
              let running = records.first(where: { $0.state == .running && $0.fireDate != nil }) else {
            return .none
        }
        return applyRecord(running, at: time, isNew: false)
    }

    private mutating func applyEndDate(_ endDate: Date, at time: Date) -> Effect {
        switch phase {
        case .awaitingEndDate:
            return setRunning(until: endDate, at: time)
        case .running(let current):
            guard abs(current.timeIntervalSince(endDate)) > Self.resyncThreshold else { return .none }
            return setRunning(until: endDate, at: time)
        default:
            return .none
        }
    }

    private mutating func setRunning(until endDate: Date, at time: Date) -> Effect {
        if case .running(let current) = phase, abs(current.timeIntervalSince(endDate)) <= Self.resyncThreshold {
            return .none
        }
        phase = .running(endDate: endDate)
        if duration <= 0 {
            duration = max(0, endDate.timeIntervalSince(time))
        }
        return .changed
    }
}

/// Turns `com.apple.mobiletimer.logging` messages into `ClockTimerMirror` events.
enum ClockTimerLogParser {
    static func events(from message: String, triggerDateFormatters: [DateFormatter] = defaultTriggerFormatters) -> [ClockTimerMirror.Event] {
        var events: [ClockTimerMirror.Event] = []

        if message.contains("didAddTimers") {
            events += records(in: message).map { .added($0) }
        }

        if let range = message.range(of: "toTimers:"), message.contains("didUpdateTimers") {
            events += records(in: String(message[range.upperBound...])).map { .updated($0) }
        }

        if message.contains("Found current timer:") {
            events += records(in: message).map { .updated($0) }
        }

        if let alerts = scheduledAlertsSection(of: message) {
            events.append(.scheduled(scheduledRecords(in: alerts, formatters: triggerDateFormatters)))
        }

        if let token = firstMatch("next timer changed:\\s*(\\S+)", in: message) {
            let cleaned = token.trimmingCharacters(in: CharacterSet(charactersIn: "<>()"))
            events.append(.nextTimerChanged(isUUID(cleaned) ? cleaned.uppercased() : nil))
        }

        if message.contains("has next trigger"),
           let id = firstMatch("([0-9A-Fa-f-]{36}) has next trigger", in: message),
           let dateString = firstMatch("trigger: Alert; date: \"([^\"]+)\"", in: message),
           let date = parseTriggerDate(dateString, formatters: triggerDateFormatters) {
            events.append(.nextTrigger(identifier: id, date: date))
        }

        if let value = firstMatch("(?<![A-Za-z])remainingTime:\\s*(-?[0-9.]+)", in: message),
           let remaining = Double(value) {
            events.append(.clockUIRemaining(remaining))
        }

        return events
    }

    // The daemon writes trigger dates with full date and time styles in the
    // user's locale (e.g. "Monday, November 30, 2026 at 11:20:16 PM India Standard Time").
    static let defaultTriggerFormatters: [DateFormatter] = [Locale.current, Locale(identifier: "en_US")].map { locale in
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .full
        formatter.timeStyle = .full
        return formatter
    }

    static func parseTriggerDate(_ string: String, formatters: [DateFormatter]) -> Date? {
        for formatter in formatters {
            if let date = formatter.date(from: string) {
                return date
            }
        }
        return nil
    }

    static func records(in text: String) -> [ClockTimerMirror.TimerRecord] {
        matches("<MT(?:Mutable)?Timer:0x[0-9a-fA-F]+ TimerID:", in: text).compactMap { start in
            record(in: String(text[start...]), fireDate: nil)
        }
    }

    private static func record(in text: String, fireDate: Date?) -> ClockTimerMirror.TimerRecord? {
        // Only look at this timer's own fields, not the next entry's.
        let end = text.range(of: "timerContext:")?.upperBound ?? text.endIndex
        let entry = String(text[..<end])
        guard let id = firstMatch("TimerID:\\s*([0-9A-Fa-f-]{36})", in: entry) else { return nil }
        let rawTitle = firstMatch("Title: (.*?), state:", in: entry)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (rawTitle?.isEmpty == false && rawTitle != "(null)") ? rawTitle : nil
        let duration = firstMatch("duration:([0-9]+(?:\\.[0-9]+)?)", in: entry).flatMap(Double.init)
        return ClockTimerMirror.TimerRecord(
            identifier: id,
            state: state(firstMatch("state:([A-Za-z]+)", in: entry)),
            title: title,
            duration: duration,
            fireDate: fireDate
        )
    }

    private static func scheduledAlertsSection(of message: String) -> String? {
        guard let start = message.range(of: "scheduled timers: Alerts:") else { return nil }
        let rest = message[start.upperBound...]
        let end = rest.range(of: "Notifications:")?.lowerBound ?? rest.endIndex
        return String(rest[..<end])
    }

    private static func scheduledRecords(in alerts: String, formatters: [DateFormatter]) -> [ClockTimerMirror.TimerRecord] {
        alerts.components(separatedBy: "<MTScheduledObject:").dropFirst().compactMap { chunk in
            let fireDate = firstMatch("trigger: Alert; date: \"([^\"]+)\"", in: chunk)
                .flatMap { parseTriggerDate($0, formatters: formatters) }
            return record(in: chunk, fireDate: fireDate)
        }
    }

    private static func state(_ raw: String?) -> ClockTimerMirror.TimerState {
        switch raw?.lowercased() {
        case "running": return .running
        case "paused": return .paused
        case "stopped": return .stopped
        case let value? where value.hasPrefix("fire"): return .fired
        default: return .other
        }
    }

    private static func isUUID(_ string: String) -> Bool {
        UUID(uuidString: string) != nil
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private static func matches(_ pattern: String, in text: String) -> [String.Index] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text)?.lowerBound
        }
    }
}
