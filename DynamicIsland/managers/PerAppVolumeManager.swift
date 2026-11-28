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
import AudioToolbox
import Combine
import CoreAudio
import Defaults
import Foundation
import os.log

private let perAppVolumeLog = OSLog(subsystem: "com.atoll.dynamicisland", category: "PerAppVolume")

/// One app that CoreAudio knows how to play audio for.
struct AudioApp: Identifiable, Equatable {
    let bundleIdentifier: String
    let name: String
    let isPlaying: Bool
    let processObjectIDs: [AudioObjectID]

    var id: String { bundleIdentifier }
}

/// Independent volume and mute for each app that is playing audio.
///
/// A tap is only created for an app whose level actually differs from the
/// system default. Apps left at 100% and unmuted keep their normal, untouched
/// path to the output device -- Atoll does not insert itself into the audio of
/// every app on the Mac just to show it in a list.
@MainActor
final class PerAppVolumeManager: ObservableObject {
    static let shared = PerAppVolumeManager()

    /// Apps CoreAudio currently has an audio process for, newest state first
    /// refreshed by `refreshApps()`.
    @Published private(set) var apps: [AudioApp] = []

    /// Set when a tap could not be created because macOS refused the request,
    /// which in practice means audio-recording permission has not been granted.
    @Published private(set) var isPermissionBlocked = false

    /// Bumped whenever every stored level is cleared at once. Rows seed their
    /// slider on appear rather than on every rebuild, so that they do not fight
    /// a drag in progress -- which means a reset needs its own signal to tell
    /// them the value underneath them has changed.
    @Published private(set) var resetRevision = 0

    private var taps: [String: AppVolumeTap] = [:]
    private var processListListener: AudioObjectPropertyListenerBlock?
    private var defaultDeviceListener: AudioObjectPropertyListenerBlock?
    private var pollTimer: Timer?
    private var pollInterval: TimeInterval?
    /// Views showing a live app list (the mixer column, the popover).
    private var trackers = 0
    /// Set while some app is adjusted, so its level applies from launch and
    /// the moment the app starts -- not only once a mixer has been opened.
    private var keepsAdjustedAppsApplied = false
    private var cancellables: Set<AnyCancellable> = []
    private var activeTapsPublisher = PerAppVolumeActiveTapsPublisher(
        defaults: .standard,
        ownerPID: Int(ProcessInfo.processInfo.processIdentifier)
    )

    private init() {
        Defaults.publisher(.enablePerAppVolume, options: [])
            .sink { [weak self] change in
                Task { @MainActor in
                    guard let self else { return }
                    if change.newValue {
                        self.syncTaps()
                    } else {
                        // Leaving taps up with the feature switched off would
                        // keep apps muted with no UI left to unmute them.
                        self.tearDownAllTaps()
                    }
                    self.updateAdjustedAppTracking()
                }
            }
            .store(in: &cancellables)

        // Levels and mutes change from the rows, Reset All and Settings alike;
        // whichever wrote them, the first adjustment starts tracking and the
        // last one cleared stops it.
        Defaults.publisher(.perAppVolumeLevels, options: [])
            .sink { [weak self] _ in Task { @MainActor in self?.updateAdjustedAppTracking() } }
            .store(in: &cancellables)
        Defaults.publisher(.perAppVolumeMuted, options: [])
            .sink { [weak self] _ in Task { @MainActor in self?.updateAdjustedAppTracking() } }
            .store(in: &cancellables)
    }

    // MARK: - App lifecycle

    /// Called once at launch: clears whatever an earlier run published (it may
    /// have crashed with taps up) and re-applies stored levels straight away.
    func start() {
        publishActiveTaps()
        updateAdjustedAppTracking()
    }

    /// Called from `applicationWillTerminate`. The taps die with the process
    /// anyway; dropping them here is what lets the published set say so
    /// before anything reads it.
    func prepareForTermination() {
        // A relaunch opens the new instance before this one quits; once it
        // has taken the keys over, clearing them here would erase its taps.
        activeTapsPublisher.isTerminating = true
        tearDownAllTaps()
        publishActiveTaps()
        activeTapsPublisher.defaults.synchronize()
    }

