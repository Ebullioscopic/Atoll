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
import Combine
import os
import SwiftUI

final class YouTubeMusicController: MediaControllerProtocol {
    // MARK: - Published Properties
    @Published var playbackState = PlaybackState(
        bundleIdentifier: YouTubeMusicConfiguration.default.bundleIdentifier
    )

    private var artworkFetchTask: Task<Void, Never>?
    
    var playbackStatePublisher: AnyPublisher<PlaybackState, Never> {
        $playbackState.eraseToAnyPublisher()
    }
    
    var isWorking: Bool {
        isActive() && (updateTimer != nil || webSocketClient != nil)
    }

    /// Running is not enough: with the API Server plugin off, or still
    /// starting, every command fails. This is whether the last exchange with
    /// the server worked.
    var isReadyForCommands: Bool {
        isActive() && apiReachable.withLock { $0 }
    }
    
    // MARK: - Private Properties
    private let configuration: YouTubeMusicConfiguration
    /// Built from this controller's configuration rather than the shared
    /// default, so a controller pointed at a different server favourites
    /// against that server instead of quietly reaching for localhost.
    private let favoriting: YouTubeMusicFavoriting
    private let httpClient: YouTubeMusicHTTPClient
    private let authManager: YouTubeMusicAuthManager
    private var webSocketClient: YouTubeMusicWebSocketClient?
    
    private var updateTimer: Timer?
    private var appStateObserver: Task<Void, Never>?
    private var reconnectDelay: TimeInterval = 1.0
    /// Written from whichever task last heard from the server, read inside
    /// the media key tap.
    private let apiReachable = OSAllocatedUnfairLock(initialState: false)

    private func noteServerResponse(_ reachable: Bool) {
        apiReachable.withLock { $0 = reachable }
    }
    
    // MARK: - Initialization
    init(configuration: YouTubeMusicConfiguration = .default) {
        self.configuration = configuration
        self.favoriting = YouTubeMusicFavoriting(configuration: configuration)
        self.httpClient = YouTubeMusicHTTPClient(baseURL: configuration.baseURL)
        self.authManager = YouTubeMusicAuthManager(httpClient: httpClient)
        
        setupAppStateObserver()
        
        Task {
            await initializeIfAppActive()
        }
    }
    
    // MARK: - MediaControllerProtocol Implementation
    func play() async { await sendCommand(endpoint: "/play", method: "POST") }
    
    func pause() async { await sendCommand(endpoint: "/pause", method: "POST") }
    
    func togglePlay() async {
        if !isActive() { launchApp() }
        await sendCommand(endpoint: "/toggle-play", method: "POST")
    }
    
    func nextTrack() async { await sendCommand(endpoint: "/next", method: "POST") }

    func previousTrack() async { await sendCommand(endpoint: "/previous", method: "POST") }
    
    func seek(to time: Double) async {
        let payload = ["seconds": time]
        await sendCommand(endpoint: "/seek-to", method: "POST", body: payload)
    }
    func fetchShuffleState() async { await sendCommand(endpoint: "/shuffle", method: "GET", refresh: false) }
    func fetchRepeatMode() async { await sendCommand(endpoint: "/repeat-mode", method: "GET", refresh: false) }
    
    func toggleShuffle() async { await sendCommand(endpoint: "/shuffle", method: "POST") }
    func toggleRepeat() async { await sendCommand(endpoint: "/switch-repeat", method: "POST") }

    nonisolated func isActive() -> Bool {
        RunningApplicationsCache.shared.isRunning(configuration.bundleIdentifier)
    }
    
    // MARK: - Favouriting

    @MainActor
    var canEverFavorite: Bool { true }

    @MainActor
    var supportsFavoriting: Bool { favoriting.isAvailable }

    func isCurrentTrackFavorited() async -> Bool? {
        await favoriting.isCurrentTrackFavorited()
    }

