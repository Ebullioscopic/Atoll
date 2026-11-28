/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Originally from boring.notch project
 * Modified and adapted for Atoll (DynamicIsland)
 * See NOTICE for details.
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
import AppKit
import CoreGraphics
#if canImport(ApplicationServices)
import ApplicationServices
#endif

private let NX_SYSDEFINED_EVENT_TYPE: UInt32 = 14
private let NX_KEYTYPE_SOUND_UP: Int32 = 0
private let NX_KEYTYPE_SOUND_DOWN: Int32 = 1
private let NX_KEYTYPE_BRIGHTNESS_UP: Int32 = 2
private let NX_KEYTYPE_BRIGHTNESS_DOWN: Int32 = 3
private let NX_KEYTYPE_MUTE: Int32 = 7
// Dedicated keyboard backlight keys. Recent Mac keyboards have none, but
// remappers such as Karabiner-Elements send these for "illumination up/down".
private let NX_KEYTYPE_ILLUMINATION_UP: Int32 = 21
private let NX_KEYTYPE_ILLUMINATION_DOWN: Int32 = 22
private let NX_KEYTYPE_PLAY: Int32 = 16
private let NX_KEYTYPE_NEXT: Int32 = 17
private let NX_KEYTYPE_PREVIOUS: Int32 = 18
// What Apple keyboards actually send from F9 and F7: a tap is next or
// previous track, holding the key scans. NEXT and PREVIOUS come from
// third-party keyboards.
private let NX_KEYTYPE_FAST: Int32 = 19
private let NX_KEYTYPE_REWIND: Int32 = 20

extension Notification.Name {
    /// Posted when the media key tap comes up or goes away, so settings can
    /// tell the user why their volume and brightness keys are behaving natively.
    static let mediaKeyInterceptionAvailabilityDidChange = Notification.Name(
        "MediaKeyInterceptionAvailabilityDidChange"
    )
}

enum MediaKeyDirection {
    case up
    case down
}

enum MediaKeyStep {
    case standard
    case fine
}

struct MediaKeyConfiguration {
    var interceptVolume: Bool
    var interceptBrightness: Bool
    /// Keyboard backlight: ⌘ + brightness keys, and the dedicated
    /// illumination keys.
    var interceptCommandModifiedBrightness: Bool

    static let disabled = MediaKeyConfiguration(
        interceptVolume: false,
        interceptBrightness: false,
        interceptCommandModifiedBrightness: false
    )
}

/// How hard to keep trying to install the media key event tap.
///
/// Accessibility is usually granted within a few seconds of the prompt, so the
/// first attempts are quick; after that the poll would just be burning wakeups,
/// and past an hour the user is not coming back to the prompt this session.
enum MediaKeyTapRetryPolicy {
    static let fastInterval: TimeInterval = 2
    static let slowInterval: TimeInterval = 15
    /// Attempts at `fastInterval` before backing off — the first minute.
    static let fastAttemptLimit = 30
    static let giveUpAfter: TimeInterval = 3600

    enum Step: Equatable {
        /// Try again on the current schedule.
        case retry
        /// Try again now, but reschedule the timer at `slowInterval` first.
        case backOff
        /// Stop polling.
        case giveUp
    }

    static func step(attempt: Int, elapsed: TimeInterval) -> Step {
        if elapsed >= giveUpAfter {
            return .giveUp
        }
        return attempt == fastAttemptLimit ? .backOff : .retry
    }
}

/// A playback key from the keyboard's media row.
enum MediaKeyPlaybackCommand: Equatable {
    case playPause
    case nextTrack
    case previousTrack
}

/// Decides what happens to each playback key while an app is pinned.
///
/// A key-up, and the repeats of a held key, follow their key-down: swallowed
/// if it was, passed on if it was not. So macOS never sees half a press, even
/// when the pin or the app's state changes while the key is down.
struct PinnedPlaybackKeyRouter {
    enum Decision: Equatable {
        case passThrough
        case swallow
        case dispatch(MediaKeyPlaybackCommand)
    }

    /// Keys whose key-down was swallowed and whose key-up has not arrived.
    private(set) var swallowedKeys: Set<Int32> = []

    static func command(forKeyCode keyCode: Int32) -> MediaKeyPlaybackCommand? {
        switch keyCode {
        case NX_KEYTYPE_PLAY: return .playPause
        case NX_KEYTYPE_NEXT, NX_KEYTYPE_FAST: return .nextTrack
        case NX_KEYTYPE_PREVIOUS, NX_KEYTYPE_REWIND: return .previousTrack
        default: return nil
        }
    }

