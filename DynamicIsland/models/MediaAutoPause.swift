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
import Foundation

/// Pausing the music while another app plays audio -- a voice message in a
/// chat app, say -- and resuming it once that app has gone quiet.
enum MediaAutoPause {
    /// How long a trigger app has to keep sounding before the music pauses,
    /// so a notification sound does not stop it.
    static let minimumTriggerDuration: TimeInterval = 1.0

    /// How long every trigger app has to stay quiet before the music resumes,
    /// so two voice messages in a row do not let the music back in between.
    static let resumeGracePeriod: TimeInterval = 1.75

    /// The WhatsApp builds the trigger list starts with, when installed: the
    /// current Catalyst app and the older Electron one.
    static let suggestedTriggerBundleIdentifiers = ["net.whatsapp.WhatsApp", "desktop.WhatsApp"]

    /// The source auto-pause pauses and resumes: the pinned app, or else the
    /// active source when it is one that addresses its own app.
    ///
    /// The other sources send MediaRemote commands, which macOS delivers to
    /// whichever app played last -- by then, the very app that triggered the
    /// pause. A pin whose controller is not the active one (it failed to come
    /// up) has no target either: the commands would go to another app.
    static func target(pinned: MediaControllerType?, active: MediaControllerType?) -> MediaControllerType? {
        if let pinned {
            return active == pinned ? pinned : nil
        }
        guard let active, active.canBePinned else { return nil }
        return active
    }

    /// The trigger list as the feature reads it: what the user stored, or the
    /// installed WhatsApp builds until the list is first edited.
    static func effectiveTriggers(
        stored: [String]?,
        isInstalled: (String) -> Bool
    ) -> [String] {
        if let stored { return stored }
        return suggestedTriggerBundleIdentifiers.filter(isInstalled)
    }

    /// Whether the player moved to another track, by title. A blank title is
    /// the player between updates, not a track. The artist is left out:
    /// Spotify fills it in after the track starts.
    static func isNewTrack(title: String, previousTitle: String?) -> Bool {
        guard !title.isEmpty, let previousTitle else { return false }
        return title != previousTitle
    }

    /// Which trigger an audio process belongs to, if any.
    ///
    /// CoreAudio reports helpers under their own bundle IDs
    /// (`com.google.Chrome.helper`), so a process belongs to a trigger when its
    /// ID is the trigger's or a child of it. The app being paused never counts,
    /// even when it is on the list: it would pause itself.
    static func trigger(
        forProcessBundleIdentifier identifier: String,
        triggers: [String],
        excluding target: String?
    ) -> String? {
        func belongs(_ identifier: String, to app: String) -> Bool {
            identifier == app || identifier.hasPrefix(app + ".")
        }
        if let target, belongs(identifier, to: target) { return nil }
        return triggers
            .filter { belongs(identifier, to: $0) }
            // `com.foo.bar` over `com.foo` when the list holds both.
            .max { $0.count < $1.count }
    }
}

/// When to pause and when to resume. Pure: the caller feeds it what it
/// observes, with a monotonic clock, and carries out the effects it returns.
///
/// - A trigger counts only when it starts sounding while the music plays (or
///   while the music is held paused by it or another trigger). One already
///   sounding when the music starts never pauses it.
/// - The music pauses once a counting trigger has sounded for
///   ``MediaAutoPause/minimumTriggerDuration``.
/// - It resumes once no counting trigger has sounded for
///   ``MediaAutoPause/resumeGracePeriod``, and only if the pause took effect.
/// - Playing the music, pausing it, or changing track while it is held hands
///   it back to the user: no automatic resume.
struct MediaAutoPauseMachine: Equatable {
    enum Effect: Equatable {
        case pause
        case resume
    }

    enum Phase: Equatable {
        case idle
        /// The music is paused on behalf of `trigger`. `confirmed` once the
        /// player has reported it paused; `silentSince` while no counting
        /// trigger sounds.
        case holding(trigger: String, confirmed: Bool, silentSince: TimeInterval?)
    }

    var minimumTriggerDuration: TimeInterval = MediaAutoPause.minimumTriggerDuration
    var resumeGracePeriod: TimeInterval = MediaAutoPause.resumeGracePeriod

    private(set) var phase: Phase = .idle
    private(set) var musicPlaying = false
    private(set) var sounding: Set<String> = []
    /// When each counting trigger started sounding. Triggers sounding but
    /// missing here do not count.
    private(set) var onsets: [String: TimeInterval] = [:]

    var isHolding: Bool {
        if case .holding = phase { return true }
        return false
    }

    /// The trigger the music is held for, while it is.
    var holdingTrigger: String? {
        if case .holding(let trigger, _, _) = phase { return trigger }
        return nil
    }

    /// When ``tick(at:)`` next has something to decide, if ever.
    var nextDeadline: TimeInterval? {
        switch phase {
        case .idle:
            guard musicPlaying else { return nil }
            return onsets.values.min().map { $0 + minimumTriggerDuration }
        case .holding(_, _, let silentSince):
            return silentSince.map { $0 + resumeGracePeriod }
        }
    }

    /// Starts over from what is observed now, as when watching begins: idle,
    /// and nothing already sounding counts.
    mutating func reset(musicPlaying: Bool, sounding: Set<String>) {
        phase = .idle
        self.musicPlaying = musicPlaying
        self.sounding = sounding
        onsets = [:]
    }