    @discardableResult
    func setCurrentTrackFavorited(_ favorited: Bool) async -> Bool {
        await favoriting.setCurrentTrackFavorited(favorited)
    }

    func updatePlaybackInfo() async {
        guard isActive() else {
            await MainActor.run { [weak self] in
                self?.resetPlaybackState()
            }
            return
        }
        
        do {
            let token = try await authManager.authenticate()
            let response = try await httpClient.getPlaybackInfo(token: token)
            noteServerResponse(true)
            await updatePlaybackState(with: response)
        } catch YouTubeMusicError.authenticationRequired {
            noteServerResponse(false)
            await authManager.invalidateToken()
        } catch {
            noteServerResponse(false)
            print("[YouTubeMusicController] Failed to update playback info: \(error)")
        }
    }
    
    // MARK: - Private Methods
    private func setupAppStateObserver() {
        appStateObserver = Task { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    let launchNotifications = NSWorkspace.shared.notificationCenter.notifications(
                        named: NSWorkspace.didLaunchApplicationNotification
                    )
                    
                    for await notification in launchNotifications {
                        await self?.handleAppLaunched(notification)
                    }
                }
                
                group.addTask {
                    let terminateNotifications = NSWorkspace.shared.notificationCenter.notifications(
                        named: NSWorkspace.didTerminateApplicationNotification
                    )
                    
                    for await notification in terminateNotifications {
                        await self?.handleAppTerminated(notification)
                    }
                }
            }
        }
    }
    
    private func handleAppLaunched(_ notification: Notification) async {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == configuration.bundleIdentifier else {
            return
        }
        
        await initializeIfAppActive()
    }
    
    private func handleAppTerminated(_ notification: Notification) async {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == configuration.bundleIdentifier else {
            return
        }
        // A relaunch has to prove the server is up again.
        noteServerResponse(false)
        
        Task { @MainActor in
            stopPeriodicUpdates()
            appStateObserver?.cancel()
        }
        
        Task {
            await webSocketClient?.disconnect()
            webSocketClient = nil
        }

        await MainActor.run { [weak self] in
            self?.resetPlaybackState()
        }
    }
    
    private func initializeIfAppActive() async {
        guard isActive() else { return }
        
        do {
            let token = try await authManager.authenticate()
            await setupWebSocketIfPossible(token: token)
            await startPeriodicUpdates()
            await updatePlaybackInfo()
        } catch {
            noteServerResponse(false)
            print("[YouTubeMusicController] Failed to initialize: \(error)")
            await scheduleReconnect()
        }
    }
    
    private func setupWebSocketIfPossible(token: String) async {
        guard let wsURL = WebSocketURLBuilder.buildURL(from: configuration.baseURL, with: token) else {
            print("[YouTubeMusicController] Failed to build WebSocket URL")
            return
        }
        
        // Disconnect existing client first to avoid stale callbacks
        if let existingClient = webSocketClient {
            await existingClient.disconnect()
        }
        
        let client = YouTubeMusicWebSocketClient(
            onMessage: { [weak self] data in
                await self?.handleWebSocketMessage(data)
            },
            onDisconnect: { [weak self] closeCode, closeReason in
                await self?.handleWebSocketDisconnect(closeCode: closeCode, closeReason: closeReason)
            }
        )
        
        do {
            try await client.connect(to: wsURL, with: token)
            webSocketClient = client
            stopPeriodicUpdates() // WebSocket will provide real-time updates
            // Do NOT reset reconnectDelay here - wait for authenticated message
        } catch {
            print("[YouTubeMusicController] WebSocket connection failed: \(error)")
            await scheduleReconnect()
        }
    }
    
    private func handleWebSocketMessage(_ data: Data) async {
        noteServerResponse(true)
        guard let message = WebSocketMessage(from: data) else {
            if let response = try? JSONDecoder().decode(PlaybackResponse.self, from: data) {
                await updatePlaybackState(with: response)
            }
            return
        }
        switch message.type {
        case .playerInfo, .videoChanged, .playerStateChanged:
            if let data = message.extractData(),
               let response = PlaybackResponse.from(websocketData: data) {
                await updatePlaybackState(with: response)
            }
            // Reset reconnect delay on successful authenticated message
            reconnectDelay = configuration.reconnectDelay.lowerBound

        case .positionChanged:
            guard let data = message.extractData() else { return }

            var position: Double? = nil
            if let pos = data["position"] as? Double {
                position = pos
            } else if let elapsed = data["elapsedSeconds"] as? Double {
                position = elapsed
            }
            guard let newPosition = position else { return }

            await MainActor.run { [weak self] in
                guard let self else { return }
                var copied = self.playbackState
                copied.currentTime = newPosition
                copied.lastUpdated = Date()
                self.playbackState = copied
            }

        case .repeatChanged:
            guard let data = message.extractData() else { return }

            var newRepeatMode: RepeatMode? = nil
            if let repeatStr = data["repeat"] as? String {
                switch repeatStr.uppercased() {
                case "NONE": newRepeatMode = .off
                case "ALL": newRepeatMode = .all
                case "ONE": newRepeatMode = .one
                default: break
                }
            }

            await MainActor.run { [weak self] in
                guard let self else { return }
                var copy = self.playbackState
                if let newRepeatMode { copy.repeatMode = newRepeatMode }
                copy.lastUpdated = Date()
                self.playbackState = copy
            }

        case .shuffleChanged:
            guard let data = message.extractData() else { return }

            var newShuffle: Bool? = nil
            if let shuffle = data["shuffle"] as? Bool { newShuffle = shuffle }
            else if let shuffle = data["isShuffled"] as? Bool { newShuffle = shuffle }

            await MainActor.run { [weak self] in
                guard let self else { return }
                var copy = self.playbackState
                if let newShuffle { copy.isShuffled = newShuffle }
                copy.lastUpdated = Date()
                self.playbackState = copy
            }

        case .volumeChanged:
            break
        }
    }
    
    private func handleWebSocketDisconnect(closeCode: URLSessionWebSocketTask.CloseCode?, closeReason: Data?) async {
        // Check if this was an auth failure (close code 1008)
        let wasAuthFailure = closeCode?.rawValue == 1008
        // Not ready again until a poll or the reconnect gets through.
        noteServerResponse(false)
        
        webSocketClient = nil
        await startPeriodicUpdates() // Fallback to polling
        
        if wasAuthFailure {
            // Token invalid, invalidate and re-authenticate
            await authManager.invalidateToken()
            await scheduleReconnect()
        } else {
            await scheduleReconnect()
        }
    }
    
    private func scheduleReconnect() async {
        try? await Task.sleep(for: .seconds(reconnectDelay))
        reconnectDelay = min(reconnectDelay * 2, configuration.reconnectDelay.upperBound)
        
        if isActive() {
            await initializeIfAppActive()
        }
    }
    
    private func startPeriodicUpdates() async {
        guard isActive() && webSocketClient == nil else { return }
        
        stopPeriodicUpdates()
        
        updateTimer = Timer.scheduledTimer(withTimeInterval: configuration.updateInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.updatePlaybackInfo()
            }
        }
    }
    
    private func stopPeriodicUpdates() {
        updateTimer?.invalidate()
        updateTimer = nil
    }

    func pollPlaybackState() async {
        if !isActive() {
            return
        }
        
        await fetchRepeatMode()
        await fetchShuffleState()
        await updatePlaybackInfo()
    }
    
    private func sendCommand(
        endpoint: String,
        method: String = "POST",
        body: (any Codable & Sendable)? = nil,
        refresh: Bool = true
    ) async {
        do {
            let token = try await authManager.authenticate()
            
            let data = try await httpClient.sendCommand(
                endpoint: endpoint,
                method: method,
                body: body,
                token: token
            )
            noteServerResponse(true)
            // Lightweight endpoint-specific parsing
            if endpoint == "/shuffle" {
                var shuffleState: Bool? = nil
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let state = json["state"] as? Bool {
                    shuffleState = state
                }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    if let shuffleState {
                        self.playbackState.isShuffled = shuffleState
                    } else {
                        self.playbackState.isShuffled = !self.playbackState.isShuffled
                    }
                }
            } else if endpoint == "/repeat-mode" {
                var mode: String? = nil
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    mode = json["mode"] as? String
                }
                if let mode {
                    await MainActor.run { [weak self] in
                        self?.updateRepeatMode(mode)
                    }
                }
            }  else if endpoint == "/switch-repeat" {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    // Find next repeat mode
                    let nextMode: RepeatMode
                    switch self.playbackState.repeatMode {
                    case .off: nextMode = .all
                    case .all: nextMode = .one
                    case .one: nextMode = .off
                    }
                    self.playbackState.repeatMode = nextMode
                }
            } else if refresh && webSocketClient == nil {
                try? await Task.sleep(for: .milliseconds(100))
                await updatePlaybackInfo()
            }
        } catch YouTubeMusicError.authenticationRequired {
            noteServerResponse(false)
            await authManager.invalidateToken()
        } catch {
            noteServerResponse(false)
            print("[YouTubeMusicController] Command failed: \(error)")
        }
    }
    
    /// Whether `response` names a track other than the one already in `state`.
    ///
    /// Only the fields the response actually carries are compared: a poll that
    /// omits the artist says nothing about whether the artist changed, and
    /// treating an absent field as a change would drop the identifier on every
    /// partial update.
    private static func namesADifferentTrack(_ response: PlaybackResponse, than state: PlaybackState) -> Bool {
        if let title = response.title, title != state.title { return true }
        if let artist = response.artist, artist != state.artist { return true }
        if let album = response.album, album != state.album { return true }
        return false
    }

    private func updatePlaybackState(with response: PlaybackResponse) async {
        // Merge and publish inside one main-actor transaction. Reading the
        // baseline out here and publishing a whole snapshot later left a
        // window where another update (a command, or the WebSocket handlers
        // above) could land on the main actor and then be overwritten by this
        // older, fuller snapshot.
        await MainActor.run { [weak self] in
            guard let self else { return }
            var newState = self.playbackState

            newState.isPlaying = !response.isPaused

            if let videoId = response.videoId, !videoId.isEmpty {
                newState.contentIdentifier = videoId
            } else if Self.namesADifferentTrack(response, than: self.playbackState) {
                // A different song arriving without an id of its own: carrying the
                // last one's over would attribute this track's favourite state, and
                // the heart's feedback, to the track that just finished. No
                // identifier is worse than a right one and far better than a wrong
                // one -- the lookup falls back to title/artist/album.
                newState.contentIdentifier = nil
            }

            if let title = response.title {
                newState.title = title
            }

            if let artist = response.artist {
                newState.artist = artist
            }

            if let album = response.album {
                newState.album = album
            }

            if let elapsed = response.elapsedSeconds {
                newState.currentTime = elapsed
            }

            if let duration = response.songDuration {
                newState.duration = duration
            }

            newState.lastUpdated = Date()

            if let shuffled = response.isShuffled {
                newState.isShuffled = shuffled
            }

            if let mode = response.repeatMode {
                switch mode {
                case 0: newState.repeatMode = .off
                case 1: newState.repeatMode = .all
                case 2: newState.repeatMode = .one
                default: break
                }
            }

            self.playbackState = newState
        }

        artworkFetchTask?.cancel()
        artworkFetchTask = nil

        if let artworkURL = response.imageSrc,
           let url = URL(string: artworkURL) {
            artworkFetchTask = Task {
                do {
                    let data = try await ImageService.shared.fetchImageData(from: url)
                    await MainActor.run { [weak self] in
                        self?.playbackState.artwork = data
                    }
                } catch { /* ignore */ }
            }
        }
    }
    
    private func resetPlaybackState() {
        playbackState = PlaybackState(
            bundleIdentifier: configuration.bundleIdentifier,
            isPlaying: false
        )
    }
    
    private func launchApp() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: configuration.bundleIdentifier) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

     private func updateRepeatMode(_ mode: String) {
        var target: RepeatMode? = nil
        switch mode {
            case "NONE": target = .off
            case "ALL": target = .all
            case "ONE": target = .one
            default: break
        }
        if let target, target != playbackState.repeatMode { playbackState.repeatMode = target }
    }
    
}