    // MARK: - Stored levels

    func volume(for bundleIdentifier: String) -> Double {
        Defaults[.perAppVolumeLevels][bundleIdentifier] ?? 1.0
    }

    func setVolume(_ volume: Double, for bundleIdentifier: String) {
        let clamped = Self.clampedVolume(volume)
        var levels = Defaults[.perAppVolumeLevels]

        if clamped == 1.0 {
            levels.removeValue(forKey: bundleIdentifier)
        } else {
            levels[bundleIdentifier] = clamped
        }
        Defaults[.perAppVolumeLevels] = levels

        applyLevel(for: bundleIdentifier)
    }

    func isMuted(for bundleIdentifier: String) -> Bool {
        Defaults[.perAppVolumeMuted].contains(bundleIdentifier)
    }

    func setMuted(_ muted: Bool, for bundleIdentifier: String) {
        var mutedApps = Defaults[.perAppVolumeMuted]

        if muted {
            mutedApps.insert(bundleIdentifier)
        } else {
            mutedApps.remove(bundleIdentifier)
        }
        Defaults[.perAppVolumeMuted] = mutedApps

        applyLevel(for: bundleIdentifier)
    }

    /// Returns an app to the system default and drops its tap.
    func reset(_ bundleIdentifier: String) {
        var levels = Defaults[.perAppVolumeLevels]
        levels.removeValue(forKey: bundleIdentifier)
        Defaults[.perAppVolumeLevels] = levels

        var mutedApps = Defaults[.perAppVolumeMuted]
        mutedApps.remove(bundleIdentifier)
        Defaults[.perAppVolumeMuted] = mutedApps

        applyLevel(for: bundleIdentifier)
    }

    func resetAll() {
        Defaults[.perAppVolumeLevels] = [:]
        Defaults[.perAppVolumeMuted] = []
        tearDownAllTaps()
        resetRevision += 1
        rescheduleReconciliation()
    }

    /// Whether the app has been moved off the system default at all.
    func hasAdjustment(for bundleIdentifier: String) -> Bool {
        Self.needsTap(volume: volume(for: bundleIdentifier), isMuted: isMuted(for: bundleIdentifier))
    }

    // MARK: - Hidden apps

    func isHidden(_ bundleIdentifier: String) -> Bool {
        Defaults[.perAppVolumeHiddenApps].contains(bundleIdentifier)
    }

    /// Takes an app out of the mixer lists. Its level is left exactly as it
    /// is, tap included: hiding is about the list, not the audio.
    func hide(_ bundleIdentifier: String) {
        Defaults[.perAppVolumeHiddenApps].insert(bundleIdentifier)
    }

    func unhide(_ bundleIdentifier: String) {
        Defaults[.perAppVolumeHiddenApps].remove(bundleIdentifier)
    }

    // MARK: - Tracking lifecycle

    /// Reference counted so several views can ask for a live app list without
    /// one of them switching polling off while another still needs it.
    func startTracking() {
        trackers += 1
        guard trackers == 1 else { return }

        installListeners()
        refreshApps()
        syncTaps()
        rescheduleReconciliation()
    }

    func stopTracking() {
        trackers = max(0, trackers - 1)
        guard trackers == 0 else { return }

        // An adjusted app still needs to hear about processes coming and
        // going, so the listeners stay for it.
        if !keepsAdjustedAppsApplied {
            removeListeners()
        }
        // Taps outlive tracking on purpose: a level the user set should keep
        // applying after the popover closes. Reconciliation therefore has to
        // outlive it too. A tap is bound to the process object IDs it was
        // built with, and only a refresh notices that an app has been replaced
        // by a new process -- so without this, an adjusted app that quits and
        // comes back while the popover is shut returns at full volume, with a
        // tap still holding the setting for a process that no longer exists.
        rescheduleReconciliation()
    }

