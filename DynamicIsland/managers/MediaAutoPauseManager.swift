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
import Combine
import Defaults
import Foundation
import os.log

private let autoPauseLog = OSLog(subsystem: "com.atoll.dynamicisland", category: "AutoPause")

/// Pauses the music while an app on the trigger list plays audio, and resumes
/// it once that app has gone quiet. Decisions are ``MediaAutoPauseMachine``'s;
/// this feeds it and carries them out.
///
/// It watches audio only while it could act: the option on, a trigger listed,
/// a target to pause (``MediaAutoPause/target(pinned:active:)``), and the
/// music playing or held paused by it. Otherwise no listener is registered
/// and no timer runs.
@MainActor
final class MediaAutoPauseManager: ObservableObject {
    static let shared = MediaAutoPauseManager()

    /// The name of the app the music is paused for, while it is.
    @Published private(set) var pausedByAppName: String?

    private let music: MusicManager
    private let monitor = AudioOutputActivityMonitor()
    private let clock: () -> TimeInterval
    private var machine = MediaAutoPauseMachine()
    private var cancellables = Set<AnyCancellable>()
    private var deadlineTimer: Timer?
    private var started = false

    /// What the current watch was started for; a change of target drops any
    /// hold, since the music it paused is no longer the one in charge.
    private var watchedTarget: String?
    private var lastTrackTitle: String?

    init(
        music: MusicManager = .shared,
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.music = music
        self.clock = clock
    }

    func start() {
        guard !started else { return }
        started = true

        monitor.onChange = { [weak self] sounding in
            self?.soundingChanged(sounding)
        }

        Publishers.Merge(
            Defaults.publisher(.autoPauseOnOtherAudio, options: []).map { _ in () },
            Defaults.publisher(.autoPauseTriggerApps, options: []).map { _ in () }
        )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.reconcile() } }
            .store(in: &cancellables)

        // `$foo` publishes in willSet: hop to the next turn so the manager
        // reads the new values.
        Publishers.CombineLatest(music.$pinnedSource, music.$activeSource)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _ in MainActor.assumeIsolated { self?.reconcile() } }
            .store(in: &cancellables)

        music.$isPlaying
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] playing in MainActor.assumeIsolated { self?.musicPlaybackChanged(playing) } }
            .store(in: &cancellables)

        // The title alone: Spotify fills in the artist after the track
        // starts, which is not a track change.
        music.$songTitle
            .receive(on: DispatchQueue.main)
            .sink { [weak self] title in MainActor.assumeIsolated { self?.trackChanged(title: title) } }
            .store(in: &cancellables)

        music.userPlaybackCommands
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.userIntervened() } }
            .store(in: &cancellables)

        reconcile()
    }

    // MARK: - Inputs

    private func musicPlaybackChanged(_ playing: Bool) {
        if monitor.isRunning {
            let wasHolding = machine.isHolding
            apply(machine.musicPlaybackChanged(playing, at: clock()))
            if wasHolding && !machine.isHolding {
                os_log(.info, log: autoPauseLog, "Music played during the hold; no automatic resume")
            }
        }
        reconcile()
    }

    private func soundingChanged(_ sounding: Set<String>) {
        apply(machine.soundingChanged(sounding, at: clock()))
        reconcile()
    }

    private func trackChanged(title: String) {
        defer { if !title.isEmpty { lastTrackTitle = title } }
        guard MediaAutoPause.isNewTrack(title: title, previousTitle: lastTrackTitle) else { return }
        userIntervened()
    }

    private func userIntervened() {
        guard machine.isHolding else { return }
        os_log(.info, log: autoPauseLog, "User took over; no automatic resume")
        machine.userIntervened()
        publishState()
        reconcile()
    }

    // MARK: - Watching

    /// Starts or stops watching to match the settings and the player.
    private func reconcile() {
        let target = MediaAutoPause.target(pinned: music.pinnedSource, active: music.activeSource)
        let targetBundle = target?.appBundleIdentifier
        let triggers = MediaAutoPause.effectiveTriggers(
            stored: Defaults[.autoPauseTriggerApps],
            isInstalled: MediaAutoPauseAppInfo.isInstalled
        )
        let enabled = Defaults[.autoPauseOnOtherAudio] && !triggers.isEmpty && targetBundle != nil

        if machine.isHolding && (!enabled || targetBundle != watchedTarget) {
            os_log(.info, log: autoPauseLog, "Hold dropped: option off or target changed")
            machine.cancel()
        }

        let shouldWatch = enabled && (music.isPlaying || machine.isHolding)
        if shouldWatch {
            let wasRunning = monitor.isRunning
            let sounding = monitor.start(triggers: triggers, excluding: targetBundle)
            watchedTarget = targetBundle
            if wasRunning {
                // Same watch, maybe a different list: carry the hold over.
                apply(machine.soundingChanged(sounding, at: clock()))
            } else {
                // Whatever sounds already started before the watch: it does
                // not count.
                machine.reset(musicPlaying: music.isPlaying, sounding: sounding)
            }
        } else if monitor.isRunning {
            monitor.stop()
            machine.reset(musicPlaying: music.isPlaying, sounding: [])
            watchedTarget = nil
        }

        publishState()
        scheduleDeadline()
    }

    // MARK: - Effects

    private func apply(_ effects: [MediaAutoPauseMachine.Effect]) {
        for effect in effects {
            switch effect {
            case .pause:
                os_log(.info, log: autoPauseLog, "Pausing for %{public}@", machine.holdingTrigger ?? "?")
                music.setPlaybackForAutoPause(false)
            case .resume:
                os_log(.info, log: autoPauseLog, "Trigger quiet; resuming")
                music.setPlaybackForAutoPause(true)
            }
        }
        publishState()
        scheduleDeadline()
    }

    private func publishState() {
        let name = machine.holdingTrigger.map(MediaAutoPauseAppInfo.displayName(for:))
        if name != pausedByAppName {
            pausedByAppName = name
        }
    }

    /// One timer, for the machine's next deadline only.
    private func scheduleDeadline() {
        deadlineTimer?.invalidate()
        deadlineTimer = nil
        guard monitor.isRunning, let deadline = machine.nextDeadline else { return }
        // A hair late rather than early, so the elapsed time has passed.
        let delay = max(0, deadline - clock()) + 0.02
        deadlineTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.deadlineTimer = nil
                self.apply(self.machine.tick(at: self.clock()))
                self.reconcile()
            }
        }
    }
}
