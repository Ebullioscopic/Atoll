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
import ApplicationServices
import Combine
import Defaults
import Foundation
import OSLog
import os

final class SystemTimerBridge: ObservableObject {
    static let shared = SystemTimerBridge()

    private let logger = os.Logger(subsystem: "com.Ebullioscopic.Atoll", category: "SystemTimerBridge")

    // Cached so layout reads (allowsManualInteraction) don't enumerate running apps.
    @Published private(set) var canControlClockTimer = false

    private struct TimerMetadata: Equatable {
        enum State: Int {
            case stopped = 1
            case running = 2
            case paused = 3
            case fired = 4
            case unknown = 0

            var isActive: Bool {
                switch self {
                case .running, .paused:
                    return true
                default:
                    return false
                }
            }
        }

        let identifier: String
        let title: String
        let duration: TimeInterval
        let lastModified: Date?
        let firedDate: Date?
        let state: State
    }

    private struct ParsedTimerString {
        let raw: String
        let remaining: TimeInterval
        let paused: Bool
    }

    private let domain = "com.apple.mobiletimerd" as CFString
    private let preferencesPath = (NSHomeDirectory() as NSString)
        .appendingPathComponent("Library/Preferences/com.apple.mobiletimerd.plist")
    private let queue = DispatchQueue(label: "com.dynamicisland.systemtimer.bridge", qos: .userInitiated)

    private var metadata: TimerMetadata?
    private var initialTotalDuration: TimeInterval?
    private var latestRemaining: TimeInterval?
    private var latestPaused: Bool = false
    private var latestUpdateTimestamp: Date?

    private var logProcess: Process?
    private var logPipe: Pipe?
    private var logBuffer = Data()
    private var logRestartWorkItem: DispatchWorkItem?
    private var logStartedAt: Date?
    private var logRestartPolicy = LogStreamRestartPolicy()
    private var mirror = ClockTimerMirror()
    private var verificationWorkItem: DispatchWorkItem?
    private let mirrorVerificationDelay: TimeInterval = 1.5
    private var nonJSONLogLineCount = 0

    // Coalesce high-frequency timer updates onto main; unthrottled firehose freezes the menu bar.
    private struct PendingMainUpdate {
        let remaining: TimeInterval
        /// When set, remaining time is recomputed from it at delivery.
        var endDate: Date? = nil
        let total: TimeInterval
        let paused: Bool
        let name: String
    }
    private var pendingMainUpdate: PendingMainUpdate?
    private var mainDispatchScheduled = false
    private var lastMainDispatch: Date?
    private let minMainDispatchInterval: TimeInterval = 0.25
    private let maxLogBufferBytes = 1_048_576 // 1 MB; drop backlog beyond this

    private var menuExtra: AXUIElement?
    private var fileDescriptor: CInt = -1
    private var fileMonitor: DispatchSourceFileSystemObject?
    private var ticker: DispatchSourceTimer?
    private var defaultsCancellable: AnyCancellable?
    private var workspaceCancellables = Set<AnyCancellable>()

    private var didWarnAboutAccessibility = false

    private func refreshClockControlCapability() {
        canControlClockTimer = Defaults[.mirrorSystemTimer]
            && AXIsProcessTrusted()
            && !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.clock").isEmpty
    }

