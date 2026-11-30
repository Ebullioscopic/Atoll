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
import os
import CoreGraphics
import IOKit

extension Notification.Name {
    static let systemVolumeDidChange = Notification.Name("DynamicIsland.systemVolumeDidChange")
    static let systemBrightnessDidChange = Notification.Name("DynamicIsland.systemBrightnessDidChange")
    static let systemAudioRouteDidChange = Notification.Name("DynamicIsland.systemAudioRouteDidChange")
}

final class HUDSuppressionCoordinator {
    static let shared = HUDSuppressionCoordinator()

    private let queue = DispatchQueue(label: "com.dynamicisland.hud-suppression")
    private var volumeSuppressedUntil: Date?

    func suppressVolumeHUD(for interval: TimeInterval) {
        guard interval > 0 else { return }
        queue.sync {
            let proposed = Date().addingTimeInterval(interval)
            if let current = volumeSuppressedUntil {
                volumeSuppressedUntil = max(current, proposed)
            } else {
                volumeSuppressedUntil = proposed
            }
        }
    }

    var shouldSuppressVolumeHUD: Bool {
        queue.sync {
            guard let expiration = volumeSuppressedUntil else {
                return false
            }
            if Date() < expiration {
                return true
            }
            volumeSuppressedUntil = nil
            return false
        }
    }
}

/// Volume key steps waiting to be written, merged into one net change.
///
/// A CoreAudio volume write can block for a long time (Bluetooth outputs in
/// particular). When every key press ran its own write in turn, a burst of
/// presses queued up writes that kept stepping the volume for seconds after
/// the keys were released. Presses that arrive while a write is in flight are
/// summed here and applied together by the next one.
///
/// A mute toggle queued between steps closes the open batch, so steps pressed
/// after the mute are applied after it instead of being merged ahead of it.
struct VolumeAdjustAccumulator {
    private(set) var pendingDelta: Float = 0
    private(set) var isScheduled = false
    /// Closed batches whose writes are already queued, oldest first.
    private var closedDeltas: [Float] = []

    /// Adds a step. Returns true when no write is scheduled yet, meaning the
    /// caller has to schedule one.
    mutating func add(_ delta: Float) -> Bool {
        pendingDelta += delta
        guard !isScheduled else { return false }
        isScheduled = true
        return true
    }

    /// Seals the batch in progress so later steps start a new write, queued
    /// behind whatever is enqueued next.
    mutating func close() {
        guard isScheduled else { return }
        closedDeltas.append(pendingDelta)
        pendingDelta = 0
        isScheduled = false
    }

    /// Takes the oldest batch, for the scheduled write to apply. Writes run in
    /// the order they were scheduled, so closed batches come before the open one.
    mutating func take() -> Float {
        if !closedDeltas.isEmpty {
            return closedDeltas.removeFirst()
        }
        defer {
            pendingDelta = 0
            isScheduled = false
        }
        return pendingDelta
    }
}

final class SystemVolumeController {
    static let shared = SystemVolumeController()

    var onVolumeChange: ((Float, Bool) -> Void)?
    var onRouteChange: (() -> Void)?

    private let callbackQueue = DispatchQueue(label: "com.dynamicisland.volume-listener")
    /// Written from `callbackQueue` when the route changes and read from
    /// wherever a volume is asked for, so it is not a plain stored property.
    private let deviceIDStorage = OSAllocatedUnfairLock(initialState: AudioDeviceID(0))

    private var currentDeviceID: AudioDeviceID {
        get { deviceIDStorage.withLock { $0 } }
        set { deviceIDStorage.withLock { $0 = newValue } }
    }
    /// Transport of the default output, refreshed with `currentDeviceID`, so
    /// views can ask for it while rendering without a CoreAudio round trip.
    private let transportTypeStorage = OSAllocatedUnfairLock(initialState: UInt32(0))
    private var listenersInstalled = false
    private struct InstalledListener {
        let deviceID: AudioDeviceID
        let address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }

    private var installedListeners: [InstalledListener] = []
    private var volumeElement: AudioObjectPropertyElement?
    private var muteElement: AudioObjectPropertyElement?
    private let silenceThreshold: Float = 0.001 // Treat very low values as mute requests.

    /// `kAudioHardwareServiceDeviceProperty_VirtualMainVolume` ('vmvc').
    ///
    /// The property macOS's own volume UI works through. Some outputs publish
    /// no per-channel `VolumeScalar` at all -- HDMI and DisplayPort commonly,
    /// and built-in speakers on some Macs -- but still answer this one.
    private let virtualMainVolumeSelector = AudioObjectPropertySelector(0x766D_7663)

