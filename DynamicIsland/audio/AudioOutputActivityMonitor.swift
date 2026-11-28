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

import CoreAudio
import Foundation
import os.log

private let outputActivityLog = OSLog(subsystem: "com.atoll.dynamicisland", category: "AutoPause")

/// Which of a set of apps is sending audio to an output device, followed
/// through CoreAudio listeners rather than a timer.
///
/// - The system's process list says when an app gains or loses an audio
///   process.
/// - Each matching process is watched through `kAudioProcessPropertyIsRunning`,
///   and `kAudioProcessPropertyIsRunningOutput` is read when it fires. A
///   listener on IsRunningOutput itself is accepted but never called (checked
///   on macOS 27); IsRunning fires when output starts and stops.
///
/// Limits, both from what CoreAudio reports:
/// - While a process also runs audio input (a call, dictation), starting or
///   stopping output does not change IsRunning, so that change goes unseen
///   until the next one. A stop missed this way keeps the music paused until
///   the input stops too.
/// - Chromium keeps its output running about ten seconds after a page goes
///   quiet, so a Chromium browser reads as sounding that much longer.
///   Firefox-based browsers stop with the audio.
///
/// Nothing is registered while stopped, and no audio is read: no permission
/// is needed.
@MainActor
final class AudioOutputActivityMonitor {
    /// Called with the triggers sounding now, whenever that set changes.
    var onChange: ((Set<String>) -> Void)?

    private(set) var isRunning = false
    private(set) var sounding: Set<String> = []

    private var triggers: [String] = []
    private var excluded: String?
    private var processListListener: AudioObjectPropertyListenerBlock?
    /// The process objects belonging to a trigger, and the listener on each.
    private var watched: [AudioObjectID: (trigger: String, listener: AudioObjectPropertyListenerBlock)] = [:]

    /// Starts watching, or updates what is watched, and returns the triggers
    /// sounding right now. Does not call `onChange` for that first reading.
    @discardableResult
    func start(triggers: [String], excluding excluded: String?) -> Set<String> {
        let changed = triggers != self.triggers || excluded != self.excluded
        self.triggers = triggers
        self.excluded = excluded

        if !isRunning {
            isRunning = true
            installProcessListListener()
            rescan(notify: false)
        } else if changed {
            // A process may belong to another trigger now, or to none.
            removeProcessListeners()
            rescan(notify: false)
        }
        return sounding
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        removeProcessListListener()
        removeProcessListeners()
        sounding = []
    }

    // MARK: - Scanning

    private func rescan(notify: Bool) {
        guard isRunning else { return }

        var current: [AudioObjectID: String] = [:]
        for processObject in AudioProcessQuery.processObjectIDs() {
            guard let identifier = AudioProcessQuery.bundleIdentifier(for: processObject),
                  let trigger = MediaAutoPause.trigger(
                      forProcessBundleIdentifier: identifier,
                      triggers: triggers,
                      excluding: excluded
                  ) else { continue }
            current[processObject] = trigger
        }

        for processObject in watched.keys where current[processObject] == nil {
            removeListener(from: processObject)
        }
        for (processObject, trigger) in current where watched[processObject] == nil {
            addListener(to: processObject, trigger: trigger)
        }

        refreshSounding(notify: notify)
    }

    private func refreshSounding(notify: Bool) {
        guard isRunning else { return }
        var now: Set<String> = []
        for (processObject, entry) in watched where AudioProcessQuery.isRunningOutput(processObject) {
            now.insert(entry.trigger)
        }
        guard now != sounding else { return }
        sounding = now
        if notify { onChange?(now) }
    }

    // MARK: - Listeners

    private static let processListAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyProcessObjectList,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    private static let isRunningAddress = AudioObjectPropertyAddress(
        mSelector: kAudioProcessPropertyIsRunning,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    private func installProcessListListener() {
        guard processListListener == nil else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.rescan(notify: true) }
        }
        var address = Self.processListAddress
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, .main, block
        )
        if status == noErr {
            processListListener = block
        } else {
            os_log(.error, log: outputActivityLog, "Process list listener refused: %d", status)
        }
    }

    private func removeProcessListListener() {
        guard let processListListener else { return }
        var address = Self.processListAddress
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, .main, processListListener
        )
        self.processListListener = nil
    }

    private func addListener(to processObject: AudioObjectID, trigger: String) {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refreshSounding(notify: true) }
        }
        var address = Self.isRunningAddress
        let status = AudioObjectAddPropertyListenerBlock(processObject, &address, .main, block)
        guard status == noErr else {
            os_log(.error, log: outputActivityLog, "IsRunning listener refused for %{public}@: %d", trigger, status)
            return
        }
        watched[processObject] = (trigger, block)
    }

    private func removeListener(from processObject: AudioObjectID) {
        guard let entry = watched.removeValue(forKey: processObject) else { return }
        var address = Self.isRunningAddress
        // Fails harmlessly when the process is already gone.
        AudioObjectRemovePropertyListenerBlock(processObject, &address, .main, entry.listener)
    }

    private func removeProcessListeners() {
        for processObject in Array(watched.keys) {
            removeListener(from: processObject)
        }
    }
}
