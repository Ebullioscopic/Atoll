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
import Combine
import SwiftUI
import AVFoundation
import AppKit
import Defaults
import os

class TimerManager: ObservableObject {
    // MARK: - Properties
    static let shared = TimerManager()
    
    @Published var isTimerActive: Bool = false
    @Published var timerName: String = "Timer"
    @Published var totalDuration: TimeInterval = 0
    @Published var remainingTime: TimeInterval = 0
    @Published var elapsedTime: TimeInterval = 0
    @Published var isPaused: Bool = false
    @Published var isFinished: Bool = false
    @Published var isOvertime: Bool = false // Timer has gone past 0 and is counting negative
    @Published var lastUpdated: Date = .distantPast
    @Published var activePresetId: UUID?
    @Published private(set) var activeSource: TimerSource = .none
    
    // Timer progress (0.0 to 1.0, or >1.0 for overtime)
    var progress: Double {
        guard totalDuration > 0 else { return 0.0 }
        if isOvertime {
            // For overtime, progress goes beyond 1.0
            return 1.0 + min(1.0, abs(remainingTime) / totalDuration)
        } else {
            return min(1.0, max(0.0, elapsedTime / totalDuration))
        }
    }
    
    // Color based on progress: green -> yellow -> red -> flashing red for overtime
    var timerColor: Color {
        if isOvertime {
            // Flashing red for overtime
            return .red
        }
        
        let p = progress
        if p < 0.6 {
            // Green phase (0-60%)
            return .green
        } else if p < 0.9 {
            // Yellow phase (60-90%)
            let yellowProgress = (p - 0.6) / 0.3
            return Color(
                red: 1.0 - (1.0 - yellowProgress) * 0.5, // Gradually more red
                green: 1.0,
                blue: 0.0
            )
        } else {
            // Red phase (90-100%)
            return .red
        }
    }
    
    // Computed properties for UI
    var isRunning: Bool {
        return isTimerActive && !isPaused
    }
    
    var currentColor: Color {
        return timerColor
    }
    
    var formattedTimeRemaining: String {
        return formattedRemainingTime()
    }
    
    var statusText: String {
        if isOvertime {
            return String(localized: "Overtime")
        } else if isPaused {
            return String(localized: "Paused")
        } else if isTimerActive {
            return String(localized: "Running")
        } else {
            return String(localized: "Ready")
        }
    }
    
    // NSColor version for compatibility
    var timerNSColor: NSColor {
        if isOvertime {
            return NSColor.systemRed
        }
        
        let p = progress
        if p < 0.6 {
            return NSColor.systemGreen
        } else if p < 0.9 {
            let yellowProgress = (p - 0.6) / 0.3
            return NSColor(
                red: 1.0 - (1.0 - yellowProgress) * 0.5,
                green: 1.0,
                blue: 0.0,
                alpha: 1.0
            )
        } else {
            return NSColor.systemRed
        }
    }
    
    private var timerInstance: Timer?
    /// Wall-clock moment a running countdown (manual or Clock) reaches zero; nil while paused.
    private var countdownEndDate: Date?
    private var cancellables = Set<AnyCancellable>()
    private var soundPlayer: AVAudioPlayer?
    private var alertController = TimerAlertController()
    private var smoothCloseWorkItem: DispatchWorkItem?
    private var lifecycle = TimerLifecycle()
    private let logger = os.Logger(subsystem: "com.Ebullioscopic.Atoll", category: "TimerManager")

    /// Identifies the current timer run. Delayed cleanup must match this value
    /// before changing presentation state.
    var activeSessionID: UUID? {
        lifecycle.sessionID
    }