    /// The last level actually read from the hardware, per device.
    ///
    /// A failed read used to be reported as zero, which is a real volume and
    /// therefore indistinguishable from silence: the slider dropped to the
    /// bottom and stayed there. Holding the last known level makes a failed
    /// read do nothing instead of lying.
    ///
    /// Keyed by device because levels are not shared: headphones at 20% and
    /// speakers at 80% are two different facts, and answering one with the
    /// other after a route change would be a fresh way of being wrong. The
    /// most recent reading of any device is kept as the last resort, for a
    /// device that has never yet answered -- "unchanged" is a better guess
    /// than "silent" when the truth is "unknown".
    private struct VolumeMemory {
        var byDevice: [AudioDeviceID: Float] = [:]
        /// Absent until some device has answered once.
        ///
        /// Starting this at zero gave the same protection everywhere except
        /// the one place it was needed most: before the first successful
        /// read there was nothing to hold, so an unreadable device at launch
        /// published 0% -- silence the user never asked for, and
        /// indistinguishable from having turned it down themselves.
        var mostRecent: Float?
    }

    private let volumeMemory = OSAllocatedUnfairLock(initialState: VolumeMemory())
    private let pendingKeyAdjust = OSAllocatedUnfairLock(initialState: VolumeAdjustAccumulator())

    private let candidateElements: [AudioObjectPropertyElement] = [
        kAudioObjectPropertyElementMain,
        AudioObjectPropertyElement(1),
        AudioObjectPropertyElement(2)
    ]

    private init() {
        currentDeviceID = resolveDefaultDevice()
        refreshTransportType()
        refreshPropertyElements()
        installDefaultDeviceListener()
        installVolumeListeners(for: currentDeviceID)
        notifyCurrentState()
    }

    func start() {
        // Listeners are installed during init, nothing else required.
    }

    func stop() {
        // We keep listeners alive for the app lifetime; clearing closures prevents UI updates.
        onVolumeChange = nil
        onRouteChange = nil
    }

    func adjust(by delta: Float) {
        guard delta != 0 else { return }
        if isMuted {
            setMuted(false)
        }

        let deviceID = currentDeviceID
        // Reads on the way through, so a device that can answer populates its
        // own entry before the check below.
        let current = currentVolume

        // A relative change needs a real level to be relative to. `getVolume`
        // will happily answer with another device's level rather than report a
        // zero it does not mean -- fine for showing a slider, not fine as the
        // base for a write, where being 60 points out moves the volume 60
        // points. Absolute sets from the slider still work; only the delta is
        // refused.
        guard volumeMemory.withLock({ $0.byDevice[deviceID] != nil }) else {
            NSLog("⚠️ Not adjusting volume on \(deviceID): no confirmed level to adjust from")
            return
        }

        setVolume(max(0, min(1, current + delta)), on: deviceID)
    }

    /// Applies a volume key step off the main thread.
    ///
    /// The media key tap is serviced on the main run loop, so a blocking write
    /// there both delays later presses and risks the tap being disabled.
    /// Writes run on the listener queue, which already serialises this
    /// controller's CoreAudio work, and steps that arrive meanwhile are merged.
    func enqueueKeyAdjust(by delta: Float) {
        guard delta != 0 else { return }
        guard pendingKeyAdjust.withLock({ $0.add(delta) }) else { return }
        callbackQueue.async { [weak self] in
            guard let self else { return }
            let delta = self.pendingKeyAdjust.withLock { $0.take() }
            self.adjust(by: delta)
        }
    }

    /// The mute key's counterpart to `enqueueKeyAdjust`, on the same queue so
    /// a mute pressed right after a volume key lands after that step.
    func enqueueKeyToggleMute() {
        pendingKeyAdjust.withLock { $0.close() }
        callbackQueue.async { [weak self] in
            self?.toggleMute()
        }
    }

    func toggleMute() {
        setMuted(!isMuted)
    }

    var currentVolume: Float {
        getVolume()
    }

    var isMuted: Bool {
        getMuteState()
    }

    /// CoreAudio transport type of the default output, or 0 if unknown.
    var defaultOutputTransportType: UInt32 {
        transportTypeStorage.withLock { $0 }
    }

