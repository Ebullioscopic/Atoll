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

import AppKit
import Combine
import Foundation

/// Media Remote stream filtered to one application. When another app owns Now
/// Playing, state idles so stale metadata from the selected player is not shown.
class FilteredNowPlayingController: ObservableObject, MediaControllerProtocol {
    private enum PlaybackAction {
        case command(Int)
        case seek(Double)
    }


    func updatePlaybackInfo() async {}

    @Published private(set) var playbackState: PlaybackState

    var playbackStatePublisher: AnyPublisher<PlaybackState, Never> {
        $playbackState.eraseToAnyPublisher()
    }

    var isWorking: Bool {
        process != nil && process?.isRunning == true
    }

    private let mediaRemoteBundle: CFBundle
    private let MRMediaRemoteSendCommandFunction: @convention(c) (Int, AnyObject?) -> Void
    private let MRMediaRemoteSetElapsedTimeFunction: @convention(c) (Double) -> Void
    private let MRMediaRemoteSetShuffleModeFunction: @convention(c) (Int) -> Void
    private let MRMediaRemoteSetRepeatModeFunction: @convention(c) (Int) -> Void

    private var process: Process?
    private var pipeHandler: JSONLinesPipeHandler?
    private var streamTask: Task<Void, Never>?
    private let targetBundleIdentifier: String
    private let controllerName: String

    /// True only after a stream line explicitly identified the selected app as the now playing source.
    private var targetSessionActive = false
    /// Diff lines omit the source. Remember when they belong to another app so
    /// they cannot overwrite a preserved target snapshot.
    private var competingSessionActive = false
    private var competingSessionSource: String?
    private var deferredPlaybackActions: [PlaybackAction] = []

    /// Reused across every stream update to avoid re-allocating a formatter
    /// on each (1+/second) now playing payload.
    private static let iso8601Formatter = ISO8601DateFormatter()

    init?(bundleIdentifier: String, controllerName: String) {
        self.targetBundleIdentifier = bundleIdentifier
        self.controllerName = controllerName
        self.playbackState = Self.makeIdlePlaybackState(bundleIdentifier: bundleIdentifier)

        guard
            let bundle = CFBundleCreate(
                kCFAllocatorDefault,
                NSURL(fileURLWithPath: "/System/Library/PrivateFrameworks/MediaRemote.framework")),
            let MRMediaRemoteSendCommandPointer = CFBundleGetFunctionPointerForName(
                bundle, "MRMediaRemoteSendCommand" as CFString),
            let MRMediaRemoteSetElapsedTimePointer = CFBundleGetFunctionPointerForName(
                bundle, "MRMediaRemoteSetElapsedTime" as CFString),
            let MRMediaRemoteSetShuffleModePointer = CFBundleGetFunctionPointerForName(
                bundle, "MRMediaRemoteSetShuffleMode" as CFString),
            let MRMediaRemoteSetRepeatModePointer = CFBundleGetFunctionPointerForName(
                bundle, "MRMediaRemoteSetRepeatMode" as CFString)
        else { return nil }

        self.mediaRemoteBundle = bundle
        MRMediaRemoteSendCommandFunction = unsafeBitCast(
            MRMediaRemoteSendCommandPointer, to: (@convention(c) (Int, AnyObject?) -> Void).self)
        MRMediaRemoteSetElapsedTimeFunction = unsafeBitCast(
            MRMediaRemoteSetElapsedTimePointer, to: (@convention(c) (Double) -> Void).self)
        MRMediaRemoteSetShuffleModeFunction = unsafeBitCast(
            MRMediaRemoteSetShuffleModePointer, to: (@convention(c) (Int) -> Void).self)
        MRMediaRemoteSetRepeatModeFunction = unsafeBitCast(
            MRMediaRemoteSetRepeatModePointer, to: (@convention(c) (Int) -> Void).self)

        Task { await setupNowPlayingObserver() }
    }

    deinit {
        streamTask?.cancel()

        if let pipeHandler = self.pipeHandler {
            Task { await pipeHandler.close() }
        }

        if let process = self.process {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
        }

        self.process = nil
        self.pipeHandler = nil
    }