    /// - Parameter targetAcceptsKeys: asked only for a fresh key-down, and
    ///   only while something is pinned.
    mutating func route(
        keyCode: Int32,
        isKeyDown: Bool,
        isRepeat: Bool,
        isPinned: Bool,
        targetAcceptsKeys: () -> Bool
    ) -> Decision {
        guard let command = Self.command(forKeyCode: keyCode) else { return .passThrough }

        guard isKeyDown else {
            return swallowedKeys.remove(keyCode) != nil ? .swallow : .passThrough
        }
        // Holding the key: the press already went where it was going. Scanning
        // through the track is not supported while pinned.
        if isRepeat {
            return swallowedKeys.contains(keyCode) ? .swallow : .passThrough
        }
        guard isPinned, targetAcceptsKeys() else {
            swallowedKeys.remove(keyCode)
            return .passThrough
        }
        swallowedKeys.insert(keyCode)
        return .dispatch(command)
    }
}

/// Takes the playback keys while an app is pinned.
protocol MediaKeyPlaybackHandler: AnyObject {
    /// Whether the pinned app can take a command right now. Asked inside the
    /// event tap callback, on the main thread, so it must only read state
    /// already at hand -- no IPC, no network, no AppleScript.
    var acceptsPlaybackKeys: Bool { get }
    /// Called on the main thread, after the tap callback has returned.
    func handlePlaybackKey(_ command: MediaKeyPlaybackCommand)
}

protocol MediaKeyInterceptorDelegate: AnyObject {
    func mediaKeyInterceptor(
        _ interceptor: MediaKeyInterceptor,
        didReceiveVolumeCommand direction: MediaKeyDirection,
        step: MediaKeyStep,
        isRepeat: Bool,
        modifiers: NSEvent.ModifierFlags
    )
    func mediaKeyInterceptor(
        _ interceptor: MediaKeyInterceptor,
        didReceiveBrightnessCommand direction: MediaKeyDirection,
        step: MediaKeyStep,
        isRepeat: Bool,
        modifiers: NSEvent.ModifierFlags
    )
    func mediaKeyInterceptor(
        _ interceptor: MediaKeyInterceptor,
        didReceiveKeyboardBacklightCommand direction: MediaKeyDirection,
        step: MediaKeyStep,
        isRepeat: Bool
    )
    func mediaKeyInterceptorDidToggleMute(_ interceptor: MediaKeyInterceptor)
}

final class MediaKeyInterceptor {
    static let shared = MediaKeyInterceptor()

    weak var delegate: MediaKeyInterceptorDelegate?
    /// The HUDs' keys: volume, brightness, keyboard backlight. Owned by
    /// `SystemChangesObserver`, between `start()` and `stop()`.
    var configuration: MediaKeyConfiguration = .disabled {
        didSet {
            updateTapState()
        }
    }

    /// Who gets play/pause, next and previous. Set only while an app is
    /// pinned; nil leaves those keys to macOS, untouched.
    ///
    /// Independent of the HUDs: a pin keeps the tap alive with every HUD off,
    /// and `stop()` from the HUD side does not take the pin's keys with it.
    weak var playbackHandler: MediaKeyPlaybackHandler? {
        didSet {
            guard playbackHandler !== oldValue else { return }
            if playbackHandler != nil {
                ensureTap()
            } else {
                // The router keeps any key still down, so its key-up is
                // swallowed like its key-down while the tap stays up.
                releaseTapIfUnused()
            }
        }
    }
    private var playbackRouter = PinnedPlaybackKeyRouter()
    /// Between `start()` and `stop()`: the HUDs want the tap.
    private var hudWantsTap = false

    /// False while the event tap could not be created — almost always because
    /// Accessibility has not been granted yet. The media keys then reach macOS
    /// untouched, so the native HUD draws over this app's, and brightness gets
    /// no HUD at all (it is only detected when this app drives the change).
    private(set) var isInterceptionAvailable = false {
        didSet {
            guard isInterceptionAvailable != oldValue else { return }
            NotificationCenter.default.post(
                name: .mediaKeyInterceptionAvailabilityDidChange,
                object: nil
            )
        }
    }

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var isTapEnabled = false
    private var retryTimer: Timer?
    private var retryStartDate: Date?
    private var retryAttempts = 0
#if canImport(ApplicationServices)
    private var didRequestAccessibilityPrompt = false
#endif
    private let systemDefinedEventType = CGEventType(rawValue: NX_SYSDEFINED_EVENT_TYPE)
    private let eventTapLocations: [CGEventTapLocation] = [.cghidEventTap, .cgSessionEventTap]