    /// True when sound is actually going to a Bluetooth device. A paired pair
    /// of AirPods being connected says nothing about where audio is routed.
    var isDefaultOutputBluetooth: Bool {
        let transport = transportTypeStorage.withLock { $0 }
        return transport == kAudioDeviceTransportTypeBluetooth
            || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    func setVolume(_ value: Float) {
        setVolume(value, on: currentDeviceID)
    }

    /// Writes a level to one named device.
    ///
    /// The device is a parameter rather than something each step looks up for
    /// itself, because the steps are not instantaneous: elements are discovered
    /// on whatever device is default at that moment, and the write happens
    /// after. A route change in between had the write aiming the old device's
    /// elements at the new device.
    private func setVolume(_ value: Float, on deviceID: AudioDeviceID) {
        let clamped = max(0, min(1, value))
        let currentlyMuted = getMuteState(on: deviceID)

        if clamped <= silenceThreshold {
            if !currentlyMuted {
                setMuted(true, on: deviceID)
            }
        } else if currentlyMuted {
            setMuted(false, on: deviceID)
        }

        let elements = volumeElements(on: deviceID)
        var wrote = false

        if elements.isEmpty {
            var volume = clamped
            wrote = setData(selector: kAudioDevicePropertyVolumeScalar, on: deviceID, data: &volume) == noErr
        } else {
            for element in elements {
                var volume = clamped
                let status = setData(selector: kAudioDevicePropertyVolumeScalar, element: element, on: deviceID, data: &volume)
                if status == noErr {
                    cache(element: element, for: kAudioDevicePropertyVolumeScalar)
                    wrote = true
                } else {
                    NSLog("⚠️ Failed to set volume for element \(element): \(status)")
                }
            }
        }

        // Same fallback the read side uses, for the same devices: a scalar
        // nobody accepted does not mean the volume cannot be set.
        if !wrote, writeVirtualMainVolume(clamped, on: deviceID) {
            wrote = true
        }

        if wrote {
            // The device has just been told what its level is, so that is what
            // it is until a read says otherwise. Without this, the read that
            // `notifyCurrentState` is about to do can fail and hand back the
            // level from before the write -- and the slider springs back to
            // where the user just dragged it from.
            volumeMemory.withLock {
                $0.byDevice[deviceID] = clamped
                $0.mostRecent = clamped
            }
        } else {
            NSLog("⚠️ Failed to set volume on \(deviceID)")
        }

        notifyCurrentState()
    }

    func setMuted(_ muted: Bool) {
        setMuted(muted, on: currentDeviceID)
    }

    private func setMuted(_ muted: Bool, on deviceID: AudioDeviceID) {
        var muteFlag: UInt32 = muted ? 1 : 0
        let elements = muteElements(on: deviceID)

        if elements.isEmpty {
            let status = setData(selector: kAudioDevicePropertyMute, on: deviceID, data: &muteFlag)
            if status != noErr {
                NSLog("⚠️ Failed to set mute state: \(status)")
            }
            return
        }

        for element in elements {
            var value = muteFlag
            let status = setData(selector: kAudioDevicePropertyMute, element: element, on: deviceID, data: &value)
            if status != noErr {
                NSLog("⚠️ Failed to set mute state for element \(element): \(status)")
            } else {
                cache(element: element, for: kAudioDevicePropertyMute)
            }
        }
    }

    // MARK: - Private

    private func resolveDefaultDevice() -> AudioDeviceID {
        var deviceID = AudioDeviceID()
        var size = UInt32(MemoryLayout.size(ofValue: deviceID))
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        if status != noErr {
            NSLog("⚠️ Unable to fetch default audio device: \(status)")
        }
        return deviceID
    }

    private func refreshTransportType() {
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(currentDeviceID, &address, 0, nil, &size, &transport)
        let resolved: UInt32 = status == noErr ? transport : 0
        transportTypeStorage.withLock { $0 = resolved }
    }

    private func installDefaultDeviceListener() {
        guard !listenersInstalled else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            callbackQueue
        ) { [weak self] _, _ in
            guard let self else { return }
            self.handleDefaultDeviceChanged()
        }
        if status != noErr {
            NSLog("⚠️ Failed to install default device listener: \(status)")
        }
        listenersInstalled = true
    }

    private func installVolumeListeners(for deviceID: AudioDeviceID) {
        // Route changes call this again. Without taking the old ones down
        // first, every change left another live pair listening to a device we
        // no longer read, each still calling notifyCurrentState.
        removeVolumeListeners()

        if let element = resolveElement(selector: kAudioDevicePropertyVolumeScalar, deviceID: deviceID) {
            volumeElement = element
            addVolumeListener(selector: kAudioDevicePropertyVolumeScalar, element: element, deviceID: deviceID)
        }

        if let element = resolveElement(selector: kAudioDevicePropertyMute, deviceID: deviceID) {
            muteElement = element
            addVolumeListener(selector: kAudioDevicePropertyMute, element: element, deviceID: deviceID)
        }

        // The devices this fallback exists for are exactly the ones with no
        // scalar element to listen on, so without this they would read
        // correctly once and then never hear about a change made anywhere
        // else -- the keyboard keys, Control Centre, another app.
        var virtualAddress = makeAddress(selector: virtualMainVolumeSelector, element: kAudioObjectPropertyElementMain)
        if propertyExists(deviceID: deviceID, address: &virtualAddress) {
            addVolumeListener(selector: virtualMainVolumeSelector, element: kAudioObjectPropertyElementMain, deviceID: deviceID)
        }
    }

    private func addVolumeListener(
        selector: AudioObjectPropertySelector,
        element: AudioObjectPropertyElement,
        deviceID: AudioDeviceID
    ) {
        var address = makeAddress(selector: selector, element: element)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.notifyCurrentState()
        }

        let status = AudioObjectAddPropertyListenerBlock(deviceID, &address, callbackQueue, block)
        guard status == noErr else {
            NSLog("⚠️ Failed to observe volume property on \(deviceID): \(status)")
            return
        }

