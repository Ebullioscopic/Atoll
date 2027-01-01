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
import CoreAudio
import SwiftUI
import Combine

/// Watches whether any app is recording from a microphone.
///
/// The answer comes from CoreAudio's per-process `IsRunningInput` flag — the
/// same "is this process capturing input" fact macOS uses for its own orange
/// dot — rather than from whether the default input *device* is running.
/// Reading the device alone went wrong in several ways: the monitor bound to
/// whichever device was the default at start-up and never rebound when the
/// default changed or that device disappeared, so its last "running" reading
/// could stick; a device that also does output reports itself running while it
/// only plays audio; and an app recording from a non-default microphone was
/// missed entirely.
///
/// Everything is event-driven: listeners on the process list, on each
/// process's input flag, on the default input device and on that device's
/// running state all lead to the same recount, and nothing polls.
@MainActor
class MicrophoneMonitor: ObservableObject {
    // MARK: - Published Properties
    @Published var isMicActive: Bool = false
    @Published var activeApp: String? = nil
    @Published var isMonitoring: Bool = false
    
    private struct ProcessListenerRegistration {
        var runningInput: AudioObjectPropertyListenerBlock?
        var inputDevices: AudioObjectPropertyListenerBlock?
    }

    // MARK: - Private Properties
    private var defaultInputDevice: AudioDeviceID = 0
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var defaultDeviceListener: AudioObjectPropertyListenerBlock?
    private var processListListener: AudioObjectPropertyListenerBlock?
    private var processListeners: [AudioObjectID: ProcessListenerRegistration] = [:]
    private var deactivationTask: Task<Void, Never>?
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    
    private static let systemObject = AudioObjectID(kAudioObjectSystemObject)
    
    // MARK: - Initialization
    init() {}
    
    // MARK: - Public Methods
    
    /// Start monitoring microphone usage
    func startMonitoring() {
        guard !isMonitoring else { return }
        
        print("MicrophoneMonitor: 🟢 Starting microphone monitoring...")
        isMonitoring = true
        
        installSystemListeners()
        rebindDefaultInputDevice()
        syncProcessListeners()
        checkMicrophoneStatus()
    }
    
    /// Stop monitoring microphone usage
    func stopMonitoring() {
        guard isMonitoring else { return }
        
        print("MicrophoneMonitor: 🛑 Stopping monitoring...")
        isMonitoring = false
        
        removeSystemListeners()
        removeDeviceListener()
        removeAllProcessListeners()
        
        deactivationTask?.cancel()
        deactivationTask = nil
        if isMicActive {
            isMicActive = false
        }
        activeApp = nil
    }
    
    /// Toggle monitoring state
    func toggleMonitoring() {
        if isMonitoring {
            stopMonitoring()
        } else {
            startMonitoring()
        }
    }
    