    /// Drops any hold without resuming, and stops counting what sounds now:
    /// the target changed, the feature was switched off, the user took over.
    mutating func cancel() {
        phase = .idle
        onsets = [:]
    }

    mutating func musicPlaybackChanged(_ playing: Bool, at now: TimeInterval) -> [Effect] {
        musicPlaying = playing
        switch phase {
        case .idle:
            // Paused by hand: what sounds now no longer counts, so playing
            // again over it does not pause.
            if !playing { onsets = [:] }
        case .holding(let trigger, let confirmed, let silentSince):
            if !playing {
                if !confirmed {
                    phase = .holding(trigger: trigger, confirmed: true, silentSince: silentSince)
                }
            } else if confirmed {
                // Playing again while held: someone pressed play.
                cancel()
            }
            // Playing but not confirmed: the pause has not landed yet, and
            // this is the player still catching up.
        }
        return evaluate(at: now)
    }

    mutating func soundingChanged(_ newSounding: Set<String>, at now: TimeInterval) -> [Effect] {
        let started = newSounding.subtracting(sounding)
        for trigger in sounding.subtracting(newSounding) {
            onsets[trigger] = nil
        }
        if musicPlaying || isHolding {
            for trigger in started {
                onsets[trigger] = now
            }
        }
        sounding = newSounding
        return evaluate(at: now)
    }

    /// Play/pause or a track change by the user, through Atoll or the app.
    mutating func userIntervened() {
        guard isHolding else { return }
        cancel()
    }

    mutating func tick(at now: TimeInterval) -> [Effect] {
        evaluate(at: now)
    }

    private mutating func evaluate(at now: TimeInterval) -> [Effect] {
        switch phase {
        case .idle:
            guard musicPlaying else { return [] }
            let due = onsets
                .filter { now - $0.value >= minimumTriggerDuration }
                .min { $0.value < $1.value || ($0.value == $1.value && $0.key < $1.key) }
            guard let due else { return [] }
            phase = .holding(trigger: due.key, confirmed: false, silentSince: nil)
            return [.pause]

        case .holding(let trigger, let confirmed, let silentSince):
            if !onsets.isEmpty {
                if silentSince != nil {
                    phase = .holding(trigger: trigger, confirmed: confirmed, silentSince: nil)
                }
                return []
            }
            let quietSince = silentSince ?? now
            guard now - quietSince >= resumeGracePeriod else {
                if silentSince == nil {
                    phase = .holding(trigger: trigger, confirmed: confirmed, silentSince: quietSince)
                }
                return []
            }
            phase = .idle
            // Never confirmed: the music never stopped, so there is nothing
            // to resume.
            return confirmed && !musicPlaying ? [.resume] : []
        }
    }
}

/// Names and icons for the bundle IDs on the trigger list.
enum MediaAutoPauseAppInfo {
    @MainActor
    static func displayName(for bundleIdentifier: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            let name = FileManager.default.displayName(atPath: url.path)
            let trimmed = name.hasSuffix(".app") ? String(name.dropLast(4)) : name
            if !trimmed.isEmpty { return trimmed }
        }
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first,
           let name = running.localizedName {
            return name
        }
        // Safari plays web audio from WebKit's GPU process, not from Safari.
        if bundleIdentifier.hasPrefix("com.apple.WebKit") {
            return "Safari (WebKit)"
        }
        return PerAppVolumeManager.fallbackName(for: bundleIdentifier)
    }

    static func isInstalled(_ bundleIdentifier: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) != nil
    }

    struct Candidate: Identifiable, Equatable {
        let bundleIdentifier: String
        let name: String
        let isPlaying: Bool
        var id: String { bundleIdentifier }
    }

    /// Apps the settings offer to add: those CoreAudio has an audio process
    /// for right now, playing ones first, rolled up to the app the user knows
    /// (a browser's helpers are the browser). Background daemons are left
    /// out, apart from WebKit's GPU process, which plays Safari's audio.
    @MainActor
    static func candidates(excluding listed: [String]) -> [Candidate] {
        let running = NSWorkspace.shared.runningApplications
        let runningIdentifiers = Set(running.compactMap(\.bundleIdentifier))
        let regularIdentifiers = Set(running.filter { $0.activationPolicy == .regular }.compactMap(\.bundleIdentifier))
        let own = Bundle.main.bundleIdentifier

        var playing: [String: Bool] = [:]
        for processObject in AudioProcessQuery.processObjectIDs() {
            guard let raw = AudioProcessQuery.bundleIdentifier(for: processObject), !raw.isEmpty else { continue }
            let identifier = PerAppVolumeManager.canonicalBundleIdentifier(raw, among: runningIdentifiers)
            guard identifier != own,
                  regularIdentifiers.contains(identifier) || identifier.hasPrefix("com.apple.WebKit.GPU") else { continue }
            playing[identifier] = (playing[identifier] ?? false) || AudioProcessQuery.isRunningOutput(processObject)
        }

        return playing
            .filter { !listed.contains($0.key) }
            .map { Candidate(bundleIdentifier: $0.key, name: displayName(for: $0.key), isPlaying: $0.value) }
            .sorted { lhs, rhs in
                if lhs.isPlaying != rhs.isPlaying { return lhs.isPlaying }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }
}