        installedListeners.append(InstalledListener(deviceID: deviceID, address: address, block: block))
    }

    private func removeVolumeListeners() {
        for listener in installedListeners {
            var address = listener.address
            AudioObjectRemovePropertyListenerBlock(listener.deviceID, &address, callbackQueue, listener.block)
        }
        installedListeners.removeAll()
    }

    private func handleDefaultDeviceChanged() {
        callbackQueue.async { [weak self] in
            guard let self else { return }
            self.currentDeviceID = self.resolveDefaultDevice()
            self.refreshTransportType()
            self.refreshPropertyElements()
            self.installVolumeListeners(for: self.currentDeviceID)
            self.notifyCurrentState()
            DispatchQueue.main.async {
                self.onRouteChange?()
                NotificationCenter.default.post(name: .systemAudioRouteDidChange, object: nil)
            }
        }
    }

    private func notifyCurrentState() {
        // Nothing has ever been read: say nothing rather than announce a
        // level. There is no volume to report yet, and every value that could
        // stand in for "unknown" is a real volume to whoever receives it.
        guard let volume = knownVolume() else { return }
        let muted = getMuteState()
        DispatchQueue.main.async {
            self.onVolumeChange?(volume, muted)
            NotificationCenter.default.post(name: .systemVolumeDidChange, object: nil, userInfo: ["value": volume, "muted": muted])
        }
    }

    private func getVolume() -> Float {
        knownVolume() ?? 0
    }

    /// The current level, or nil when no device has ever answered.
    ///
    /// Callers that must produce a number fall back to zero; callers that are
    /// telling somebody else what the volume is should say nothing instead.
    private func knownVolume() -> Float? {
        // One snapshot for the whole read. Re-reading `currentDeviceID` in each
        // helper meant a route change part-way through could read device B and
        // file the answer under device A -- the precise mix-up the per-device
        // memory exists to avoid.
        let deviceID = currentDeviceID

        if let value = readScalarVolume(on: deviceID) ?? readVirtualMainVolume(on: deviceID) {
            volumeMemory.withLock {
                $0.byDevice[deviceID] = value
                $0.mostRecent = value
            }
            return value
        }

        // Every read failed. That is not the same as the volume being zero,
        // and reporting zero pins the slider to the bottom for as long as the
        // device stays unreadable.
        NSLog("⚠️ Unable to fetch volume for \(deviceID); holding the last known level")
        return volumeMemory.withLock { $0.byDevice[deviceID] ?? $0.mostRecent }
    }

    /// The per-element `VolumeScalar` reading, or nil when the device exposes
    /// none that can be read.
    private func readScalarVolume(on deviceID: AudioDeviceID) -> Float? {
        let elements = volumeElements(on: deviceID)

        if elements.isEmpty {
            var volume = Float32(0)
            let status = getData(selector: kAudioDevicePropertyVolumeScalar, on: deviceID, data: &volume)
            return status == noErr ? volume : nil
        }

        var masterVolume: Float?
        var accumulator: Float = 0
        var count: Float = 0

        for element in elements {
            var value = Float32(0)
            let status = getData(selector: kAudioDevicePropertyVolumeScalar, element: element, on: deviceID, data: &value)
            if status == noErr {
                if element == kAudioObjectPropertyElementMain {
                    masterVolume = value
                }
                accumulator += value
                count += 1
            }
        }

        if let masterVolume { return masterVolume }
        return count > 0 ? accumulator / count : nil
    }

    private func readVirtualMainVolume(on deviceID: AudioDeviceID) -> Float? {
        var address = makeAddress(selector: virtualMainVolumeSelector, element: kAudioObjectPropertyElementMain)
        guard propertyExists(deviceID: deviceID, address: &address) else { return nil }

        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private func writeVirtualMainVolume(_ value: Float, on deviceID: AudioDeviceID) -> Bool {
        var address = makeAddress(selector: virtualMainVolumeSelector, element: kAudioObjectPropertyElementMain)
        guard propertyExists(deviceID: deviceID, address: &address) else { return false }

        var volume = Float32(value)
        let size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &volume) == noErr
    }

    private func getMuteState() -> Bool {
        getMuteState(on: currentDeviceID)
    }

    private func getMuteState(on deviceID: AudioDeviceID) -> Bool {
        let elements = muteElements(on: deviceID)

        if elements.isEmpty {
            var mute: UInt32 = 0
            let status = getData(selector: kAudioDevicePropertyMute, on: deviceID, data: &mute)
            if status != noErr {
                return false
            }
            return mute != 0
        }

        var retrieved = false
        var allMuted = true

        for element in elements {
            var value: UInt32 = 0
            let status = getData(selector: kAudioDevicePropertyMute, element: element, on: deviceID, data: &value)
            if status == noErr {
                retrieved = true
                if value == 0 {
                    allMuted = false
                }
            }
        }

        if retrieved {
            return allMuted
        }

        var fallback: UInt32 = 0
        let status = getData(selector: kAudioDevicePropertyMute, data: &fallback)
        if status != noErr {
            return false
        }
        return fallback != 0
    }

    private func refreshPropertyElements() {
        volumeElement = resolveElement(selector: kAudioDevicePropertyVolumeScalar, deviceID: currentDeviceID)
        muteElement = resolveElement(selector: kAudioDevicePropertyMute, deviceID: currentDeviceID)
    }

    private func resolveElement(selector: AudioObjectPropertySelector, deviceID: AudioDeviceID) -> AudioObjectPropertyElement? {
        for element in candidateElements {
            var address = makeAddress(selector: selector, element: element)
            if propertyExists(deviceID: deviceID, address: &address) {
                return element
            }
        }
        return nil
    }

    private func preferredElements(for selector: AudioObjectPropertySelector) -> [AudioObjectPropertyElement] {
        if let cached = cachedElement(for: selector) {
            return [cached] + candidateElements.filter { $0 != cached }
        }
        return candidateElements
    }

    private func cachedElement(for selector: AudioObjectPropertySelector) -> AudioObjectPropertyElement? {
        switch selector {
        case kAudioDevicePropertyVolumeScalar:
            return volumeElement
        case kAudioDevicePropertyMute:
            return muteElement
        default:
            return nil
        }
    }

    private func cache(element: AudioObjectPropertyElement, for selector: AudioObjectPropertySelector) {
        switch selector {
        case kAudioDevicePropertyVolumeScalar:
            volumeElement = element
        case kAudioDevicePropertyMute:
            muteElement = element
        default:
            break
        }
    }

    private func makeAddress(selector: AudioObjectPropertySelector, element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
    }

    private func propertyExists(deviceID: AudioDeviceID, address: inout AudioObjectPropertyAddress) -> Bool {
        withUnsafePointer(to: &address) { pointer in
            AudioObjectHasProperty(deviceID, pointer)
        }
    }

    private func getData<T>(selector: AudioObjectPropertySelector, on deviceID: AudioDeviceID? = nil, data: inout T) -> OSStatus {
        let target = deviceID ?? currentDeviceID
        var lastStatus: OSStatus = kAudioHardwareUnspecifiedError
        for element in preferredElements(for: selector) {
            var address = makeAddress(selector: selector, element: element)
            guard propertyExists(deviceID: target, address: &address) else { continue }
            var size = UInt32(MemoryLayout<T>.size)
            lastStatus = AudioObjectGetPropertyData(target, &address, 0, nil, &size, &data)
            if lastStatus == noErr {
                cache(element: element, for: selector)
                return lastStatus
            }
        }
        return lastStatus
    }

    private func setData<T>(selector: AudioObjectPropertySelector, on deviceID: AudioDeviceID? = nil, data: inout T) -> OSStatus {
        let target = deviceID ?? currentDeviceID
        var lastStatus: OSStatus = kAudioHardwareUnspecifiedError
        for element in preferredElements(for: selector) {
            var address = makeAddress(selector: selector, element: element)
            guard propertyExists(deviceID: target, address: &address) else { continue }
            let size = UInt32(MemoryLayout<T>.size)
            lastStatus = AudioObjectSetPropertyData(target, &address, 0, nil, size, &data)
            if lastStatus == noErr {
                cache(element: element, for: selector)
                return lastStatus
            }
        }
        return lastStatus
    }

    private func getData<T>(selector: AudioObjectPropertySelector, element: AudioObjectPropertyElement, on deviceID: AudioDeviceID? = nil, data: inout T) -> OSStatus {
        let target = deviceID ?? currentDeviceID
        var address = makeAddress(selector: selector, element: element)
        guard propertyExists(deviceID: target, address: &address) else {
            return kAudioHardwareUnknownPropertyError
        }
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(target, &address, 0, nil, &size, &data)
    }

    private func setData<T>(selector: AudioObjectPropertySelector, element: AudioObjectPropertyElement, on deviceID: AudioDeviceID? = nil, data: inout T) -> OSStatus {
        let target = deviceID ?? currentDeviceID
        var address = makeAddress(selector: selector, element: element)
        guard propertyExists(deviceID: target, address: &address) else {
            return kAudioHardwareUnknownPropertyError
        }
        let size = UInt32(MemoryLayout<T>.size)
        return AudioObjectSetPropertyData(target, &address, 0, nil, size, &data)
    }

    private func volumeElements(on deviceID: AudioDeviceID? = nil) -> [AudioObjectPropertyElement] {
        let target = deviceID ?? currentDeviceID
        return candidateElements.filter { element in
            var address = makeAddress(selector: kAudioDevicePropertyVolumeScalar, element: element)
            return propertyExists(deviceID: target, address: &address)
        }
    }

    private func muteElements(on deviceID: AudioDeviceID? = nil) -> [AudioObjectPropertyElement] {
        let target = deviceID ?? currentDeviceID
        return candidateElements.filter { element in
            var address = makeAddress(selector: kAudioDevicePropertyMute, element: element)
            return propertyExists(deviceID: target, address: &address)
        }
    }
}