    var requiresActiveMediaSessionForCommands: Bool { false }

    @MainActor
    var canSendPlaybackCommand: Bool {
        !requiresActiveMediaSessionForCommands || (targetSessionActive && !competingSessionActive)
    }

    @MainActor
    private func performPlaybackAction(_ action: PlaybackAction) {
        guard canSendPlaybackCommand else {
            // A preserved snapshot means we are in a handoff, rather than
            // starting up or waiting for the selected player to open.
            guard targetSessionActive, competingSessionActive else { return }
            if case .seek = action, case .seek? = deferredPlaybackActions.last {
                deferredPlaybackActions.removeLast()
            }
            deferredPlaybackActions.append(action)
            return
        }

        switch action {
        case .command(let command):
            MRMediaRemoteSendCommandFunction(command, nil)
        case .seek(let position):
            MRMediaRemoteSetElapsedTimeFunction(position)
        }
    }

    @MainActor
    func setPlaying(_ isPlaying: Bool) {
        performPlaybackAction(.command(isPlaying ? 0 : 1))
    }

    func play() async {
        await setPlaying(true)
    }

    func pause() async {
        await setPlaying(false)
    }

    func togglePlay() async {
        await performPlaybackAction(.command(2))
    }

    func nextTrack() async {
        await performPlaybackAction(.command(4))
    }

    func previousTrack() async {
        await performPlaybackAction(.command(5))
    }

    func seek(to time: Double) async {
        await performPlaybackAction(.seek(time))
    }

    func isActive() -> Bool {
        RunningApplicationsCache.shared.isRunning(targetBundleIdentifier)
    }

    @MainActor
    fileprivate func publishCurrentPlaybackState() {
        let currentState = playbackState
        playbackState = currentState
    }

    // MARK: - Favouriting

    // Declared here rather than left to the protocol's defaults so subclasses
    // can override them: the conformance is on this class, so a witness picked
    // from an extension would be the one used no matter what a subclass says.

    @MainActor
    var canEverFavorite: Bool { false }

    @MainActor
    var supportsFavoriting: Bool { false }

    @MainActor
    var favoritingIsReadOnly: Bool { false }

    func isCurrentTrackFavorited() async -> Bool? { nil }

    @discardableResult
    func setCurrentTrackFavorited(_ favorited: Bool) async -> Bool { false }

    func toggleShuffle() async {
        await MainActor.run {
            MRMediaRemoteSetShuffleModeFunction(playbackState.isShuffled ? 1 : 3)
            playbackState.isShuffled.toggle()
        }
    }

    /// Openings for a subclass whose app reports shuffle and repeat somewhere
    /// other than the Media Remote stream. `playbackState` is settable only in
    /// this file, so a subclass cannot reach it directly.

    func applyShuffleState(_ isShuffled: Bool) {
        guard playbackState.isShuffled != isShuffled else { return }
        playbackState.isShuffled = isShuffled
    }

    func applyRepeatMode(_ mode: RepeatMode) {
        guard playbackState.repeatMode != mode else { return }
        playbackState.repeatMode = mode
    }

    func toggleRepeat() async {
        await MainActor.run {
            let newRepeatMode = (playbackState.repeatMode == .off) ? 3 : (playbackState.repeatMode.rawValue - 1)
            playbackState.repeatMode = RepeatMode(rawValue: newRepeatMode) ?? .off
            MRMediaRemoteSetRepeatModeFunction(newRepeatMode)
        }
    }