    /// Whether any HUD key is taken, and so whether the native OSD has to be
    /// kept suppressed. A pin alone never touches the OSD.
    private var interceptsHUDKeys: Bool {
        configuration.interceptVolume
            || configuration.interceptBrightness
            || configuration.interceptCommandModifiedBrightness
    }

    private var shouldEnableTap: Bool {
        interceptsHUDKeys || playbackHandler != nil
    }

    private init() {}

    /// Installs the media key tap, and keeps trying if it cannot be installed yet.
    ///
    /// `CGEvent.tapCreate` fails outright until Accessibility is granted, and
    /// granting it does not relaunch the app — so a single attempt at startup
    /// leaves interception off for the rest of the session. The only way back
    /// was to toggle a HUD style in Settings and toggle it again, which
    /// restarts the observer and so retries the tap by accident (#601).
    @discardableResult
    func start() -> Bool {
        hudWantsTap = true
        return ensureTap()
    }

    @discardableResult
    private func ensureTap() -> Bool {
        guard eventTap == nil else {
            updateTapState()
            return true
        }

#if canImport(ApplicationServices)
        requestAccessibilityPermissionIfNeeded()
#endif

        if installTap() {
            return true
        }
        scheduleTapRetry()
        return false
    }

    @discardableResult
    private func installTap() -> Bool {
        guard eventTap == nil else { return true }

        guard let systemDefinedType = systemDefinedEventType else {
            NSLog("❌ Unable to resolve system-defined event type")
            return false
        }
        let mask = CGEventMask(1) << systemDefinedType.rawValue
        let callback: CGEventTapCallBack = { _, type, cgEvent, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(cgEvent) }
            let interceptor = Unmanaged<MediaKeyInterceptor>.fromOpaque(userInfo).takeUnretainedValue()
            return interceptor.handleEvent(cgEvent: cgEvent, type: type)
        }

        var createdTap: CFMachPort?
        for location in eventTapLocations {
            if let tap = CGEvent.tapCreate(
                tap: location,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: callback,
                userInfo: UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
            ) {
                createdTap = tap
                break
            }
        }