final class SystemBrightnessController {
    static let shared = SystemBrightnessController()

    var onBrightnessChange: ((Float) -> Void)?

    private let notificationCenter = NotificationCenter.default
    private var observers: [NSObjectProtocol] = []
    private var notificationsInstalled = false
    private var displayID: CGDirectDisplayID = CGMainDisplayID()
    private var brightnessAnimationTimer: Timer?
    private var brightnessAnimationStart: Float = 0
    private var brightnessAnimationTarget: Float = 0
    private var brightnessAnimationStartDate: Date?
    private var currentBrightnessAnimationDuration: TimeInterval = 0.18
    private let brightnessAnimationSteps = 10
    private let minimumBrightnessAnimationDuration: TimeInterval = 0.08
    private let maximumBrightnessAnimationDuration: TimeInterval = 0.3
    private let brightnessAnimationDurationScale: TimeInterval = 1.6
    private var lastEmittedBrightness: Float = 0.5
    private var confirmedBrightness: Float?
    private var pendingAdjustDelta: Float = 0
    private let coreBrightnessClient = CoreBrightnessDisplayClient.shared
    private var pollTimer: Timer?
    private let pollInterval: TimeInterval = 0.15
    /// Set when CoreBrightness notifications are unavailable. The fallback poll
    /// only runs inside the user-initiated window after a key press, the only
    /// time its result is shown; outside it a change is absorbed silently, and
    /// `syncWithSystemBrightnessIfNeeded` re-reads the level before each press.
    private var usesPollingFallback = false
    private let pollChangeThreshold: Float = 0.005