    /// Session that most recently reached completion. Starting a replacement
    /// session clears this value before any delayed cleanup can capture it.
    var completedSessionID: UUID? {
        lifecycle.completedSessionID
    }
    // MARK: - Initialization
    /// Connects timer alerts to system sleep and wake notifications.
    private init() {
        // Stop playback before sleep and advance the alert once on wake;
        // missed ring/silence cycles must not be replayed in a burst.
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.alertController.prepareForSleep()
                self?.soundPlayer?.stop()
            }
            .store(in: &cancellables)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                // The run loop timer does not fire during sleep, so catch the
                // countdown up to the wall clock right away on wake.
                self?.advanceCountdown()
                self?.updateTimerAlert()
            }
            .store(in: &cancellables)
        // Views observe TimerManager, not the bridge; forward capability
        // changes so allowsManualInteraction reflects Clock app lifecycle.
        SystemTimerBridge.shared.$canControlClockTimer
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
    }
    
    deinit {
        timerInstance?.invalidate()
        smoothCloseWorkItem?.cancel()
        soundPlayer?.stop()
        cancellables.removeAll()
    }
    
    // MARK: - Timer Methods
    /// Starts a manual countdown and clears reminders from the previous session.
    func startTimer(duration: TimeInterval, name: String = "Timer", preset: TimerPreset? = nil) {
        if activeSource == .external {
            endExternalTimer(triggerSmoothClose: false)
        }

        // Stop any existing timer
        timerInstance?.invalidate()
        beginTimerSession()
        
        // Start new timer
        withAnimation(.smooth) {
            isTimerActive = true
        }
        activeSource = .manual
        isFinished = false
        isOvertime = false
        timerName = name
        totalDuration = duration
        remainingTime = duration
        elapsedTime = 0
        isPaused = false
        lastUpdated = Date()

        activePresetId = preset?.id
        countdownEndDate = lastUpdated.addingTimeInterval(duration)
        
        scheduleCountdown()
    }
    
    /// Renames the running Atoll timer; an empty name restores the default (#824).
    /// Clock app timers keep the name the Clock app reports.
    func renameTimer(_ name: String) {
        guard activeSource == .manual, isTimerActive else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        timerName = trimmed.isEmpty ? "Timer" : String(trimmed.prefix(Self.maximumNameLength))
    }

    static let maximumNameLength = 40

    func startDemoTimer(duration: TimeInterval) {
        startTimer(duration: duration, name: String(localized: "Demo Timer"))
    }
    
    /// Stops the countdown, alert playback, and future reminders with a smooth close.
    func stopTimer() {
        if activeSource == .external {
            if isFinished || isOvertime {
                endExternalTimer(triggerSmoothClose: true)
                return
            }
            SystemTimerBridge.shared.controlClockTimer(.cancel) { [weak self] success in
                guard let self else { return }
                if !success {
                    self.endExternalTimer(triggerSmoothClose: true)
                }
            }
            return
        }

        timerInstance?.invalidate()
        timerInstance = nil
        
        // Smooth close animation for live activity
        if isTimerActive {
            scheduleSmoothClose()
        }
        
        resetTimer()
    }
    
    /// Stops the countdown and its alerts without waiting for a close animation.
    func forceStopTimer() {
        if activeSource == .external {
            endExternalTimer(triggerSmoothClose: false)
            return
        }

        // Immediate stop for user action (stop button)
        timerInstance?.invalidate()
        timerInstance = nil
        withAnimation(.smooth) {
            isTimerActive = false
        }
        resetTimer()
    }
    
    /// Pauses a manual countdown and silences its current and pending alerts.
    func pauseTimer() {
        if activeSource == .external {
            SystemTimerBridge.shared.controlClockTimer(.pause) { [weak self] success in
                if !success {
                    self?.logExternalControlFailure("pause")
                }
            }
            return
        }
        guard activeSource == .manual else { return }
        guard isTimerActive && !isPaused else { return }
        advanceCountdown()
        isPaused = true
        countdownEndDate = nil
        alertController.stop()
        soundPlayer?.stop()
        timerInstance?.invalidate()
        timerInstance = nil
    }
    
    /// Resumes the countdown and starts a fresh ring if already in overtime.
    func resumeTimer() {
        if activeSource == .external {
            SystemTimerBridge.shared.controlClockTimer(.resume) { [weak self] success in
                if !success {
                    self?.logExternalControlFailure("resume")
                }
            }
            return
        }
        guard activeSource == .manual else { return }
        guard isTimerActive && isPaused else { return }
        isPaused = false
        lastUpdated = Date()
        countdownEndDate = lastUpdated.addingTimeInterval(remainingTime)
        
        if isOvertime {
            alertController.start()
            playTimerSound()
        }
        scheduleCountdown()
    }

    /// Runs countdown and alert updates on one timer, rejecting queued ticks from old runs.
    private func scheduleCountdown() {
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] timer in
            Task { @MainActor [weak self] in
                // Invalidating Timer does not cancel a tick already queued as a Task.
                guard let self, self.timerInstance === timer else { return }
                self.advanceCountdown()
                self.updateTimerAlert()
            }
        }
        // The countdown is read from the wall clock, so a late tick never drifts.
        timer.tolerance = 0.1
        timerInstance = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Derives the remaining time from the wall clock rather than counting ticks,
    /// so a countdown keeps running while the Mac sleeps (#271).
    private func advanceCountdown(now: Date = Date()) {
        guard isTimerActive, !isPaused, let countdownEndDate else { return }
        if activeSource == .external {
            advanceExternalCountdown(until: countdownEndDate, now: now)
            return
        }
        guard activeSource == .manual else { return }
        let remaining = TimerCountdown.remainingSeconds(until: countdownEndDate, now: now)
        if remaining <= 0 && !isOvertime {
            // Enter overtime once; later ticks advance the alert phase.
            isFinished = true
            isOvertime = true
            alertController.start(at: now)
            playTimerSound()
        }
        remainingTime = remaining
        elapsedTime = totalDuration - max(0, remaining)
        lastUpdated = now
    }

    /// Clock only reports changes, so a mirrored timer counts down here between them.
    /// Clock plays its own alert, so reaching zero just shows the finished state.
    private func advanceExternalCountdown(until endDate: Date, now: Date) {
        let remaining = max(0, TimerCountdown.remainingSeconds(until: endDate, now: now))
        remainingTime = remaining
        elapsedTime = max(0, totalDuration - remaining)
        lastUpdated = now
        if remaining <= 0 {
            completeExternalTimer()
        }
    }

    /// Anchors the mirrored timer's local countdown to the latest reported state.
    private func syncExternalCountdown() {
        guard activeSource == .external, isTimerActive, !isPaused, remainingTime > 0 else {
            stopCountdownTimer()
            return
        }
        countdownEndDate = lastUpdated.addingTimeInterval(remainingTime)
        if timerInstance == nil {
            scheduleCountdown()
        }
    }

    private func stopCountdownTimer() {
        countdownEndDate = nil
        timerInstance?.invalidate()
        timerInstance = nil
    }

    /// Adopts a Clock timer after clearing any Atoll-managed alert session.
    func adoptExternalTimer(name: String, totalDuration: TimeInterval, remaining: TimeInterval, isPaused: Bool) {
        guard activeSource != .manual else { return }

        timerInstance?.invalidate()
        timerInstance = nil
        beginTimerSession()

        activeSource = .external

        let clampedTotal = totalDuration > 0 ? totalDuration : max(totalDuration, remaining)

        withAnimation(.smooth) {
            isTimerActive = true
        }

        timerName = name.isEmpty ? "Clock Timer" : name
        self.totalDuration = clampedTotal
        remainingTime = remaining
        elapsedTime = max(0, clampedTotal - remaining)
        self.isPaused = isPaused
        isFinished = false
        isOvertime = remaining < 0
        activePresetId = nil
        lastUpdated = Date()
        syncExternalCountdown()
    }

    func updateExternalTimer(remaining: TimeInterval, totalDuration: TimeInterval?, isPaused paused: Bool, name: String? = nil) {
        guard activeSource == .external else { return }

        // Clock may reuse both the timer ID and duration. A positive update
        // after completion is nevertheless a new run and must invalidate the
        // previous run's delayed close.
        if remaining > 0 && (isFinished || isOvertime || remainingTime <= 0) {
            beginTimerSession()
            withAnimation(.smooth) {
                isTimerActive = true
            }
        }

        if let name, !name.isEmpty, name != timerName {
            timerName = name
        }

        if let totalDuration, totalDuration > 0 {
            self.totalDuration = max(totalDuration, self.totalDuration)
        } else if self.totalDuration <= 0 {
            self.totalDuration = max(self.totalDuration, remaining)
        }

        remainingTime = remaining
        elapsedTime = max(0, self.totalDuration - remaining)
        isOvertime = remaining < 0
        isPaused = paused
        isFinished = remaining <= 0 && !isOvertime
        lastUpdated = Date()
        syncExternalCountdown()
    }

    func completeExternalTimer() {
        guard activeSource == .external else { return }

        stopCountdownTimer()
        lifecycle.completeSession()
        remainingTime = 0
        elapsedTime = totalDuration
        isOvertime = false
        isFinished = true
        lastUpdated = Date()
        scheduleSmoothClose()
    }

    func endExternalTimer(triggerSmoothClose: Bool) {
        guard activeSource == .external else { return }

        stopCountdownTimer()
        if triggerSmoothClose && isTimerActive {
            scheduleSmoothClose()
        } else {
            withAnimation(.smooth) {
                isTimerActive = false
            }
        }

        resetTimer()
    }
    
    private func resetTimer() {
        endTimerSession()
        countdownEndDate = nil
        withAnimation(.smooth) {
            isTimerActive = false
        }
        timerName = "Timer"
        totalDuration = 0
        remainingTime = 0
        elapsedTime = 0
        isPaused = false
        isFinished = false
        isOvertime = false
        activePresetId = nil
        activeSource = .none
    }

    // MARK: - Derived State
    var activePreset: TimerPreset? {
        guard let presetId = activePresetId else { return nil }
        return Defaults[.timerPresets].first { $0.id == presetId }
    }

    var isExternalTimerActive: Bool {
        activeSource == .external && isTimerActive
    }

    var hasManualTimerRunning: Bool {
        activeSource == .manual && isTimerActive
    }

    var allowsManualInteraction: Bool {
        switch activeSource {
        case .external:
            return SystemTimerBridge.shared.canControlClockTimer
        default:
            return true
        }
    }

    private func logExternalControlFailure(_ action: String) {
        logger.error("Failed to \(action) external Clock timer; state not changed")
    }

    enum TimerSource: String {
        case none
        case manual
        case external
    }

    private func scheduleSmoothClose() {
        guard let sessionID = activeSessionID else { return }

        smoothCloseWorkItem?.cancel()

        // Wait 3 seconds then smoothly close the live activity
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.lifecycle.isCurrent(sessionID) else { return }
            self.smoothCloseWorkItem = nil
            withAnimation(.easeInOut(duration: 1.0)) {
                self.isTimerActive = false
            }
        }

        smoothCloseWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: workItem)
    }

    /// Clears old alert playback and delayed UI work before assigning a new session.
    private func beginTimerSession() {
        alertController.stop()
        soundPlayer?.stop()
        smoothCloseWorkItem?.cancel()
        smoothCloseWorkItem = nil
        lifecycle.beginSession()
    }

    /// Cancels the current alert, sound, and delayed UI work when a session ends.
    private func endTimerSession() {
        alertController.stop()
        soundPlayer?.stop()
        smoothCloseWorkItem?.cancel()
        smoothCloseWorkItem = nil
        lifecycle.endSession()
    }

    /// Applies saved timing settings to the active phase and changes playback if due.
    private func updateTimerAlert() {
        guard let ringing = alertController.update(
            duration: Defaults[.timerAlertDurationSeconds],
            interval: Defaults[.timerAlertRepeatIntervalMinutes]
        ) else { return }
        if ringing { playTimerSound() } else { soundPlayer?.stop() }
    }

    /// Replaces the audio player for a new ring, using the configured sound or fallback.
    private func playTimerSound() {
        soundPlayer?.stop()
        soundPlayer = nil
        var soundURL: URL?
        
        // Check for custom timer sound first
        let customTimerSoundPath = UserDefaults.standard.string(forKey: "customTimerSoundPath")
        if let customPath = customTimerSoundPath, !customPath.isEmpty {
            // Use custom sound file
            soundURL = URL(fileURLWithPath: customPath)
            
            // Verify the file exists
            if !FileManager.default.fileExists(atPath: customPath) {
                soundURL = nil
            }
        }
        
        // Fall back to default sound if no custom sound or custom sound doesn't exist
        if soundURL == nil {
            soundURL = Bundle.main.url(forResource: "timer", withExtension: "mp3")
                ?? Bundle.main.url(forResource: "dynamic", withExtension: "m4a")
        }
        
        guard let finalSoundURL = soundURL else {
            // Final fallback to system sound
            NSSound.beep()
            return
        }
        
        do {
            soundPlayer = try AVAudioPlayer(contentsOf: finalSoundURL)
            // Loop until the ringing phase ends.
            soundPlayer?.numberOfLoops = -1
            soundPlayer?.play()
        } catch {
            // Fallback to system sound if there's an error playing the custom sound
            NSSound.beep()
        }
    }
    
    // MARK: - Formatted Time Strings
    func formattedRemainingTime() -> String {
        if isOvertime && remainingTime < 0 {
            return "-" + timeString(from: abs(remainingTime))
        } else {
            return timeString(from: remainingTime)
        }
    }
    
    func formattedElapsedTime() -> String {
        return timeString(from: elapsedTime)
    }
    
    func formattedTotalDuration() -> String {
        return timeString(from: totalDuration)
    }
    
    private func timeString(from seconds: TimeInterval) -> String {
        let totalMinutes = Int(seconds) / 60
        let remainingSeconds = Int(seconds) % 60
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainingSeconds)
        } else {
            return String(format: "%d:%02d", minutes, remainingSeconds)
        }
    }
}