    private func setupNowPlayingObserver() async {
        let process = Process()
        guard
            let scriptURL = Bundle.main.url(forResource: "mediaremote-adapter", withExtension: "pl"),
            let frameworkPath =
                Bundle.main.resourceURL?
                    .appendingPathComponent("MediaRemoteAdapter.framework")
                    .path
        else {
            assertionFailure("Could not find mediaremote-adapter.pl script or framework path")
            return
        }

        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = [scriptURL.path, frameworkPath, "stream"]

        let pipeHandler = JSONLinesPipeHandler()
        process.standardOutput = await pipeHandler.getPipe()

        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        let logName = controllerName
        stderrPipe.fileHandleForReading.readUntilEOF { data in
            guard let message = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !message.isEmpty
            else { return }
            print("\(logName) [stderr]: \(message)")
        }

        self.process = process
        self.pipeHandler = pipeHandler

        do {
            try process.run()
            streamTask = Task { [weak self] in
                await pipeHandler.readJSONLines(as: NowPlayingUpdate.self) { [weak self] update in
                    await self?.handleAdapterUpdate(update)
                }
            }
        } catch {
            assertionFailure("Failed to launch mediaremote-adapter.pl: \(error)")
        }
    }

    private static func makeIdlePlaybackState(bundleIdentifier: String) -> PlaybackState {
        var state = PlaybackState(bundleIdentifier: bundleIdentifier)
        state.title = "Unknown"
        state.artist = "Unknown"
        state.album = ""
        state.isPlaying = false
        state.artwork = nil
        state.duration = 0
        state.currentTime = 0
        state.isShuffled = false
        state.repeatMode = .off
        state.lastUpdated = Date()
        return state
    }

    @MainActor
    fileprivate func applyIdleBecauseDifferentSource() {
        targetSessionActive = false
        competingSessionActive = true
        competingSessionSource = nil
        deferredPlaybackActions.removeAll()
        playbackState = Self.makeIdlePlaybackState(bundleIdentifier: targetBundleIdentifier)
    }

    /// Subclasses may retain their last state while a competing Media Remote
    /// client is in front. The default clears the selected player's state.
    func shouldPreservePlaybackState(whenCompetingWith source: String) -> Bool {
        false
    }

    var shouldPreservePlaybackStateWithoutSource: Bool { false }

    @MainActor
    private func handleAdapterUpdate(_ update: NowPlayingUpdate) async {
        let payload = update.payload
        let diff = update.diff ?? false

        let explicitParent = payload.parentApplicationBundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitBundle = payload.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitSource: String? = {
            if let p = explicitParent, !p.isEmpty { return p }
            if let b = explicitBundle, !b.isEmpty { return b }
            return nil
        }()

        if let source = explicitSource {
            if source != targetBundleIdentifier {
                if shouldPreservePlaybackState(whenCompetingWith: source) {
                    competingSessionActive = true
                    competingSessionSource = source
                    return
                }
                applyIdleBecauseDifferentSource()
                return
            }
            targetSessionActive = true
            competingSessionActive = false
            competingSessionSource = nil
        } else {
            if competingSessionActive {
                if let source = competingSessionSource,
                   !shouldPreservePlaybackState(whenCompetingWith: source) {
                    applyIdleBecauseDifferentSource()
                }
                return
            }
            if !diff {
                // Now Playing can briefly have no owner before Telegram takes over.
                if targetSessionActive && shouldPreservePlaybackStateWithoutSource {
                    competingSessionActive = true
                } else {
                    applyIdleBecauseDifferentSource()
                }
                return
            }
            guard targetSessionActive else { return }
        }

        // Merge and publish inside one main-actor transaction. Reading the
        // baseline out here and publishing a whole snapshot later left a window
        // where a command, WebSocket or artwork update could land on the main
        // actor and then be overwritten by this older, fuller snapshot.
        await MainActor.run { [weak self] in
            guard let self else { return }

            var newPlaybackState = PlaybackState(bundleIdentifier: self.targetBundleIdentifier)

            newPlaybackState.title = payload.title ?? (diff ? self.playbackState.title : "")
            newPlaybackState.artist = payload.artist ?? (diff ? self.playbackState.artist : "")
            newPlaybackState.album = payload.album ?? (diff ? self.playbackState.album : "")
            newPlaybackState.duration = payload.duration ?? (diff ? self.playbackState.duration : 0)
            newPlaybackState.currentTime = payload.elapsedTime ?? (diff ? self.playbackState.currentTime : 0)

            if let shuffleMode = payload.shuffleMode {
                newPlaybackState.isShuffled = shuffleMode != 1
            } else if !diff {
                newPlaybackState.isShuffled = false
            } else {
                newPlaybackState.isShuffled = self.playbackState.isShuffled
            }
            if let repeatModeValue = payload.repeatMode {
                newPlaybackState.repeatMode = RepeatMode(rawValue: repeatModeValue) ?? .off
            } else if !diff {
                newPlaybackState.repeatMode = .off
            } else {
                newPlaybackState.repeatMode = self.playbackState.repeatMode
            }

            if let artworkDataString = payload.artworkData {
                newPlaybackState.artwork = Data(
                    base64Encoded: artworkDataString.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            } else if !diff {
                newPlaybackState.artwork = nil
            }

            if let dateString = payload.timestamp,
               let date = Self.iso8601Formatter.date(from: dateString) {
                newPlaybackState.lastUpdated = date
            } else if !diff {
                newPlaybackState.lastUpdated = Date()
            } else {
                newPlaybackState.lastUpdated = self.playbackState.lastUpdated
            }

            newPlaybackState.playbackRate = payload.playbackRate ?? (diff ? self.playbackState.playbackRate : 1.0)
            newPlaybackState.isPlaying = payload.playing ?? (diff ? self.playbackState.isPlaying : false)
            newPlaybackState.bundleIdentifier = self.targetBundleIdentifier

            self.playbackState = newPlaybackState

            if explicitSource == self.targetBundleIdentifier, !self.deferredPlaybackActions.isEmpty {
                let actions = self.deferredPlaybackActions
                self.deferredPlaybackActions.removeAll()
                for action in actions {
                    self.performPlaybackAction(action)
                }
            }
        }
    }
}

final class AmazonMusicController: FilteredNowPlayingController {
    static let bundleIdentifier = "com.amazon.music"