    // MARK: - User-initiated brightness gate
    // When true, brightness changes detected via polling / notifications will
    // trigger the HUD. Auto-resets after `userInitiatedWindow` seconds.
    private var userInitiatedBrightnessChange = false
    private var userInitiatedResetTimer: Timer?
    private let userInitiatedWindow: TimeInterval = 1.5
    private var didLogPollingFallback = false

    // MARK: - Emission throttling
    // Prevent notification storms when the animation timer fires rapidly.
    private var lastEmissionDate: Date = .distantPast
    private let minimumEmissionInterval: TimeInterval = 0.04  // ~25 fps max

    private init() {
        if let systemLevel = readSystemBrightness() {
            lastEmittedBrightness = systemLevel
        }
    }

    func start() {
        // Watch for outside brightness changes only while this app handles the
        // brightness keys. With a DDC app such as BetterDisplay in charge, reading
        // the level back on every change it makes, as it drags its slider, sent
        // the screen to minimum brightness at the top of the slider (#950).
        registerExternalNotifications()
        if coreBrightnessClient.isAvailable {
            NSLog("✅ SystemBrightnessController: CoreBrightnessDisplayClient is available — using notification-driven detection")
        } else {
            NSLog("⚠️ SystemBrightnessController: CoreBrightnessDisplayClient unavailable; will rely on DisplayServices / IODisplay + polling fallback")
        }
        notifyCurrentBrightness()
        // Poll only as a fallback when CoreBrightness notifications are
        // unavailable, and then only after a key press. Auto-brightness (ALS) changes that arrive without a
        // notification are picked up by syncWithSystemBrightnessIfNeeded()
        // before each key-press delta is applied.
        usesPollingFallback = !coreBrightnessClient.isAvailable
    }

    func stop() {
        removeExternalNotifications()
        onBrightnessChange = nil
        usesPollingFallback = false
        brightnessAnimationTimer?.invalidate()
        brightnessAnimationTimer = nil
        pollTimer?.invalidate()
        pollTimer = nil
        userInitiatedResetTimer?.invalidate()
        userInitiatedResetTimer = nil
        userInitiatedBrightnessChange = false
        pendingAdjustDelta = 0
    }