    /// Recount who is recording and publish the result. Turning on is
    /// immediate; turning off waits briefly so an app that restarts its input
    /// stream does not make the indicator blink.
    func checkMicrophoneStatus() {
        guard isMonitoring else { return }
        
        if isInputRunning() {
            deactivationTask?.cancel()
            deactivationTask = nil
            if !isMicActive {
                print("MicrophoneMonitor: 🔄 Microphone became ACTIVE")
                withAnimation(.smooth) {
                    isMicActive = true
                }
                activeApp = "Unknown App"
            }
        } else if isMicActive {
            guard deactivationTask == nil else { return }
            deactivationTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                guard !Task.isCancelled, let self else { return }
                self.deactivationTask = nil
                if !self.isInputRunning() {
                    print("MicrophoneMonitor: ⚪ Microphone INACTIVE (debounced)")
                    withAnimation(.smooth) {
                        self.isMicActive = false
                    }
                    self.activeApp = nil
                }
            }
        }
    }
    
    // MARK: - State
    
    /// Whether any other process is capturing from an actual microphone input
    /// device right now.
    ///
    /// CoreAudio sets `kAudioProcessPropertyIsRunningInput` not only for
    /// microphone capture, but also for any app reading system playback audio
    /// via a CoreAudio Process Tap (such as audio routers, equalizers, or
    /// Atoll's own visualizer/per-app volume taps). Checking each process's
    /// input device list (`kAudioProcessPropertyDevices` in input scope)
    /// distinguishes real microphone capture from process-tap-only loopback:
    /// a tap-only process reports no input devices (or only a tap-backed
    /// aggregate device with no input-capable subdevices).
    private func isInputRunning() -> Bool {
        let processes = AudioProcessQuery.processObjectIDs()
        guard !processes.isEmpty else {
            return defaultInputDevice != 0 && Self.isDeviceRunningSomewhere(defaultInputDevice)
        }
        return processes.contains { process in
            Self.isProcessCapturingMicrophone(
                isRunningInput: Self.isRunningInput(process),
                isOwnProcess: AudioProcessQuery.pid(for: process) == ownPID,
                inputDevices: AudioProcessQuery.inputDeviceIDs(for: process),
                isMicrophoneDevice: Self.isMicrophoneInputDevice
            )
        }
    }

    nonisolated static func isProcessCapturingMicrophone(
        isRunningInput: Bool,
        isOwnProcess: Bool,
        inputDevices: [AudioDeviceID]?,
        isMicrophoneDevice: (AudioDeviceID) -> Bool = { _ in true }
    ) -> Bool {
        guard isRunningInput, !isOwnProcess else { return false }
        guard let inputDevices else { return true }
        return inputDevices.contains(where: isMicrophoneDevice)
    }
    
    // MARK: - Listeners
    
    private func installSystemListeners() {
        if defaultDeviceListener == nil {
            var address = Self.address(kAudioHardwarePropertyDefaultInputDevice)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor in
                    guard let self, self.isMonitoring else { return }
                    self.rebindDefaultInputDevice()
                    self.checkMicrophoneStatus()
                }
            }
            if AudioObjectAddPropertyListenerBlock(Self.systemObject, &address, .main, block) == noErr {
                defaultDeviceListener = block
            }
        }
        
        if processListListener == nil {
            var address = Self.address(kAudioHardwarePropertyProcessObjectList)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor in
                    guard let self, self.isMonitoring else { return }
                    self.syncProcessListeners()
                    self.checkMicrophoneStatus()
                }
            }
            if AudioObjectAddPropertyListenerBlock(Self.systemObject, &address, .main, block) == noErr {
                processListListener = block
            }
        }
    }
    
    private func removeSystemListeners() {
        if let block = defaultDeviceListener {
            var address = Self.address(kAudioHardwarePropertyDefaultInputDevice)
            AudioObjectRemovePropertyListenerBlock(Self.systemObject, &address, .main, block)
            defaultDeviceListener = nil
        }
        if let block = processListListener {
            var address = Self.address(kAudioHardwarePropertyProcessObjectList)
            AudioObjectRemovePropertyListenerBlock(Self.systemObject, &address, .main, block)
            processListListener = nil
        }
    }
    
    /// Follow the current default input device, dropping the listener on the
    /// previous one. The device's running state is only a prompt to recount.
    private func rebindDefaultInputDevice() {
        let device = getDefaultInputDevice()
        guard device != defaultInputDevice || deviceListener == nil else { return }
        
        removeDeviceListener()
        defaultInputDevice = device
        guard device != 0 else {
            print("MicrophoneMonitor: ⚠️ No input device found")
            return
        }
        
        var address = Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.checkMicrophoneStatus() }
        }
        if AudioObjectAddPropertyListenerBlock(device, &address, .main, block) == noErr {
            deviceListener = block
        }
    }
    
    private func removeDeviceListener() {
        guard let block = deviceListener else { return }
        var address = Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        AudioObjectRemovePropertyListenerBlock(defaultInputDevice, &address, .main, block)
        deviceListener = nil
    }
    
    /// Keep `IsRunningInput` and input-device listeners per live process object.
    ///
    /// Watching input devices as well ensures that a process already running a
    /// CoreAudio Process Tap (`IsRunningInput == 1`) triggers a recount if it
    /// later opens or closes a real microphone.
    private func syncProcessListeners() {
        let current = Set(AudioProcessQuery.processObjectIDs())
        
        for (process, registration) in processListeners where !current.contains(process) {
            removeProcessListeners(for: process, registration: registration)
            processListeners[process] = nil
        }
        
        for process in current {
            var registration = processListeners[process] ?? ProcessListenerRegistration()
            if registration.runningInput == nil {
                var runningAddress = Self.address(kAudioProcessPropertyIsRunningInput)
                let runningBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                    Task { @MainActor in self?.checkMicrophoneStatus() }
                }
                if AudioObjectAddPropertyListenerBlock(process, &runningAddress, .main, runningBlock) == noErr {
                    registration.runningInput = runningBlock
                }
            }

            if registration.inputDevices == nil {
                var devicesAddress = Self.address(
                    kAudioProcessPropertyDevices,
                    scope: kAudioObjectPropertyScopeInput
                )
                let devicesBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                    Task { @MainActor in self?.checkMicrophoneStatus() }
                }
                if AudioObjectAddPropertyListenerBlock(process, &devicesAddress, .main, devicesBlock) == noErr {
                    registration.inputDevices = devicesBlock
                }
            }

            if registration.runningInput != nil || registration.inputDevices != nil {
                processListeners[process] = registration
            }
        }
    }
    
    private func removeAllProcessListeners() {
        for (process, registration) in processListeners {
            removeProcessListeners(for: process, registration: registration)
        }
        processListeners.removeAll()
    }

    private func removeProcessListeners(
        for process: AudioObjectID,
        registration: ProcessListenerRegistration
    ) {
        if let block = registration.runningInput {
            var address = Self.address(kAudioProcessPropertyIsRunningInput)
            AudioObjectRemovePropertyListenerBlock(process, &address, .main, block)
        }
        if let block = registration.inputDevices {
            var address = Self.address(
                kAudioProcessPropertyDevices,
                scope: kAudioObjectPropertyScopeInput
            )
            AudioObjectRemovePropertyListenerBlock(process, &address, .main, block)
        }
    }
    
    // MARK: - CoreAudio reads
    
    private nonisolated static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    /// Returns `false` only for aggregate devices backed by a Process Tap that
    /// are confirmed to have no input-capable subdevices of their own.
    ///
    /// Nested CoreAudio query failures fall back conservatively to `true` so
    /// real microphone capture through a mixed Tap + microphone aggregate is
    /// never suppressed.
    private nonisolated static func isMicrophoneInputDevice(_ deviceID: AudioDeviceID) -> Bool {
        var tapAddress = address(kAudioAggregateDevicePropertyTapList)
        guard AudioObjectHasProperty(deviceID, &tapAddress) else {
            return true
        }
        var tapSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &tapAddress, 0, nil, &tapSize) == noErr,
              tapSize > 0 else {
            return true
        }

        return tapBackedAggregateHasMicrophoneInput(
            subDevices: activeSubDeviceIDs(for: deviceID),
            subDeviceHasInputChannels: hasInputChannels
        )
    }

    nonisolated static func tapBackedAggregateHasMicrophoneInput(
        subDevices: [AudioDeviceID]?,
        subDeviceHasInputChannels: (AudioDeviceID) -> Bool?
    ) -> Bool {
        guard let subDevices else { return true }
        return subDevices.contains { subDevice in
            subDevice != kAudioObjectUnknown && (subDeviceHasInputChannels(subDevice) ?? true)
        }
    }

    private nonisolated static func activeSubDeviceIDs(for deviceID: AudioDeviceID) -> [AudioDeviceID]? {
        var subAddress = address(kAudioAggregateDevicePropertyActiveSubDeviceList)
        var subSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &subAddress, 0, nil, &subSize) == noErr else {
            return nil
        }
        guard subSize >= UInt32(MemoryLayout<AudioDeviceID>.size) else {
            return []
        }

        var subDevices = [AudioDeviceID](
            repeating: AudioDeviceID(kAudioObjectUnknown),
            count: Int(subSize) / MemoryLayout<AudioDeviceID>.size
        )
        guard AudioObjectGetPropertyData(deviceID, &subAddress, 0, nil, &subSize, &subDevices) == noErr else {
            return nil
        }

        return subDevices
    }

    private nonisolated static func hasInputChannels(_ deviceID: AudioDeviceID) -> Bool? {
        var cfgAddress = address(
            kAudioDevicePropertyStreamConfiguration,
            scope: kAudioObjectPropertyScopeInput
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &cfgAddress, 0, nil, &size) == noErr else {
            return nil
        }
        guard size > 0 else {
            return false
        }

        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }

        guard AudioObjectGetPropertyData(deviceID, &cfgAddress, 0, nil, &size, raw) == noErr else {
            return nil
        }

        let bufferList = UnsafeMutableAudioBufferListPointer(
            raw.assumingMemoryBound(to: AudioBufferList.self)
        )
        return bufferList.contains { $0.mNumberChannels > 0 }
    }
    
    /// Get default input device ID
    private func getDefaultInputDevice() -> AudioDeviceID {
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = Self.address(kAudioHardwarePropertyDefaultInputDevice)
        
        let status = AudioObjectGetPropertyData(Self.systemObject, &address, 0, nil, &size, &deviceID)
        guard status == noErr, deviceID != kAudioObjectUnknown else { return 0 }
        return deviceID
    }
    
    private static func isRunningInput(_ process: AudioObjectID) -> Bool {
        readFlag(process, kAudioProcessPropertyIsRunningInput)
    }
    
    private static func isDeviceRunningSomewhere(_ device: AudioDeviceID) -> Bool {
        readFlag(device, kAudioDevicePropertyDeviceIsRunningSomewhere)
    }
    
    private static func readFlag(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var address = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else {
            return false
        }
        return value != 0
    }
}

// MARK: - Extensions

extension MicrophoneMonitor {
    /// Get current microphone status without async
    var currentMicStatus: Bool {
        return isMicActive
    }
    
    /// Check if monitoring is available
    var isMonitoringAvailable: Bool {
        return getDefaultInputDevice() != 0
    }
}