// MARK: - Favouriting

/// Favouriting for YouTube Music, at file scope so the Now Playing source can
/// reach it without owning a controller -- the same shape as the Apple Music
/// and Spotify implementations.
///
/// The desktop app's API server plugin exposes the like button directly, so
/// there is no account to connect and no track id to resolve: the endpoints act
/// on whatever is playing. `like` presses the button rather than setting a
/// value, so writing a state means reading the current one first and only
/// pressing when the two differ.
struct YouTubeMusicFavoriting {
    /// The Now Playing path has no controller to borrow a configuration from --
    /// it dispatches on whichever app is playing -- so it uses this one.
    static let `default` = YouTubeMusicFavoriting(configuration: .default)
    static var bundleIdentifier: String { YouTubeMusicConfiguration.default.bundleIdentifier }

    private let configuration: YouTubeMusicConfiguration
    private let httpClient: YouTubeMusicHTTPClient
    private let authManager: YouTubeMusicAuthManager

    init(configuration: YouTubeMusicConfiguration) {
        self.configuration = configuration
        let client = YouTubeMusicHTTPClient(baseURL: configuration.baseURL)
        self.httpClient = client
        self.authManager = YouTubeMusicAuthManager(httpClient: client)
    }

    /// Only true while the app is already running. Nothing here launches it.
    var isAvailable: Bool {
        RunningApplicationsCache.shared.isRunning(configuration.bundleIdentifier)
    }