    func adjust(by delta: Float) {
        markUserInitiated()

        // Do not synchronously query CoreBrightness/DisplayServices here. This
        // method is reached from hardware-key handling, and those calls can be
        // slow enough for macOS to disable the event tap. Presses that land
        // before the main-queue block runs are accumulated, then applied on top
        // of a baseline refreshed from the system (auto-brightness may have
        // moved it).
        pendingAdjustDelta += delta
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingAdjustDelta != 0 else { return }
            let delta = self.pendingAdjustDelta
            self.pendingAdjustDelta = 0
            self.syncWithSystemBrightnessIfNeeded()
            let inFlightTarget = self.brightnessAnimationTimer == nil ? nil : self.brightnessAnimationTarget
            guard let base = inFlightTarget ?? self.confirmedBrightness else {
                NSLog("⚠️ Not adjusting brightness: no confirmed level to adjust from")
                return
            }
            let target = max(0, min(1, base + delta))
            self.beginBrightnessAnimation(to: target)
        }
    }

    func setBrightness(_ value: Float) {
        let clamped = max(0, min(1, value))
        markUserInitiated()
        DispatchQueue.main.async { [weak self] in
            self?.beginBrightnessAnimation(to: clamped)
        }
    }

    // MARK: - User-initiated helpers

    /// Marks the current brightness change as user-initiated (key press).
    /// Automatically resets after `userInitiatedWindow` seconds.
    private func markUserInitiated() {
        userInitiatedBrightnessChange = true
        userInitiatedResetTimer?.invalidate()
        userInitiatedResetTimer = Timer.scheduledTimer(withTimeInterval: userInitiatedWindow, repeats: false) { [weak self] _ in
            self?.userInitiatedBrightnessChange = false
            self?.stopPolling()
        }
        if usesPollingFallback {
            startPolling()
        }
    }

    var currentBrightness: Float {
        readSystemBrightness() ?? confirmedBrightness ?? lastEmittedBrightness
    }

    private func readSystemBrightness() -> Float? {
        if let level = coreBrightnessClient.currentBrightness() {
            let clamped = max(0, min(1, level))
            confirmedBrightness = clamped
            return clamped
        }
        if let level = getBrightnessViaDisplayServices() {
            let clamped = max(0, min(1, level))
            confirmedBrightness = clamped
            return clamped
        }
        guard let service = displayService() else { return nil }
        var brightness: Float = 0
        let result = IODisplayGetFloatParameter(service, 0, kIODisplayBrightnessKey as CFString, &brightness)
        IOObjectRelease(service)
        guard result == kIOReturnSuccess else {
            return nil
        }
        let clamped = max(0, min(1, brightness))
        confirmedBrightness = clamped
        return clamped
    }

    private func notifyCurrentBrightness() {
        guard let brightness = readSystemBrightness() ?? confirmedBrightness else { return }
        emitBrightnessChange(value: brightness)
    }

    private func syncWithSystemBrightnessIfNeeded() {
        // Align our internal baseline with the actual system brightness so that
        // subsequent adjustments apply deltas from the true value (important when
        // auto-brightness has changed the level behind our back). If all hardware
        // reads fail, keep the last confirmed baseline rather than falling back to 0.5.
        guard let systemLevel = readSystemBrightness() else { return }
        if abs(systemLevel - lastEmittedBrightness) > 0.001 {
            // Only update the baseline — don't emit to avoid spurious HUD flashes.
            lastEmittedBrightness = systemLevel
        }
    }

    private func beginBrightnessAnimation(to target: Float) {
        brightnessAnimationTimer?.invalidate()

        // Refresh baseline from system in case auto-brightness adjusted it.
        syncWithSystemBrightnessIfNeeded()

        let start = confirmedBrightness ?? lastEmittedBrightness
        if abs(start - target) <= 0.0005 {
            applyBrightness(target)
            emitBrightnessChange(value: target)
            return
        }

        brightnessAnimationStart = start
        brightnessAnimationTarget = target
        brightnessAnimationStartDate = Date()
        currentBrightnessAnimationDuration = animationDuration(forDelta: abs(target - start))

        let interval = currentBrightnessAnimationDuration / Double(brightnessAnimationSteps)
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            guard let startDate = self.brightnessAnimationStartDate else {
                timer.invalidate()
                self.brightnessAnimationTimer = nil
                return
            }
            let elapsed = Date().timeIntervalSince(startDate)
            let progress = min(elapsed / self.currentBrightnessAnimationDuration, 1)
            let eased = self.ease(progress)
            let value = self.brightnessAnimationStart + (self.brightnessAnimationTarget - self.brightnessAnimationStart) * Float(eased)
            self.applyBrightness(value)
            if progress >= 1 {
                // Final value — force-emit to guarantee the UI reaches the target.
                self.emitBrightnessChange(value: value, force: true)
                timer.invalidate()
                self.brightnessAnimationTimer = nil
            } else {
                // Intermediate step — throttled emission.
                self.emitBrightnessChange(value: value)
            }
        }
        brightnessAnimationTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        timer.fire()
    }

    private func animationDuration(forDelta delta: Float) -> TimeInterval {
        let scaled = minimumBrightnessAnimationDuration + TimeInterval(delta) * brightnessAnimationDurationScale
        return min(maximumBrightnessAnimationDuration, max(minimumBrightnessAnimationDuration, scaled))
    }

    private func applyBrightness(_ value: Float) {
        let clamped = max(0, min(1, value))
        if coreBrightnessClient.setBrightness(clamped) {
            confirmedBrightness = clamped
            return
        }
        if setBrightnessViaDisplayServices(clamped) {
            confirmedBrightness = clamped
            return
        }
        guard let service = displayService() else { return }
        let status = IODisplaySetFloatParameter(service, 0, kIODisplayBrightnessKey as CFString, clamped)
        IOObjectRelease(service)
        if status == kIOReturnSuccess {
            confirmedBrightness = clamped
        } else {
            NSLog("⚠️ Failed to set brightness via IODisplay: \(status)")
        }
    }

    private func emitBrightnessChange(value: Float, force: Bool = false) {
        let clamped = max(0, min(1, value))
        lastEmittedBrightness = clamped

        // Throttle rapid emissions to avoid notification storms when the
        // animation timer fires ~10 times per step during key-spam.
        if !force {
            let now = Date()
            guard now.timeIntervalSince(lastEmissionDate) >= minimumEmissionInterval else { return }
            lastEmissionDate = now
        }

        let dispatchBlock = { [weak self] in
            guard let self else { return }
            self.onBrightnessChange?(clamped)
            self.notificationCenter.post(name: .systemBrightnessDidChange, object: nil, userInfo: ["value": clamped])
        }
        if Thread.isMainThread {
            dispatchBlock()
        } else {
            DispatchQueue.main.async(execute: dispatchBlock)
        }
    }

    private func ease(_ t: Double) -> Double {
        let clamped = min(max(t, 0), 1)
        return 1 - pow(1 - clamped, 3)
    }

    private func displayService() -> io_service_t? {
        var iterator = io_iterator_t()
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IODisplayConnect"), &iterator) == KERN_SUCCESS else {
            return nil
        }
        let service = IOIteratorNext(iterator)
        IOObjectRelease(iterator)
        return service
    }

    private func setBrightnessViaDisplayServices(_ value: Float) -> Bool {
        guard let status = DisplayServicesDynamic.shared.setBrightness(displayID: displayID, value: value) else {
            return false
        }
        if status == kIOReturnSuccess {
            return true
        }
        // Attempt to refresh display ID in case the main display changed
        displayID = CGMainDisplayID()
        guard let retry = DisplayServicesDynamic.shared.setBrightness(displayID: displayID, value: value) else {
            NSLog("⚠️ DisplayServicesSetBrightness unavailable after display refresh")
            return false
        }
        if retry != kIOReturnSuccess {
            NSLog("⚠️ DisplayServicesSetBrightness failed: \(retry)")
            return false
        }
        return true
    }

    private func getBrightnessViaDisplayServices() -> Float? {
        guard let result = DisplayServicesDynamic.shared.getBrightness(displayID: displayID) else {
            return nil
        }
        if result.status == kIOReturnSuccess {
            return result.value
        }
        displayID = CGMainDisplayID()
        guard let retry = DisplayServicesDynamic.shared.getBrightness(displayID: displayID) else {
            NSLog("⚠️ DisplayServicesGetBrightness unavailable after display refresh")
            return nil
        }
        if retry.status == kIOReturnSuccess {
            return retry.value
        }
        NSLog("⚠️ DisplayServicesGetBrightness failed: \(retry.status)")
        return nil
    }

    private func registerExternalNotifications() {
        guard !notificationsInstalled else { return }
        let names = [
            Notification.Name("com.apple.BezelEngine.BrightnessChanged"),
            Notification.Name("com.apple.BezelServices.BrightnessChanged"),
            Notification.Name("com.apple.controlcenter.display.brightness"),
            Notification.Name("com.apple.CoreBrightness.DisplayBrightnessChanged")
        ]
        observers = names.map { name in
            DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                guard let self else { return }
                // Always keep our baseline in sync with the actual system brightness
                // so that subsequent key-press deltas are accurate, but only fire the
                // HUD callback when the change was user-initiated (key press).
                guard let system = self.readSystemBrightness() else { return }
                if self.userInitiatedBrightnessChange {
                    self.emitBrightnessChange(value: system)
                } else {
                    // Silently absorb auto-brightness change — update baseline only.
                    self.lastEmittedBrightness = system
                }
            }
        }
        notificationsInstalled = true
    }

    private func removeExternalNotifications() {
        guard notificationsInstalled else { return }
        observers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        observers.removeAll()
        notificationsInstalled = false
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func startPolling() {
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            guard let self else { return }
            // Skip polling while an animation is actively running — the
            // animation timer already handles emission during key presses.
            guard self.brightnessAnimationTimer == nil else { return }
            guard let system = self.readSystemBrightness() else { return }
            guard abs(system - self.lastEmittedBrightness) > self.pollChangeThreshold else { return }

            if self.userInitiatedBrightnessChange {
                // User recently pressed a brightness key — show the HUD.
                if !self.didLogPollingFallback {
                    NSLog("ℹ️ SystemBrightnessController: Brightness change detected via polling fallback (value: %.3f)", system)
                    self.didLogPollingFallback = true
                }
                self.emitBrightnessChange(value: system)
            } else {
                // Auto-brightness or external change — absorb silently.
                self.lastEmittedBrightness = system
            }
        }
    }

    deinit {
        brightnessAnimationTimer?.invalidate()
        pollTimer?.invalidate()
        userInitiatedResetTimer?.invalidate()
        observers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
    }
}