    /// Follows the audio apps on its own while any app is adjusted, so a
    /// lowered or muted app is tapped from launch and as soon as it starts,
    /// with no mixer open. Kept apart from `trackers`, which counts views: it
    /// needs the process-list listener, not the visible list's polling rate.
    /// With nothing adjusted, nothing runs.
    private func updateAdjustedAppTracking() {
        let shouldTrack = Self.shouldKeepAdjustedAppsApplied(
            isEnabled: Defaults[.enablePerAppVolume],
            levels: Defaults[.perAppVolumeLevels],
            muted: Defaults[.perAppVolumeMuted]
        )
        guard shouldTrack != keepsAdjustedAppsApplied else { return }
        keepsAdjustedAppsApplied = shouldTrack

        if shouldTrack {
            installListeners()
            refreshApps()
        } else if trackers == 0 {
            removeListeners()
        }
        rescheduleReconciliation()
    }

    /// Runs the refresh timer at the cadence the current situation needs, and
    /// not at all when nothing is watching and no tap is attached.
    private func rescheduleReconciliation() {
        // A visible list should feel live; keeping adjusted apps bound to
        // their taps does not need anything like that rate -- the process-list
        // listener catches an app starting, the timer is the safety net.
        let interval: TimeInterval?
        if trackers > 0 {
            interval = 1.5
        } else if keepsAdjustedAppsApplied || !taps.isEmpty {
            interval = 5
        } else {
            interval = nil
        }
        // Called from `syncTaps`, so on every refresh -- leave a timer that is
        // already running at the right rate alone rather than restarting it.
        guard interval != pollInterval else { return }

        pollTimer?.invalidate()
        pollTimer = nil
        pollInterval = interval
        guard let interval else { return }

        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshApps() }
        }
    }

    // MARK: - App list

    func refreshApps() {
        guard Defaults[.enablePerAppVolume] else {
            if !apps.isEmpty { apps = [] }
            return
        }

        let runningApplications = NSWorkspace.shared.runningApplications
        let runningIdentifiers = Set(runningApplications.compactMap(\.bundleIdentifier))
        var nameByIdentifier: [String: String] = [:]
        for application in runningApplications {
            if let identifier = application.bundleIdentifier, let name = application.localizedName {
                nameByIdentifier[identifier] = name
            }
        }

        var processesByIdentifier: [String: [AudioObjectID]] = [:]
        var playingIdentifiers: Set<String> = []

        for processObject in AudioProcessQuery.processObjectIDs() {
            guard let rawIdentifier = AudioProcessQuery.bundleIdentifier(for: processObject) else { continue }

            let identifier = Self.canonicalBundleIdentifier(rawIdentifier, among: runningIdentifiers)
            // Atoll's own output would mean tapping ourselves.
            guard identifier != Bundle.main.bundleIdentifier else { continue }

            processesByIdentifier[identifier, default: []].append(processObject)
            if AudioProcessQuery.isRunningOutput(processObject) {
                playingIdentifiers.insert(identifier)
            }
        }

        let refreshed = processesByIdentifier.map { identifier, processObjects in
            AudioApp(
                bundleIdentifier: identifier,
                name: nameByIdentifier[identifier] ?? Self.fallbackName(for: identifier),
                isPlaying: playingIdentifiers.contains(identifier),
                processObjectIDs: processObjects.sorted()
            )
        }

        let sorted = Self.sorted(refreshed, adjusted: { [weak self] in self?.hasAdjustment(for: $0) ?? false })
        if sorted != apps {
            apps = sorted
        }

        syncTaps()
    }

    // MARK: - Taps

    private func applyLevel(for bundleIdentifier: String) {
        if let tap = taps[bundleIdentifier] {
            tap.gain = Self.effectiveGain(
                volume: volume(for: bundleIdentifier),
                isMuted: isMuted(for: bundleIdentifier)
            )
        }
        syncTaps()
    }

    /// Brings the set of live taps in line with the stored levels and the apps
    /// that are currently playing.
    private func syncTaps() {
        guard Defaults[.enablePerAppVolume] else {
            tearDownAllTaps()
            return
        }

        guard let deviceID = AudioProcessQuery.defaultOutputDeviceID(),
              let deviceUID = AudioProcessQuery.deviceUID(deviceID) else {
            tearDownAllTaps()
            return
        }

        let processesByIdentifier = Dictionary(
            uniqueKeysWithValues: apps.map { ($0.bundleIdentifier, $0.processObjectIDs) }
        )

        // Drop taps that are no longer wanted, whose app has gone away, or
        // whose process set or output device has changed underneath them.
        // A tap whose late start failed has already torn itself down.
        var dropped: [AppVolumeTap] = []
        for (identifier, tap) in taps {
            let stillWanted = hasAdjustment(for: identifier)
            let processObjects = processesByIdentifier[identifier]
            let unchanged = tap.processObjectIDs == processObjects && tap.outputDeviceUID == deviceUID

            if !stillWanted || processObjects == nil || !unchanged || tap.isInvalidated {
                taps.removeValue(forKey: identifier)
                dropped.append(tap)
            }
        }
        invalidateAfterUnpublishing(dropped)

        for app in apps {
            let identifier = app.bundleIdentifier
            guard hasAdjustment(for: identifier), taps[identifier] == nil, !app.processObjectIDs.isEmpty else {
                continue
            }

            do {
                let tap = try AppVolumeTap(
                    bundleIdentifier: identifier,
                    processObjectIDs: app.processObjectIDs,
                    outputDeviceUID: deviceUID
                )
                tap.gain = Self.effectiveGain(volume: volume(for: identifier), isMuted: isMuted(for: identifier))
                tap.onStateChange = { [weak self] in
                    MainActor.assumeIsolated { self?.publishActiveTaps() }
                }
                try tap.activate()
                taps[identifier] = tap
                isPermissionBlocked = false
            } catch {
                os_log(.error, log: perAppVolumeLog, "Could not tap %{public}@: %{public}@",
                       identifier, String(describing: error))
                // A refused tap is almost always the audio-recording prompt not
                // having been accepted, so surface it rather than silently
                // leaving the slider with no effect.
                isPermissionBlocked = true
            }
        }

        // The set of taps just changed, and it is what decides whether
        // reconciliation still needs to run once nothing is watching.
        rescheduleReconciliation()
        publishActiveTaps()
    }

    private func tearDownAllTaps() {
        let dropped = Array(taps.values)
        taps.removeAll()
        invalidateAfterUnpublishing(dropped)
    }

    /// Withdraws the taps' pids from the published set first, then destroys
    /// them. The other way round, a reader that excludes those pids would
    /// leave the app unheard by it -- and at full level on the device -- for
    /// as long as it takes to notice; this way the worst case is the app
    /// sounding twice for an instant. Callers have already taken `dropped`
    /// out of `taps`.
    private func invalidateAfterUnpublishing(_ dropped: [AppVolumeTap]) {
        guard !dropped.isEmpty else { return }
        publishActiveTaps()
        for tap in dropped {
            tap.invalidate()
        }
    }

    /// Tells other processes which pids Atoll has silenced at source, so an
    /// app-wide capture (an output attenuator, say) can leave them out instead
    /// of playing them a second time at full level. On the main actor, never
    /// the audio thread; the publisher writes only when the content changes.
    private func publishActiveTaps() {
        activeTapsPublisher.publish(Self.activeTapsPayload(
            taps.mapValues { (isRendering: $0.isRendering, processIDs: $0.processIDs.map(Int.init)) }
        ))
    }

    // MARK: - Listeners

    private func installListeners() {
        guard processListListener == nil else { return }

        let systemObject = AudioObjectID(kAudioObjectSystemObject)

        var processListAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let processListBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.refreshApps() }
        }
        if AudioObjectAddPropertyListenerBlock(systemObject, &processListAddress, .main, processListBlock) == noErr {
            processListListener = processListBlock
        }

        var defaultDeviceAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let defaultDeviceBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                // Every aggregate is built around a specific output device, so
                // switching output has to rebuild them all.
                self?.tearDownAllTaps()
                self?.syncTaps()
            }
        }
        if AudioObjectAddPropertyListenerBlock(systemObject, &defaultDeviceAddress, .main, defaultDeviceBlock) == noErr {
            defaultDeviceListener = defaultDeviceBlock
        }
    }

    private func removeListeners() {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)

        if let processListListener {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyProcessObjectList,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &address, .main, processListListener)
            self.processListListener = nil
        }

        if let defaultDeviceListener {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &address, .main, defaultDeviceListener)
            self.defaultDeviceListener = nil
        }
    }

    // MARK: - Pure helpers

    nonisolated static func clampedVolume(_ volume: Double) -> Double {
        min(max(volume, 0), 1)
    }

    /// The gain the tap should apply. Muting wins over the slider, so a muted
    /// app stays silent when its level is changed.
    nonisolated static func effectiveGain(volume: Double, isMuted: Bool) -> Float {
        isMuted ? 0 : Float(clampedVolume(volume))
    }

    /// Whether this app needs a tap at all. An app at full volume and unmuted
    /// is left alone.
    nonisolated static func needsTap(volume: Double, isMuted: Bool) -> Bool {
        isMuted || clampedVolume(volume) != 1.0
    }

    nonisolated static func percentLabel(_ volume: Double) -> String {
        "\(Int((clampedVolume(volume) * 100).rounded()))%"
    }

    /// Rolls a helper process up to the app the user actually recognises.
    ///
    /// CoreAudio reports browser and player helpers under their own bundle IDs
    /// -- `com.tidal.desktop.player`, `com.google.Chrome.helper` -- which would
    /// otherwise show up as separate, unrecognisable rows next to the real app.
    nonisolated static func canonicalBundleIdentifier(
        _ identifier: String,
        among runningIdentifiers: Set<String>
    ) -> String {
        if runningIdentifiers.contains(identifier) { return identifier }

        // Longest matching ancestor wins, so `com.foo.bar.helper` prefers
        // `com.foo.bar` over `com.foo` when both are running.
        var components = identifier.split(separator: ".").map(String.init)
        var best: String?

        while components.count > 1 {
            components.removeLast()
            let candidate = components.joined(separator: ".")
            if runningIdentifiers.contains(candidate) {
                best = candidate
                break
            }
        }

        return best ?? identifier
    }

    /// Whether the manager should follow audio apps with no mixer open: the
    /// feature is on and at least one stored level actually needs a tap.
    nonisolated static func shouldKeepAdjustedAppsApplied(
        isEnabled: Bool,
        levels: [String: Double],
        muted: Set<String>
    ) -> Bool {
        guard isEnabled else { return false }
        if !muted.isEmpty { return true }
        return levels.values.contains { needsTap(volume: $0, isMuted: false) }
    }

    /// What goes in `perAppVolumeActiveTaps`: for each app whose tap is
    /// rendering -- the only state in which `mutedWhenTapped` has actually
    /// silenced its processes -- the sorted pids inside that tap.
    nonisolated static func activeTapsPayload(
        _ taps: [String: (isRendering: Bool, processIDs: [Int])]
    ) -> [String: [Int]] {
        var payload: [String: [Int]] = [:]
        for (identifier, tap) in taps where tap.isRendering {
            let pids = Array(Set(tap.processIDs)).sorted()
            if !pids.isEmpty { payload[identifier] = pids }
        }
        return payload
    }

    /// Playing apps first, then apps the user has already adjusted, then the
    /// rest alphabetically -- so the row someone opened the popover to reach is
    /// at the top.
    nonisolated static func sorted(_ apps: [AudioApp], adjusted: (String) -> Bool) -> [AudioApp] {
        apps.sorted { lhs, rhs in
            if lhs.isPlaying != rhs.isPlaying { return lhs.isPlaying }

            let lhsAdjusted = adjusted(lhs.bundleIdentifier)
            let rhsAdjusted = adjusted(rhs.bundleIdentifier)
            if lhsAdjusted != rhsAdjusted { return lhsAdjusted }

            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    /// The rows the Now Playing mixer lists: apps playing right now, and apps
    /// the user has moved off the default even while they are silent, so a
    /// muted or lowered app can always be found again.
    ///
    /// `keeping` holds apps the column is already showing. Without it, a
    /// silent app dragged back to 100% would vanish from under the pointer
    /// mid-drag; the column lets it go once it closes.
    ///
    /// Apps in `hidden` never show, whatever their state.
    nonisolated static func mixerApps(
        _ apps: [AudioApp],
        adjusted: (String) -> Bool,
        hidden: Set<String> = [],
        keeping shown: Set<String> = []
    ) -> [AudioApp] {
        apps.filter { app in
            guard !hidden.contains(app.bundleIdentifier) else { return false }
            return app.isPlaying || adjusted(app.bundleIdentifier) || shown.contains(app.bundleIdentifier)
        }
    }

    /// Puts rows in the order they first appeared while a list is open.
    ///
    /// `sorted(_:adjusted:)` ranks playing apps first, and "playing" flickers
    /// with every pause between tracks -- re-sorting on each refresh made rows
    /// jump about under the pointer. Rows already in `order` keep their slot;
    /// newcomers follow in the order they arrive.
    nonisolated static func stablyOrdered(_ apps: [AudioApp], following order: [String]) -> [AudioApp] {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return apps.enumerated()
            .sorted { lhs, rhs in
                switch (rank[lhs.element.bundleIdentifier], rank[rhs.element.bundleIdentifier]) {
                case let (l?, r?): return l < r
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return lhs.offset < rhs.offset
                }
            }
            .map(\.element)
    }

    /// The order to remember after showing `identifiers`: everything seen so
    /// far, in place, then anything new. Apps that drop out keep their slot,
    /// so one that briefly loses its audio process comes back where it was.
    nonisolated static func mergedOrder(_ order: [String], appending identifiers: [String]) -> [String] {
        var seen = Set(order)
        var merged = order
        for identifier in identifiers where seen.insert(identifier).inserted {
            merged.append(identifier)
        }
        return merged
    }

    /// Whether the mixer has the Now Playing tab to live in. Minimalistic mode
    /// has no tab bar, and the tab is gone with the standard media controls
    /// off; the header button stays for those, so an app left muted always
    /// has a way back.
    nonisolated static func mixerLivesInNowPlaying(showStandardMediaControls: Bool, isMinimalistic: Bool) -> Bool {
        showStandardMediaControls && !isMinimalistic
    }

    /// Last resort label for an app that is not in `runningApplications`.
    nonisolated static func fallbackName(for identifier: String) -> String {
        identifier.split(separator: ".").last.map(String.init) ?? identifier
    }
}

/// Writes the active-tap contract read by other processes, only when its
/// content changes.
///
/// Contract, in Atoll's own defaults domain (`com.Ebullioscopic.Atoll`):
/// - `perAppVolumeActiveTaps`: canonical bundle id -> the pids, helpers
///   included, that are inside a live, muting tap. Empty when there is none,
///   including right after launch and at a normal quit.
/// - `perAppVolumeActiveTapsOwnerPID`: the pid of the Atoll that wrote it, so
///   a reader can discard what a crashed instance left behind.
struct PerAppVolumeActiveTapsPublisher {
    static let tapsKey = "perAppVolumeActiveTaps"
    static let ownerPIDKey = "perAppVolumeActiveTapsOwnerPID"

    let defaults: UserDefaults
    let ownerPID: Int
    /// Nil until the first write, so the first publish always lands -- that
    /// is what clears a previous run's entries at launch.
    private(set) var lastPublished: [String: [Int]]?
    /// Set while quitting: from then on, write only if no other instance
    /// has since claimed the keys.
    var isTerminating = false

    init(defaults: UserDefaults, ownerPID: Int) {
        self.defaults = defaults
        self.ownerPID = ownerPID
    }

    @discardableResult
    mutating func publish(_ payload: [String: [Int]]) -> Bool {
        guard payload != lastPublished else { return false }
        if isTerminating,
           let owner = defaults.object(forKey: Self.ownerPIDKey) as? Int, owner != ownerPID {
            return false
        }
        defaults.set(payload, forKey: Self.tapsKey)
        defaults.set(ownerPID, forKey: Self.ownerPIDKey)
        lastPublished = payload
        return true
    }
}