    func isCurrentTrackFavorited() async -> Bool? {
        guard let state = await likeState() else { return nil }
        return state == .like
    }

    @discardableResult
    func setCurrentTrackFavorited(_ favorited: Bool) async -> Bool {
        // Without knowing where the button stands, a press is as likely to
        // undo the request as to carry it out. Failing is the honest answer.
        guard let state = await likeState() else { return false }
        guard (state == .like) != favorited else { return true }
        return await press("/like")
    }

    /// The three states the app's like button reports.
    private enum LikeState: String {
        case like = "LIKE"
        case dislike = "DISLIKE"
        case indifferent = "INDIFFERENT"
    }

    /// `nil` covers every way the answer can be unavailable: the app is closed,
    /// it is too old to have the endpoint, or nothing is playing.
    private func likeState() async -> LikeState? {
        guard isAvailable else { return nil }

        do {
            let token = try await authManager.authenticate()
            let data = try await httpClient.sendCommand(
                endpoint: "/like-state",
                method: "GET",
                token: token
            )
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let raw = json["state"] as? String else { return nil }
            return LikeState(rawValue: raw)
        } catch YouTubeMusicError.authenticationRequired {
            await authManager.invalidateToken()
            return nil
        } catch {
            return nil
        }
    }

    private func press(_ endpoint: String) async -> Bool {
        guard isAvailable else { return false }

        do {
            let token = try await authManager.authenticate()
            _ = try await httpClient.sendCommand(
                endpoint: endpoint,
                method: "POST",
                token: token
            )
            return true
        } catch YouTubeMusicError.authenticationRequired {
            await authManager.invalidateToken()
            return false
        } catch {
            return false
        }
    }
}