    private func observeClockAppLifecycle() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceCancellables.insert(
            center.publisher(for: NSWorkspace.didLaunchApplicationNotification)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] note in
                    guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                          app.bundleIdentifier == "com.apple.clock" else { return }
                    self?.refreshClockControlCapability()
                }
        )
        workspaceCancellables.insert(
            center.publisher(for: NSWorkspace.didTerminateApplicationNotification)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] note in
                    guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                          app.bundleIdentifier == "com.apple.clock" else { return }
                    self?.refreshClockControlCapability()
                }
        )
        // AX trust can be granted while the app stays running; refresh on foreground.
        workspaceCancellables.insert(
            NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.refreshClockControlCapability()
                }
        )
    }

    private init() {
        logDebug("Initializing SystemTimerBridge (mirror enabled: \(Defaults[.mirrorSystemTimer]))")
        refreshClockControlCapability()
        observeClockAppLifecycle()
        defaultsCancellable = Defaults.publisher(.mirrorSystemTimer, options: [])
            .sink { [weak self] change in
                if change.newValue {
                    self?.logDebug("mirrorSystemTimer enabled via Defaults change")
                    self?.refreshClockControlCapability()
                    self?.startIfNeeded()
                } else {
                    self?.logDebug("mirrorSystemTimer disabled via Defaults change; stopping monitor")
                    self?.refreshClockControlCapability()
                    self?.stopMonitoring(clearTimer: true)
                }
            }

        if Defaults[.mirrorSystemTimer] {
            startIfNeeded()
        }
    }

    private func logDebug(_ message: String) {
        logger.debug("\(message, privacy: OSLogPrivacy.public)")
    }

    private func logInfo(_ message: String) {
        logger.info("\(message, privacy: OSLogPrivacy.public)")
    }

    private func logError(_ message: String) {
        logger.error("\(message, privacy: OSLogPrivacy.public)")
    }

    private func startIfNeeded() {
        queue.async { [weak self] in
            guard let self else { return }
            guard !self.isMonitoring else { return }
            self.logInfo("Starting monitoring pipeline")
            self.logRestartPolicy.reset()

            self.refreshMetadata()
            self.startFileMonitor()

            let logStarted = self.startLogStream()
            let hasAccessibility = AXIsProcessTrusted()

            self.logDebug("Log stream started: \(logStarted), AX trusted: \(hasAccessibility)")

            if !logStarted {
                if hasAccessibility {
                    self.logInfo("Falling back to Accessibility polling ticker")
                    self.setupTicker()
                } else {
                    self.logError("Unable to start log stream and missing Accessibility permission; timer mirroring inactive")
                    self.postAccessibilityWarningIfNeeded()
                }
            } else if !hasAccessibility {
                self.logDebug("Log stream active but Accessibility not trusted; AX fallback disabled")
                self.postAccessibilityWarningIfNeeded()
            }
        }
    }

    private var isMonitoring: Bool {
        logProcess != nil || ticker != nil || fileMonitor != nil
    }

    private func stopMonitoring(clearTimer: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.logInfo("Stopping monitoring pipeline (clearTimer: \(clearTimer))")

            self.stopLogStream()

            self.ticker?.cancel()
            self.ticker = nil

            self.fileMonitor?.cancel()
            self.fileMonitor = nil

            if self.fileDescriptor != -1 {
                close(self.fileDescriptor)
                self.fileDescriptor = -1
            }

            self.menuExtra = nil
            self.initialTotalDuration = nil
            self.metadata = nil
            self.latestRemaining = nil
            self.latestPaused = false
            self.latestUpdateTimestamp = nil
            self.mirror.reset()
            self.cancelMirrorVerification()
            self.logRestartWorkItem?.cancel()
            self.logRestartWorkItem = nil
            self.pendingMainUpdate = nil

            if clearTimer {
                self.logDebug("Clearing external timer state via TimerManager")
                DispatchQueue.main.async {
                    TimerManager.shared.endExternalTimer(triggerSmoothClose: false)
                }
            }
        }
    }

    private func setupTicker() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .seconds(1), leeway: .milliseconds(150))
        timer.setEventHandler { [weak self] in
            self?.pollMenuExtra()
        }
        timer.resume()
        ticker = timer
        logInfo("Accessibility ticker active")
    }

    @discardableResult
    private func startLogStream() -> Bool {
        if let process = logProcess, process.isRunning {
            return true
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        // Exclude MobileTimer XPC/alarm connection chatter, Clock's 4 Hz UI ticks and the
        // per-timer sound/storage dumps; pure noise that floods the pipe.
        let predicate = "subsystem == \"com.apple.mobiletimer.logging\""
            + " AND category IN {\"Timers\", \"App\"}"
            + " AND NOT eventMessage CONTAINS \"MTXPCConnectionProvider\""
            + " AND NOT eventMessage CONTAINS \"MTAlarmManager\""
            + " AND NOT eventMessage ENDSWITH \"timerTick\""
            + " AND NOT eventMessage CONTAINS \"returning timer\""
        process.arguments = [
            "stream",
            "--style",
            "ndjson",
            "--predicate",
            predicate,
            "--level",
            "debug"
        ]

        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = Pipe()

        logBuffer.removeAll(keepingCapacity: false)
        nonJSONLogLineCount = 0
        logPipe = outputPipe

        outputPipe.fileHandleForReading.readUntilEOF { [weak self] data in
            self?.queue.async { [weak self] in
                self?.consumeLogData(data)
            }
        }

        process.terminationHandler = { [weak self] _ in
            self?.queue.async { [weak self] in
                self?.handleLogStreamTermination()
            }
        }

        do {
            try process.run()
            logProcess = process
            logStartedAt = Date()
            logInfo("Log stream started (pid: \(process.processIdentifier))")
            return true
        } catch {
            logError("Failed to start log stream: \(error.localizedDescription)")
            outputPipe.fileHandleForReading.readabilityHandler = nil
            outputPipe.fileHandleForReading.closeFile()
            logPipe = nil
            return false
        }
    }

    private func stopLogStream() {
        logRestartWorkItem?.cancel()
        logRestartWorkItem = nil

        logPipe?.fileHandleForReading.readabilityHandler = nil
        logPipe?.fileHandleForReading.closeFile()
        logPipe = nil

        if let process = logProcess {
            process.terminationHandler = nil
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
                logInfo("Log stream terminated (pid: \(process.processIdentifier))")
            }
        }

        logProcess = nil
        logBuffer.removeAll(keepingCapacity: false)
    }

    private func handleLogStreamTermination() {
        logPipe?.fileHandleForReading.readabilityHandler = nil
        logPipe?.fileHandleForReading.closeFile()
        logPipe = nil
        logProcess = nil
        logBuffer.removeAll(keepingCapacity: false)
        let runtime = logStartedAt.map { Date().timeIntervalSince($0) } ?? 0
        logStartedAt = nil

        guard Defaults[.mirrorSystemTimer] else { return }

        if AXIsProcessTrusted(), ticker == nil {
            setupTicker()
        }

        guard let delay = logRestartPolicy.restartDelay(afterRuntime: runtime, baseDelay: 2.0) else {
            logError("Log stream keeps exiting right away (Developer Tools access denied?); not restarting it this session")
            return
        }

        logError("Log stream exited unexpectedly; scheduling restart")
        scheduleLogStreamRestart(after: delay)
    }

    private func scheduleLogStreamRestart(after delay: TimeInterval) {
        logRestartWorkItem?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.logRestartWorkItem = nil
            let started = self.startLogStream()
            if !started, AXIsProcessTrusted(), self.ticker == nil {
                self.setupTicker()
            }
        }

        logRestartWorkItem = workItem
        queue.asyncAfter(deadline: .now() + delay, execute: workItem)
        logDebug("Scheduled log stream restart in \(Int(delay))s")
    }

    private func consumeLogData(_ data: Data) {
        logBuffer.append(data)

        // Drop backlog if the stream outpaces parsing; prevents unbounded growth during a storm.
        if logBuffer.count > maxLogBufferBytes {
            logError("Log buffer exceeded \(maxLogBufferBytes) bytes; dropping backlog to protect the run loop")
            logBuffer.removeAll(keepingCapacity: false)
            return
        }

        while let newlineIndex = logBuffer.firstIndex(of: UInt8(10)) {
            let lineData = Data(logBuffer[..<newlineIndex])
            let removalIndex = logBuffer.index(after: newlineIndex)
            logBuffer.removeSubrange(..<removalIndex)
            guard !lineData.isEmpty else { continue }
            processLogLine(lineData)
        }
    }

    private func processLogLine(_ data: Data) {
        if let jsonObject = try? JSONSerialization.jsonObject(with: data, options: []),
           let payload = jsonObject as? [String: Any] {
            handleLogEvent(payload)
            return
        }

        handleDiscardedLogLine(data)
    }

    private func handleDiscardedLogLine(_ data: Data) {
        nonJSONLogLineCount += 1

        let shouldLogSample = nonJSONLogLineCount <= 3 || nonJSONLogLineCount.isMultiple(of: 50)
        guard shouldLogSample else { return }

        if let string = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !string.isEmpty {
            logDebug("Discarded non-JSON log line (count: \(nonJSONLogLineCount)): \(string)")
        } else {
            logDebug("Discarded non-JSON log line (count: \(nonJSONLogLineCount))")
        }
    }

    private func startFileMonitor() {
        let fd = open(preferencesPath, O_EVTONLY)
        guard fd != -1 else {
            logError("Unable to monitor preferences at \(preferencesPath)")
            return
        }

        fileDescriptor = fd
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .attrib, .rename],
            queue: queue
        )

        source.setEventHandler { [weak self] in
            self?.refreshMetadata()
        }

        source.setCancelHandler { [weak self] in
            guard let fd = self?.fileDescriptor, fd != -1 else { return }
            close(fd)
            self?.fileDescriptor = -1
        }

        source.resume()
        fileMonitor = source
        logDebug("Preferences file monitor armed")
    }

    private func pollMenuExtra() {
        guard Defaults[.mirrorSystemTimer] else { return }
        guard !TimerManager.shared.hasManualTimerRunning else {
            logDebug("Skipping AX poll: manual timer running")
            return
        }

        if logProcess != nil, mirror.isTracking {
            logDebug("Skipping AX poll: log stream already tracking timer")
            return
        }

        if menuExtra == nil {
            menuExtra = locateTimerMenuExtra()

            if menuExtra == nil {
                logDebug("Timer menu extra not found via AX")
                handleMissingMenuExtra()
                return
            }
            logDebug("Timer menu extra located via AX")
        }

        guard let element = menuExtra else { return }
        guard let parsed = extractTimerString(from: element) else {
            menuExtra = nil
            logDebug("Failed to extract timer string from AX element; clearing reference")
            handleMissingMenuExtra()
            return
        }

        latestRemaining = parsed.remaining
        latestPaused = parsed.paused

        logDebug("AX parsed remaining: \(parsed.remaining), paused: \(parsed.paused)")

        applyTimerUpdate(remaining: parsed.remaining, paused: parsed.paused)
    }

    private func applyTimerUpdate(remaining: TimeInterval, paused: Bool) {
        guard Defaults[.mirrorSystemTimer] else { return }
        guard !TimerManager.shared.hasManualTimerRunning else {
            logDebug("Ignoring timer update while manual timer active")
            return
        }
        guard remaining.isFinite else { return }

        logDebug("Applying timer update (remaining: \(remaining), paused: \(paused))")

        latestUpdateTimestamp = Date()

        let durationFromMetadata = metadata?.duration ?? 0
        if let metadata, metadata.state == .running || metadata.state == .paused {
            if durationFromMetadata > 0, (initialTotalDuration ?? 0) < durationFromMetadata {
                initialTotalDuration = durationFromMetadata
            }
        }

        if initialTotalDuration == nil {
            initialTotalDuration = max(durationFromMetadata, remaining)
        } else if remaining > (initialTotalDuration ?? 0) {
            initialTotalDuration = remaining
        }

        let baseTotal = max(durationFromMetadata, remaining > 0 ? remaining : 0)
        let total = initialTotalDuration ?? baseTotal

        let trimmedMetadataName = metadata?.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName: String

        if let name = trimmedMetadataName, !name.isEmpty {
            displayName = name
        } else {
            displayName = "Clock Timer"
        }

        scheduleMainUpdate(
            PendingMainUpdate(remaining: remaining, total: total, paused: paused, name: displayName)
        )
    }

    /// Throttles updates to ≤1/`minMainDispatchInterval` (latest wins); completion bypasses so end isn't dropped. Runs on serial `queue`, no locking needed.
    private func scheduleMainUpdate(_ update: PendingMainUpdate) {
        let isCompletion = update.remaining <= 0
        pendingMainUpdate = update

        if mainDispatchScheduled, !isCompletion { return }

        var delay: TimeInterval = 0
        if !isCompletion, let last = lastMainDispatch {
            let elapsed = Date().timeIntervalSince(last)
            if elapsed < minMainDispatchInterval {
                delay = minMainDispatchInterval - elapsed
            }
        }

        mainDispatchScheduled = true
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.flushMainUpdate()
        }
    }

    private func flushMainUpdate() {
        mainDispatchScheduled = false
        guard let update = pendingMainUpdate else { return }
        pendingMainUpdate = nil
        lastMainDispatch = Date()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let remaining = update.endDate.map { max(0, $0.timeIntervalSinceNow) } ?? update.remaining

            if remaining <= 0 {
                // Nothing to complete once the mirror closed or already finished locally.
                guard TimerManager.shared.isExternalTimerActive, !TimerManager.shared.isFinished else { return }
                self.logInfo("System timer reported completion")
                TimerManager.shared.completeExternalTimer()
                return
            }

            if TimerManager.shared.isExternalTimerActive {
                self.logDebug("Updating existing external timer (total: \(update.total))")
                TimerManager.shared.updateExternalTimer(
                    remaining: remaining,
                    totalDuration: update.total,
                    isPaused: update.paused,
                    name: update.name
                )
            } else {
                self.logInfo("Adopting system timer as external source (name: \(update.name))")
                TimerManager.shared.adoptExternalTimer(
                    name: update.name,
                    totalDuration: update.total,
                    remaining: remaining,
                    isPaused: update.paused
                )
            }
        }
    }

    private func handleMissingMenuExtra() {
        guard !mirror.isTracking else { return }
        guard TimerManager.shared.isExternalTimerActive else { return }

        logDebug("Timer menu extra missing; ending external timer")
        DispatchQueue.main.async {
            TimerManager.shared.endExternalTimer(triggerSmoothClose: true)
        }
    }

    private func handleLogEvent(_ payload: [String: Any]) {
        guard Defaults[.mirrorSystemTimer] else { return }
        guard !TimerManager.shared.hasManualTimerRunning else { return }
        guard let message = payload["eventMessage"] as? String, !message.isEmpty else { return }

        // No per-line log here: at firehose volume the os_log call is itself a bottleneck.
        let events = ClockTimerLogParser.events(from: message)
        guard !events.isEmpty else { return }

        // Anchor to when the event was logged, not when the pipe delivered it.
        let time = (payload["timestamp"] as? String).flatMap { Self.logTimestampFormatter.date(from: $0) } ?? Date()
        for event in events {
            handleMirrorEffect(mirror.apply(event, at: time), at: time)
        }
    }

    private static let logTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
        return formatter
    }()

    private func handleMirrorEffect(_ effect: ClockTimerMirror.Effect, at time: Date) {
        switch effect {
        case .none:
            return
        case .changed:
            cancelMirrorVerification()
            publishMirror()
        case .ended(let completed):
            cancelMirrorVerification()
            logInfo("Clock timer ended (completed: \(completed))")
            endExternalMirror(completed: completed)
        case .needsVerification:
            scheduleMirrorVerification(eventTime: time)
        }
    }

    /// Sends the mirror's state to TimerManager, which counts down locally from
    /// the end date; Clock only needs to be heard from when its state changes.
    private func publishMirror() {
        guard let phase = mirror.phase else { return }
        let trimmedTitle = mirror.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (trimmedTitle?.isEmpty == false) ? trimmedTitle! : "Clock Timer"

        let update: PendingMainUpdate
        switch phase {
        case .awaitingEndDate:
            return
        case .running(let endDate):
            let remaining = max(0, endDate.timeIntervalSinceNow)
            update = PendingMainUpdate(remaining: remaining, endDate: endDate, total: mirror.duration, paused: false, name: name)
        case .paused(let remaining):
            update = PendingMainUpdate(remaining: remaining, endDate: nil, total: mirror.duration, paused: true, name: name)
        case .finished:
            update = PendingMainUpdate(remaining: 0, endDate: nil, total: mirror.duration, paused: false, name: name)
        }

        latestRemaining = update.remaining
        latestPaused = update.paused
        latestUpdateTimestamp = Date()
        logDebug("Publishing Clock timer (phase: \(phase), total: \(update.total))")
        scheduleMainUpdate(update)
    }

    private func endExternalMirror(completed: Bool) {
        latestRemaining = nil
        latestPaused = false
        latestUpdateTimestamp = nil
        pendingMainUpdate = nil

        DispatchQueue.main.async { [weak self] in
            let manager = TimerManager.shared
            guard manager.activeSource == .external else { return }

            if completed, manager.isExternalTimerActive, !manager.isFinished {
                manager.completeExternalTimer()
            }

            guard manager.isFinished, let completedSessionID = manager.completedSessionID else {
                self?.logDebug("Ending external timer immediately")
                manager.endExternalTimer(triggerSmoothClose: true)
                return
            }

            // Let the finished state show briefly before closing.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) {
                guard manager.activeSource == .external,
                      manager.activeSessionID == completedSessionID else { return }
                manager.endExternalTimer(triggerSmoothClose: false)
            }
        }
    }

    /// Our timer left the daemon's schedule without a logged state change.
    /// Checks once, shortly after, instead of polling.
    private func scheduleMirrorVerification(eventTime: Date) {
        verificationWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.verifyMirrorAfterUnschedule(eventTime: eventTime)
        }
        verificationWorkItem = workItem
        queue.asyncAfter(deadline: .now() + mirrorVerificationDelay, execute: workItem)
    }

    private func cancelMirrorVerification() {
        verificationWorkItem?.cancel()
        verificationWorkItem = nil
    }

    private func verifyMirrorAfterUnschedule(eventTime: Date) {
        verificationWorkItem = nil
        // A paused/stopped/fired state logged in the meantime already explained it.
        guard mirror.isCountingDown else { return }

        if clockShowsPausedTimer() {
            logInfo("Clock timer unscheduled and Clock shows it paused; pausing mirror")
            handleMirrorEffect(mirror.confirmPaused(at: eventTime), at: eventTime)
        } else {
            // Nothing scheduled means it is not running; ending beats a frozen mirror.
            logInfo("Clock timer unscheduled without a state change; ending mirror")
            let now = Date()
            handleMirrorEffect(mirror.end(at: now), at: now)
        }
    }

    private func clockShowsPausedTimer() -> Bool {
        guard AXIsProcessTrusted(),
              let clock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.clock").first else {
            return false
        }
        let application = AXUIElementCreateApplication(clock.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 1)
        guard let toggle = findElement(identifier: "PauseResumeButton", in: application) else { return false }
        let description: String? = copyAttribute(kAXDescriptionAttribute as CFString, from: toggle)
        return description?.lowercased().contains("resume") == true
    }

    private func refreshMetadata() {
        let previous = metadata
        metadata = fetchMetadata()

        if metadata == nil {
            initialTotalDuration = nil
            logDebug("No active metadata found in preferences")
        }

        guard let metadata, metadata != previous else { return }

        logDebug("Metadata updated from preferences (title: \(metadata.title), duration: \(metadata.duration))")

        if metadata.duration > 0, (initialTotalDuration ?? 0) < metadata.duration {
            initialTotalDuration = metadata.duration
        }

        // Recent macOS keeps timers in Core Data, so this list can be stale; never let it
        // overwrite a timer the log stream is tracking.
        if !mirror.isTracking, TimerManager.shared.isExternalTimerActive {
            let remaining = latestRemaining ?? metadata.duration
            DispatchQueue.main.async {
                self.logDebug("Syncing metadata update with TimerManager (remaining: \(remaining))")
                TimerManager.shared.updateExternalTimer(
                    remaining: remaining,
                    totalDuration: metadata.duration,
                    isPaused: self.latestPaused,
                    name: metadata.title
                )
            }
        }
    }

    private func fetchMetadata() -> TimerMetadata? {
        CFPreferencesAppSynchronize(domain)
        guard let container = CFPreferencesCopyAppValue("MTTimers" as CFString, domain) as? [String: Any],
              let rawTimers = container["MTTimers"] as? [[String: Any]] else {
            return nil
        }

        let records: [TimerMetadata] = rawTimers.compactMap { entry in
            guard let timer = entry["$MTTimer"] as? [String: Any] else { return nil }
            let identifier = timer["MTTimerID"] as? String ?? UUID().uuidString
            let rawTitle = (timer["MTTimerTitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (rawTitle?.isEmpty == false) ? rawTitle! : "Clock Timer"
            let duration = timer["MTTimerDuration"] as? TimeInterval ?? 0
            let lastModified = timer["MTTimerLastModifiedDate"] as? Date
            let firedDate = timer["MTTimerFiredDate"] as? Date
            let stateRaw = timer["MTTimerState"] as? Int ?? 0
            let state = TimerMetadata.State(rawValue: stateRaw) ?? .unknown

            return TimerMetadata(
                identifier: identifier,
                title: title,
                duration: duration,
                lastModified: lastModified,
                firedDate: firedDate,
                state: state
            )
        }

        if let active = records.first(where: { $0.state.isActive }) {
            logDebug("Found active timer in preferences (state: \(active.state.rawValue))")
            return active
        }

        return records.sorted { (lhs, rhs) -> Bool in
            (lhs.lastModified ?? .distantPast) > (rhs.lastModified ?? .distantPast)
        }.first
    }

    private func locateTimerMenuExtra() -> AXUIElement? {
        let systemWide = AXUIElementCreateSystemWide()
        guard let menuBar: AXUIElement = copyAttribute(kAXMenuBarAttribute as CFString, from: systemWide) else {
            return nil
        }

        guard let items: [AXUIElement] = copyAttribute(kAXChildrenAttribute as CFString, from: menuBar) else {
            return nil
        }

        for item in items {
            if isTimerMenuExtra(item) {
                return item
            }
        }

        return nil
    }

    private func isTimerMenuExtra(_ element: AXUIElement) -> Bool {
        if let identifier: String = copyAttribute(kAXIdentifierAttribute as CFString, from: element),
           identifier.lowercased().contains("timer") {
            return true
        }

        if let title: String = copyAttribute(kAXTitleAttribute as CFString, from: element),
           matchesTimerText(title) {
            return true
        }

        if let value: String = copyAttribute(kAXValueAttribute as CFString, from: element),
           matchesTimerText(value) {
            return true
        }

        if let children: [AXUIElement] = copyAttribute(kAXChildrenAttribute as CFString, from: element) {
            for child in children {
                if let value: String = copyAttribute(kAXValueAttribute as CFString, from: child), matchesTimerText(value) {
                    return true
                }
                if let title: String = copyAttribute(kAXTitleAttribute as CFString, from: child), matchesTimerText(title) {
                    return true
                }
            }
        }

        return false
    }

    private func extractTimerString(from element: AXUIElement) -> ParsedTimerString? {
        if let value: String = copyAttribute(kAXValueAttribute as CFString, from: element),
           let parsed = parseTimerString(value) {
            return parsed
        }

        if let title: String = copyAttribute(kAXTitleAttribute as CFString, from: element),
           let parsed = parseTimerString(title) {
            return parsed
        }

        if let children: [AXUIElement] = copyAttribute(kAXChildrenAttribute as CFString, from: element) {
            for child in children {
                if let value: String = copyAttribute(kAXValueAttribute as CFString, from: child),
                   let parsed = parseTimerString(value) {
                    return parsed
                }
                if let title: String = copyAttribute(kAXTitleAttribute as CFString, from: child),
                   let parsed = parseTimerString(title) {
                    return parsed
                }
            }
        }

        return nil
    }

    private func parseTimerString(_ raw: String) -> ParsedTimerString? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let lower = trimmed.lowercased()
        let paused = lower.contains("pause") || lower.contains("stopped")

        if let seconds = extractSeconds(from: trimmed) {
            return ParsedTimerString(raw: trimmed, remaining: seconds, paused: paused)
        }

        return nil
    }

    private func extractSeconds(from text: String) -> TimeInterval? {
        let numericPattern = "[0-9]+(?::[0-9]{2}){0,2}"
        if let match = text.range(of: numericPattern, options: .regularExpression) {
            let token = String(text[match])
            let parts = token.split(separator: ":").compactMap { Double($0) }
            switch parts.count {
            case 3:
                return parts[0] * 3600 + parts[1] * 60 + parts[2]
            case 2:
                return parts[0] * 60 + parts[1]
            case 1:
                return parts[0]
            default:
                break
            }
        }

        let suffixPattern = "([0-9]+)([hms])"
        let regex = try? NSRegularExpression(pattern: suffixPattern, options: [])
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex?.matches(in: text, options: [], range: range) ?? []

        guard !matches.isEmpty else { return nil }

        var total: TimeInterval = 0
        for match in matches {
            guard match.numberOfRanges == 3,
                  let valueRange = Range(match.range(at: 1), in: text),
                  let unitRange = Range(match.range(at: 2), in: text),
                  let value = Double(text[valueRange]) else { continue }

            switch text[unitRange] {
            case "h": total += value * 3600
            case "m": total += value * 60
            case "s": total += value
            default: break
            }
        }

        return total > 0 ? total : nil
    }

    private func matchesTimerText(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if trimmed.lowercased().contains("timer") {
            return true
        }

        let pattern = "[0-9]+(?::[0-9]{2}){0,2}"
        return trimmed.range(of: pattern, options: .regularExpression) != nil
    }

    private func copyAttribute<T>(_ attribute: CFString, from element: AXUIElement) -> T? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard status == .success, let typed = value as? T else {
            return nil
        }
        return typed
    }

    private func postAccessibilityWarningIfNeeded() {
        guard !didWarnAboutAccessibility else { return }
        didWarnAboutAccessibility = true
        logError("Accessibility permission missing; prompt user to enable it")
        DispatchQueue.main.async {
            debugPrint("[SystemTimerBridge] Accessibility permission is required to mirror Clock timers. Grant access in System Settings → Privacy & Security → Accessibility.")
        }
    }

    // MARK: - Clock Timer Control

    enum ClockTimerControl {
        case pause
        case resume
        case cancel
    }

    /// Runs the AX press on the serial queue; completion fires on main so
    /// callers can safely mutate UI state without blocking the main thread.
    func controlClockTimer(_ action: ClockTimerControl, completion: @escaping (Bool) -> Void) {
        guard Defaults[.mirrorSystemTimer] else {
            logError("Clock timer control requested while mirroring disabled")
            completion(false)
            return
        }
        guard AXIsProcessTrusted() else {
            logError("Accessibility permission required to control Clock timers")
            completion(false)
            return
        }
        guard let clock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.clock").first else {
            logError("Clock app not running; cannot control timer")
            completion(false)
            return
        }

        let application = AXUIElementCreateApplication(clock.processIdentifier)
        queue.async { [weak self] in
            guard let self else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            let success = self.performClockControl(action, application: application, clock: clock)
            DispatchQueue.main.async { completion(success) }
        }
    }

    private func performClockControl(_ action: ClockTimerControl, application: AXUIElement, clock: NSRunningApplication) -> Bool {
        AXUIElementSetMessagingTimeout(application, 2)

        if let button = clockControlButton(for: action, in: application) {
            return pressClockButton(button, action: action)
        }

        // Timer window may be closed or hidden; bring Clock forward and retry once.
        DispatchQueue.main.async {
            clock.activate(options: [.activateAllWindows])
        }
        Thread.sleep(forTimeInterval: 0.4)

        guard let button = clockControlButton(for: action, in: application) else {
            logError("Clock timer control button not found for \(action)")
            return false
        }
        return pressClockButton(button, action: action)
    }

    private func clockControlButton(for action: ClockTimerControl, in application: AXUIElement) -> AXUIElement? {
        switch action {
        case .cancel:
            return findElement(identifier: "CancelButton", in: application)
        case .pause, .resume:
            guard let toggle = findElement(identifier: "PauseResumeButton", in: application) else { return nil }
            let description: String? = copyAttribute(kAXDescriptionAttribute as CFString, from: toggle)
            let label = (description ?? "").lowercased()
            switch action {
            case .pause:
                return label.contains("pause") ? toggle : nil
            case .resume:
                return label.contains("resume") ? toggle : nil
            case .cancel:
                return nil
            }
        }
    }

    private func pressClockButton(_ button: AXUIElement, action: ClockTimerControl) -> Bool {
        let status = AXUIElementPerformAction(button, kAXPressAction as CFString)
        if status == .success {
            logInfo("Clock timer control succeeded: \(action)")
            syncExternalStateAfterControl(action)
        } else {
            logError("Clock timer control failed (\(status.rawValue)): \(action)")
        }
        return status == .success
    }

    // Reflect the control right away; the daemon's own state log confirms it moments later.
    private func syncExternalStateAfterControl(_ action: ClockTimerControl) {
        queue.async { [weak self] in
            guard let self, let identifier = self.mirror.identifier else { return }
            let state: ClockTimerMirror.TimerState
            switch action {
            case .pause: state = .paused
            case .resume: state = .running
            case .cancel: state = .stopped
            }
            let now = Date()
            let record = ClockTimerMirror.TimerRecord(identifier: identifier, state: state)
            self.handleMirrorEffect(self.mirror.apply(.updated(record), at: now), at: now)
        }
    }

    private func findElement(identifier: String, in root: AXUIElement) -> AXUIElement? {
        var stack: [AXUIElement] = [root]
        var visited = 0
        let maxNodes = 2_000
        while let element = stack.popLast(), visited < maxNodes {
            visited += 1
            if let found: String = copyAttribute(kAXIdentifierAttribute as CFString, from: element),
               found == identifier {
                return element
            }
            if let children: [AXUIElement] = copyAttribute(kAXChildrenAttribute as CFString, from: element) {
                stack.append(contentsOf: children)
            }
        }
        return nil
    }
}