        guard let tap = createdTap else {
#if canImport(ApplicationServices)
            if !AXIsProcessTrusted() {
                NSLog("⚠️ Accessibility permission missing; grant access in System Settings › Privacy & Security › Accessibility")
            }
#endif
            NSLog("❌ Failed to create media key event tap")
            isInterceptionAvailable = false
            return false
        }

        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        if let source = runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
        isTapEnabled = true
        cancelTapRetry()
        isInterceptionAvailable = true
        NSLog("✅ Media key event tap installed (HID)")
        return true
    }

    /// Polls for the tap becoming creatable. Accessibility is granted in System
    /// Settings while the app is already running and tccd publishes no
    /// notification for it, so polling is the only signal available.
    /// `MediaKeyTapRetryPolicy` decides how often, and when to stop.
    private func scheduleTapRetry() {
        guard retryTimer == nil else { return }
        retryStartDate = Date()
        retryAttempts = 0
        NSLog("ℹ️ Media key interception unavailable; retrying until Accessibility is granted")
        installRetryTimer(interval: MediaKeyTapRetryPolicy.fastInterval)
    }

    private func installRetryTimer(interval: TimeInterval) {
        retryTimer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            self.performTapRetry()
        }
        retryTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func performTapRetry() {
        guard eventTap == nil else {
            cancelTapRetry()
            return
        }

        retryAttempts += 1
        let elapsed = retryStartDate.map { Date().timeIntervalSince($0) } ?? 0

        switch MediaKeyTapRetryPolicy.step(attempt: retryAttempts, elapsed: elapsed) {
        case .giveUp:
            NSLog("⚠️ Giving up on media key interception; grant Accessibility and reopen Atoll")
            cancelTapRetry()
            return
        case .backOff:
            installRetryTimer(interval: MediaKeyTapRetryPolicy.slowInterval)
        case .retry:
            break
        }

        // Cheap gate: tapCreate cannot succeed without Accessibility, and asking
        // tccd costs far less than a tap creation that is going to fail.
#if canImport(ApplicationServices)
        guard AXIsProcessTrusted() else { return }
#endif
        guard installTap() else { return }

        updateTapState()
        // This tap missed every key until now, and the native HUD has been
        // drawing in its place — take the HUD back immediately.
        if interceptsHUDKeys {
            SystemOSDManager.suppressNativeOSDNow()
        }
    }

    private func cancelTapRetry() {
        retryTimer?.invalidate()
        retryTimer = nil
        retryStartDate = nil
        retryAttempts = 0
    }

    /// The HUDs are done with the tap. Their keys go back to macOS; a pin, if
    /// there is one, keeps the tap for its own keys.
    func stop() {
        hudWantsTap = false
        configuration = .disabled
        releaseTapIfUnused()
    }

    private func releaseTapIfUnused() {
        guard !hudWantsTap, playbackHandler == nil else {
            updateTapState()
            return
        }
        tearDownTap()
    }

    private func tearDownTap() {
        cancelTapRetry()
        isInterceptionAvailable = false
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        isTapEnabled = false
        playbackRouter = PinnedPlaybackKeyRouter()
    }

    private func updateTapState() {
        guard let tap = eventTap else { return }
        let shouldEnable = shouldEnableTap
        if shouldEnable != isTapEnabled {
            CGEvent.tapEnable(tap: tap, enable: shouldEnable)
            isTapEnabled = shouldEnable
        }
    }

    private func handleEvent(cgEvent: CGEvent, type: CGEventType) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if shouldEnableTap, let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
                isTapEnabled = true
                if interceptsHUDKeys {
                    SystemOSDManager.suppressNativeOSDNow()
                }
                NSLog(
                    "Media key event tap was disabled by %@; re-enabled",
                    type == .tapDisabledByTimeout ? "timeout" : "user input"
                )
            }
            return Unmanaged.passUnretained(cgEvent)
        }

        guard let systemDefinedType = systemDefinedEventType,
              type == systemDefinedType,
              let nsEvent = NSEvent(cgEvent: cgEvent),
              nsEvent.subtype.rawValue == 8 else {
            return Unmanaged.passUnretained(cgEvent)
        }

        let data1 = nsEvent.data1
        let keyCode = (data1 & 0xFFFF0000) >> 16
        let keyFlags = data1 & 0x0000FFFF
        let keyState = ((keyFlags & 0xFF00) >> 8) == 0xA // 0xA = keyDown, 0xB = keyUp
        let isRepeat = (keyFlags & 0x0001) == 1
        let step = step(for: nsEvent)
        let modifiers = nsEvent.modifierFlags

        if PinnedPlaybackKeyRouter.command(forKeyCode: Int32(keyCode)) != nil {
            return routePlaybackKey(Int32(keyCode), isKeyDown: keyState, isRepeat: isRepeat, cgEvent: cgEvent)
        }

        guard keyState else {
            // Swallow key-up events only when intercepting, otherwise let them pass through
            if shouldHandle(keyCode: Int32(keyCode), modifiers: modifiers) {
                return nil
            }
            return Unmanaged.passUnretained(cgEvent)
        }

        switch Int32(keyCode) {
        case NX_KEYTYPE_SOUND_UP:
            guard configuration.interceptVolume else { return Unmanaged.passUnretained(cgEvent) }
            dispatchVolumeCommand(.up, step: step, isRepeat: isRepeat, modifiers: modifiers)
            return nil
        case NX_KEYTYPE_SOUND_DOWN:
            guard configuration.interceptVolume else { return Unmanaged.passUnretained(cgEvent) }
            dispatchVolumeCommand(.down, step: step, isRepeat: isRepeat, modifiers: modifiers)
            return nil
        case NX_KEYTYPE_MUTE:
            guard configuration.interceptVolume else { return Unmanaged.passUnretained(cgEvent) }
            dispatchMuteCommand()
            return nil
        case NX_KEYTYPE_BRIGHTNESS_UP:
            guard shouldHandleBrightness(modifiers: modifiers) else { return Unmanaged.passUnretained(cgEvent) }
            dispatchBrightnessCommand(.up, step: step, isRepeat: isRepeat, modifiers: modifiers)
            return nil
        case NX_KEYTYPE_BRIGHTNESS_DOWN:
            guard shouldHandleBrightness(modifiers: modifiers) else { return Unmanaged.passUnretained(cgEvent) }
            dispatchBrightnessCommand(.down, step: step, isRepeat: isRepeat, modifiers: modifiers)
            return nil
        case NX_KEYTYPE_ILLUMINATION_UP:
            guard configuration.interceptCommandModifiedBrightness else { return Unmanaged.passUnretained(cgEvent) }
            dispatchKeyboardBacklightCommand(.up, step: step, isRepeat: isRepeat)
            return nil
        case NX_KEYTYPE_ILLUMINATION_DOWN:
            guard configuration.interceptCommandModifiedBrightness else { return Unmanaged.passUnretained(cgEvent) }
            dispatchKeyboardBacklightCommand(.down, step: step, isRepeat: isRepeat)
            return nil
        default:
            return Unmanaged.passUnretained(cgEvent)
        }
    }

    private func routePlaybackKey(
        _ keyCode: Int32,
        isKeyDown: Bool,
        isRepeat: Bool,
        cgEvent: CGEvent
    ) -> Unmanaged<CGEvent>? {
        let handler = playbackHandler
        let decision = playbackRouter.route(
            keyCode: keyCode,
            isKeyDown: isKeyDown,
            isRepeat: isRepeat,
            isPinned: handler != nil,
            targetAcceptsKeys: { handler?.acceptsPlaybackKeys ?? false }
        )
        switch decision {
        case .passThrough:
            return Unmanaged.passUnretained(cgEvent)
        case .swallow:
            return nil
        case .dispatch(let command):
            // The command itself is AppleScript or HTTP: never in the callback.
            DispatchQueue.main.async { [weak handler] in
                handler?.handlePlaybackKey(command)
            }
            return nil
        }
    }

    /// Keep all potentially blocking CoreAudio/CoreBrightness work outside the
    /// event-tap callback. A tap callback must return promptly or macOS disables
    /// it and the next media key falls through to the native OSD.
    private func dispatchVolumeCommand(
        _ direction: MediaKeyDirection,
        step: MediaKeyStep,
        isRepeat: Bool,
        modifiers: NSEvent.ModifierFlags
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.mediaKeyInterceptor(
                self,
                didReceiveVolumeCommand: direction,
                step: step,
                isRepeat: isRepeat,
                modifiers: modifiers
            )
        }
    }

    private func dispatchBrightnessCommand(
        _ direction: MediaKeyDirection,
        step: MediaKeyStep,
        isRepeat: Bool,
        modifiers: NSEvent.ModifierFlags
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.mediaKeyInterceptor(
                self,
                didReceiveBrightnessCommand: direction,
                step: step,
                isRepeat: isRepeat,
                modifiers: modifiers
            )
        }
    }

    private func dispatchKeyboardBacklightCommand(
        _ direction: MediaKeyDirection,
        step: MediaKeyStep,
        isRepeat: Bool
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.mediaKeyInterceptor(
                self,
                didReceiveKeyboardBacklightCommand: direction,
                step: step,
                isRepeat: isRepeat
            )
        }
    }

    private func dispatchMuteCommand() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.mediaKeyInterceptorDidToggleMute(self)
        }
    }

    private func shouldHandle(keyCode: Int32, modifiers: NSEvent.ModifierFlags) -> Bool {
        switch keyCode {
        case NX_KEYTYPE_SOUND_UP, NX_KEYTYPE_SOUND_DOWN, NX_KEYTYPE_MUTE:
            return configuration.interceptVolume
        case NX_KEYTYPE_BRIGHTNESS_UP, NX_KEYTYPE_BRIGHTNESS_DOWN:
            return configuration.interceptBrightness || (configuration.interceptCommandModifiedBrightness && modifiers.contains(.command))
        case NX_KEYTYPE_ILLUMINATION_UP, NX_KEYTYPE_ILLUMINATION_DOWN:
            return configuration.interceptCommandModifiedBrightness
        default:
            return false
        }
    }

    private func shouldHandleBrightness(modifiers: NSEvent.ModifierFlags) -> Bool {
        if configuration.interceptBrightness {
            return true
        }
        return configuration.interceptCommandModifiedBrightness && modifiers.contains(.command)
    }

    private func step(for event: NSEvent) -> MediaKeyStep {
        let modifiers = event.modifierFlags
        if modifiers.contains(.option) && modifiers.contains(.shift) {
            return .fine
        }
        return .standard
    }
}

#if canImport(ApplicationServices)
extension MediaKeyInterceptor {
    private func requestAccessibilityPermissionIfNeeded() {
        guard !didRequestAccessibilityPrompt else { return }
        didRequestAccessibilityPrompt = true
        AccessibilityPermissionStore.requestAutomaticPromptIfNeeded()
    }
}
#endif