    init?() {
        super.init(
            bundleIdentifier: Self.bundleIdentifier,
            controllerName: "AmazonMusicController"
        )
    }
}

final class NetEaseCloudMusicController: FilteredNowPlayingController {
    static let bundleIdentifier = "com.netease.163music"

    init?() {
        super.init(
            bundleIdentifier: Self.bundleIdentifier,
            controllerName: "NetEaseCloudMusicController"
        )
    }
}

final class QQMusicController: FilteredNowPlayingController {
    static let bundleIdentifier = "com.tencent.QQMusicMac"

    init?() {
        super.init(
            bundleIdentifier: Self.bundleIdentifier,
            controllerName: "QQMusicController"
        )
    }
}

final class YandexMusicController: FilteredNowPlayingController {
    static let bundleIdentifier = "ru.yandex.desktop.music"

    private static let telegramBundleIdentifiers = ["com.tdesktop.telegram", "ru.keepcoder.telegram"]
    private var terminationObserver: AnyCancellable?

    // Media Remote sends transport commands to the current system source.
    override var requiresActiveMediaSessionForCommands: Bool { true }
    override var shouldPreservePlaybackStateWithoutSource: Bool { isActive() }

    init?() {
        super.init(
            bundleIdentifier: Self.bundleIdentifier,
            controllerName: "YandexMusicController"
        )
        terminationObserver = NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didTerminateApplicationNotification)
            .sink { [weak self] notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == Self.bundleIdentifier else { return }
                Task { @MainActor [weak self] in
                    self?.applyIdleBecauseDifferentSource()
                }
            }
    }

    override func shouldPreservePlaybackState(whenCompetingWith source: String) -> Bool {
        let bundleIdentifier = source.lowercased()
        return isActive() && Self.telegramBundleIdentifiers.contains { identifier in
            bundleIdentifier == identifier || bundleIdentifier.hasPrefix(identifier + ".")
        }
    }

    override func updatePlaybackInfo() async {
        await publishCurrentPlaybackState()
    }

    // The desktop app's media session exposes transport controls only.
    override func toggleShuffle() async {}

    override func toggleRepeat() async {}
}

// CiderController now lives in CiderController.swift, where its
// favouriting support sits alongside it.
