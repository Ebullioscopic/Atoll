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

private struct ITunesSearchResponse: Decodable {
    let results: [ITunesTrack]
}

struct ITunesTrack: Decodable {
    let trackName: String?
    let artistName: String?
    let collectionName: String?
    let trackTimeMillis: Double?
    let artworkUrl100: String?
}

/// Normalizes catalog and Music.app metadata for comparison: case, diacritics,
/// punctuation and bracketed/" - Remastered" style suffixes are ignored. Letters
/// of any script are kept so non-Latin titles still compare.
func normalizedAppleMusicCatalogText(_ value: String, isTitle: Bool = false) -> String {
    var text = value.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
    if isTitle {
        text = text.replacingOccurrences(
            of: #"\([^)]*\)|\[[^\]]*\]"#,
            with: " ",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: #"\s-\s(?:\d{4}\s)?(?:remaster(?:ed)?|live|edit|mix|version|mono|stereo).*$"#,
            with: " ",
            options: .regularExpression
        )
    }
    let words = text.components(separatedBy: CharacterSet.alphanumerics.inverted)
    return words.filter { !$0.isEmpty }.joined(separator: " ")
}

/// Picks the catalog result whose artwork belongs to the playing track. Title and
/// artist must both match after normalization; anything else returns nil so the
/// notch shows no cover instead of an unrelated one. Among matches, the same album
/// wins, then the closest duration.
func bestAppleMusicCatalogArtworkMatch(
    in results: [ITunesTrack],
    title: String,
    artist: String,
    album: String,
    duration: Double
) -> ITunesTrack? {
    let wantedTitle = normalizedAppleMusicCatalogText(title, isTitle: true)
    let wantedArtist = normalizedAppleMusicCatalogText(artist)
    guard !wantedTitle.isEmpty, !wantedArtist.isEmpty else { return nil }
    let wantedAlbum = normalizedAppleMusicCatalogText(album, isTitle: true)

    func artistMatches(_ candidate: String) -> Bool {
        guard !candidate.isEmpty else { return false }
        if candidate == wantedArtist { return true }
        // "Artist & Other" / "Artist feat. Other" on either side.
        let paddedCandidate = " \(candidate) "
        let paddedWanted = " \(wantedArtist) "
        return paddedCandidate.contains(paddedWanted) || paddedWanted.contains(paddedCandidate)
    }

    let matches = results.filter { track in
        !(track.artworkUrl100 ?? "").isEmpty
            && normalizedAppleMusicCatalogText(track.trackName ?? "", isTitle: true) == wantedTitle
            && artistMatches(normalizedAppleMusicCatalogText(track.artistName ?? ""))
    }

    func rank(_ track: ITunesTrack) -> (Int, Double) {
        let albumRank = !wantedAlbum.isEmpty
            && normalizedAppleMusicCatalogText(track.collectionName ?? "", isTitle: true) == wantedAlbum ? 0 : 1
        guard duration > 0, let millis = track.trackTimeMillis, millis > 0 else { return (albumRank, .infinity) }
        return (albumRank, abs(millis / 1000 - duration))
    }

    return matches.min { rank($0) < rank($1) }
}

func makeAppleMusicCatalogSearchURL(query: String) -> URL? {
    guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }

    var components = URLComponents()
    components.scheme = "https"
    components.host = "itunes.apple.com"
    components.path = "/search"
    components.queryItems = [
        URLQueryItem(name: "term", value: query),
        URLQueryItem(name: "media", value: "music"),
        URLQueryItem(name: "entity", value: "song"),
        URLQueryItem(name: "limit", value: "10")
    ]
    return components.url
}

private actor AppleMusicCatalogArtworkResolver {
    // Intentionally cache only the most recent lookup to bound memory usage.
    // Consecutive refreshes commonly request the same track, while a larger
    // cache would retain decoded image data for tracks that may not recur.
    // A lookup that found no matching track is cached too, so play/pause
    // notifications for a local recording don't search the catalog again.
    private var lastArtworkKey: String?
    private var cachedArtwork: Data?

    func fetch(title: String, artist: String, album: String, duration: Double) async -> Data? {
        let key = "\(title)|\(artist)|\(album)"

        if key == lastArtworkKey {
            return cachedArtwork
        }

        // Search with title + artist only; including album in the query can
        // confuse the free-text search when names overlap. We validate the
        // album from the structured response fields instead.
        let query = "\(title) \(artist)"
        guard let url = makeAppleMusicCatalogSearchURL(query: query) else { return nil }

        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            let response = try JSONDecoder().decode(ITunesSearchResponse.self, from: data)

            guard let match = bestAppleMusicCatalogArtworkMatch(
                in: response.results,
                title: title,
                artist: artist,
                album: album,
                duration: duration
            ),
                let artworkURLString = match.artworkUrl100
            else {
                lastArtworkKey = key
                cachedArtwork = nil
                return nil
            }
            let highResURL = artworkURLString.replacingOccurrences(of: "100x100", with: "600x600")
            guard let imageURL = URL(string: highResURL) else { return nil }

            let (imageData, _) = try await URLSession.shared.data(from: imageURL)
            lastArtworkKey = key
            cachedArtwork = imageData
            return imageData
        } catch {
            return nil
        }
    }
}

struct AppleMusicPlaybackInfo: Sendable {
    let isPlaying: Bool
    let title: String
    let artist: String
    let album: String
    let currentTime: Double
    let duration: Double
    let isShuffled: Bool
    let repeatMode: RepeatMode
    let artwork: Data?
}

class AppleMusicController: MediaControllerProtocol {
    // MARK: - Properties
    @Published private var playbackState: PlaybackState = PlaybackState(
        bundleIdentifier: "com.apple.Music",
        playbackRate: 1
    )

    var playbackStatePublisher: AnyPublisher<PlaybackState, Never> {
        $playbackState.eraseToAnyPublisher()
    }

    var isWorking: Bool {
        return true  // AppleMusic controller always works
    }

    /// Minimum byte count for artwork data to be considered valid. Anything
    /// smaller is likely an empty descriptor or error string, not image data.
    private static let minimumArtworkSize = 16

    private var notificationTask: Task<Void, Never>?
    private var followUpRefreshTask: Task<Void, Never>?
    private var seekConfirmationTask: Task<Void, Never>?
    /// The seek whose position is being held, until Music is seen playing
    /// from it.
    private struct SeekHold {
        let target: Double
        let startedAt: Date
        /// Tells a seek's late steps from a newer seek's.
        let generation: Int
        /// When the command went out. Music is not asked where it is before
        /// then: it can only answer with where it was.
        var sentAt: Date?

        /// However slow Music is to answer -- the command and the full read
        /// that follows it have no time limit -- the hold ends by then.
        var deadline: Date { startedAt.addingTimeInterval(AppleMusicController.seekHoldLimit) }
    }

    private static let seekHoldLimit: TimeInterval = 4
    private var seekHold: SeekHold?
    private var seekGeneration = 0
    private var playbackInfoRequestGeneration = 0
    private var artworkFetchTask: Task<Void, Never>?
    private var artworkRequestID: UUID?
    /// The last artwork Music.app returned that was accepted as belonging to its album.
    private var lastEmbeddedArtwork: Data?
    private var lastEmbeddedArtworkAlbum: String?
    private let catalogArtworkResolver = AppleMusicCatalogArtworkResolver()
    private let commandUpdateDelay: Duration
    private let commandExecutor: (String) async -> Void
    private let playbackInfoProvider: () async -> AppleMusicPlaybackInfo?
    private let catalogArtworkProvider: ((String, String, String) async -> Data?)?
    private let playerPositionProvider: () async -> (position: Double, isPlaying: Bool)?
    private let isRunning: () -> Bool

    // MARK: - Initialization
    init(
        commandUpdateDelay: Duration = .milliseconds(25),
        startsObservers: Bool = true,
        commandExecutor: ((String) async -> Void)? = nil,
        playbackInfoProvider: (() async -> AppleMusicPlaybackInfo?)? = nil,
        catalogArtworkProvider: ((String, String, String) async -> Data?)? = nil,
        playerPositionProvider: (() async -> (position: Double, isPlaying: Bool)?)? = nil,
        isRunning: (() -> Bool)? = nil
    ) {
        self.commandUpdateDelay = commandUpdateDelay
        self.commandExecutor = commandExecutor ?? Self.executeAppleMusicCommand
        self.playbackInfoProvider = playbackInfoProvider ?? Self.fetchAppleMusicPlaybackInfo
        self.catalogArtworkProvider = catalogArtworkProvider
        self.playerPositionProvider = playerPositionProvider ?? Self.readPlayerPosition
        self.isRunning = isRunning ?? { RunningApplicationsCache.shared.isRunning("com.apple.Music") }

        guard startsObservers else { return }

        setupPlaybackStateChangeObserver()
        Task {
            if isActive() {
                await updatePlaybackInfo()
            }
        }
    }
    
    private func setupPlaybackStateChangeObserver() {
        notificationTask = Task { @Sendable [weak self] in
            let notifications = DistributedNotificationCenter.default().notifications(
                named: NSNotification.Name("com.apple.Music.playerInfo")
            )
            
            for await _ in notifications {
                await self?.updatePlaybackInfo()
                self?.scheduleFollowUpRefresh()
            }
        }
    }

    /// Reads the player again shortly after a change notification.
    ///
    /// Music posts `playerInfo` as a track changes, and a script that runs at
    /// that moment can still be answered with the outgoing track. Nothing else
    /// asked again until the notch was next opened, so an open notch kept
    /// showing the previous song and its lyrics. Each new notification replaces
    /// the pending follow-up, so a burst of them costs one extra read.
    private func scheduleFollowUpRefresh() {
        followUpRefreshTask?.cancel()
        followUpRefreshTask = Task { [weak self] in
            // Once soon, for the common case, and once more for a player that
            // is slow to settle.
            for delay in [250, 800] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled else { return }
                // A script aimed at Music launches it, so a user who quit
                // Music in the meantime must not see it come back.
                guard let self, self.isActive() else { return }
                await self.updatePlaybackInfo()
            }
        }
    }
    
    deinit {
        followUpRefreshTask?.cancel()
        seekConfirmationTask?.cancel()
        notificationTask?.cancel()
        artworkFetchTask?.cancel()
    }
    
    // MARK: - Protocol Implementation
    func play() async {
        await executeCommand("play")
    }
    
    func pause() async {
        await executeCommand("pause")
    }
    
    func togglePlay() async {
        await executeCommand("playpause")
    }
    
    func nextTrack() async {
        await releaseSeekHold()
        await executeAndRefresh("next track")
        scheduleFollowUpRefresh()
    }
    
    func previousTrack() async {
        await releaseSeekHold()
        await executeAndRefresh("previous track")
        // Going back on the same track restarts it, and a restart posts no
        // change notification -- so if the read above came a beat too early
        // and saw the old position, nothing asked again until the notch was
        // reopened, and the lyrics stayed where the track had been.
        scheduleFollowUpRefresh()
    }
    
    func seek(to time: Double) async {
        let generation = await beginSeekHold(at: time)
        await executeCommand("set player position to \(time)")
        await markSeekSent(generation: generation)
        await updatePlaybackInfo()
    }

    /// Holds the position at a seek's target from the start: until Music is
    /// seen to play from it, the position does not run on ahead of it, and
    /// reads that still find the old position are not passed on
    /// (`applyPlaybackInfo`). Any earlier seek's confirmation ends here, and
    /// this one's starts, with its deadline counted from now.
    @MainActor
    private func beginSeekHold(at target: Double) -> Int {
        seekConfirmationTask?.cancel()
        seekConfirmationTask = nil
        seekGeneration += 1
        let now = Date()
        seekHold = SeekHold(target: target, startedAt: now, generation: seekGeneration)
        var state = playbackState
        state.currentTime = target
        state.lastUpdated = now
        state.playbackRate = 0
        playbackState = state
        confirmSeek(to: target, generation: seekGeneration)
        return seekGeneration
    }

    @MainActor
    private func markSeekSent(generation: Int) {
        guard seekHold?.generation == generation else { return }
        seekHold?.sentAt = Date()
    }

    /// Ends a seek's hold, wherever it stands, and lets the position run at
    /// its normal rate again -- for a track command or a different track,
    /// which the old target no longer describes.
    @MainActor
    private func releaseSeekHold() {
        guard dropSeekHold() else { return }
        var state = playbackState
        state.playbackRate = 1
        playbackState = state
    }

    /// Forgets the seek being held, if any, and says whether there was one.
    @MainActor
    private func dropSeekHold() -> Bool {
        guard seekHold != nil else { return false }
        seekConfirmationTask?.cancel()
        seekConfirmationTask = nil
        seekHold = nil
        seekGeneration += 1
        return true
    }

    /// Whether `position`, sampled at `sampledAt`, is somewhere Music can
    /// have reached since the seek -- not where it was before it.
    private static func position(
        _ position: Double,
        hasReached target: Double,
        since seekedAt: Date,
        sampledAt: Date
    ) -> Bool {
        abs(position - target) <= 1.5 + max(0, sampledAt.timeIntervalSince(seekedAt))
    }

    /// Holds the position at a seek's target until Music is really playing
    /// from it.
    ///
    /// Music answers a seek at once -- playing, at the new position -- while
    /// it may still be fetching the audio there, a second or more for a
    /// streamed track. Taken at its word, the position ran on from the
    /// target in the meantime, and when the sound came the lyrics were that
    /// far ahead of it, with no notification afterwards to set them right.
    /// So the position is read again every quarter second, the cheap way,
    /// and given out as standing still (a rate of 0) until it is seen to
    /// move; then it is given from that reading, at its normal rate.
    @MainActor
    private func confirmSeek(to target: Double, generation: Int) {
        seekConfirmationTask = Task { @MainActor [weak self] in
            var baseline: (position: Double, at: Date)?
            var lastPosition = target
            while true {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, let hold = self.seekHold, hold.generation == generation else { return }
                guard Date() < hold.deadline else { break }
                // The command has not gone out yet.
                guard let sentAt = hold.sentAt else { continue }
                // Quit in the meantime: a script would launch it again. Let
                // go of the hold, or the next launch would start out frozen.
                guard self.isActive() else { break }
                let sampledAt = Date()
                guard let reading = await self.playerPositionProvider() else { break }
                guard self.seekHold?.generation == generation else { return }
                let reached = Self.position(reading.position, hasReached: target, since: sentAt, sampledAt: sampledAt)
                // Paused: nothing to wait for, wherever it is. Far from the
                // target, the reading is more likely Music's answer from
                // before the seek landed (it gives one while playing, too)
                // than a seek that did not happen, so the target is shown --
                // paused -- and Music's next notification, when it plays
                // again, corrects it if need be.
                guard reading.isPlaying else {
                    self.endSeekHold(
                        at: reached ? reading.position : target,
                        sampledAt: sampledAt,
                        isPlaying: false,
                        generation: generation
                    )
                    return
                }
                // Not there yet: Music still answers with where it was.
                // Passing that on pulled the bar back from the target for
                // a moment; wait for a reading near it instead.
                guard reached else { continue }
                lastPosition = reading.position
                let from = baseline ?? (target, sentAt)
                let moved = reading.position - from.position
                let waited = sampledAt.timeIntervalSince(from.at)
                if moved > 0.1, moved > waited * 0.5 {
                    self.endSeekHold(at: reading.position, sampledAt: sampledAt, isPlaying: true, generation: generation)
                    return
                }
                baseline = (reading.position, sampledAt)
                var state = self.playbackState
                state.currentTime = reading.position
                state.lastUpdated = sampledAt
                state.playbackRate = 0
                self.playbackState = state
            }
            // Not seen to move by the deadline, or Music could not be read:
            // stop holding it.
            self?.endSeekHold(at: lastPosition, sampledAt: Date(), isPlaying: nil, generation: generation)
        }
    }

    /// Gives the position out from `position` at its normal rate, if the
    /// hold is still this seek's.
    @MainActor
    private func endSeekHold(at position: Double, sampledAt: Date, isPlaying: Bool?, generation: Int) {
        guard seekHold?.generation == generation else { return }
        seekHold = nil
        seekConfirmationTask = nil
        var state = playbackState
        state.currentTime = position
        state.lastUpdated = sampledAt
        state.playbackRate = 1
        if let isPlaying {
            state.isPlaying = isPlaying
        }
        playbackState = state
    }

    /// Where Music is in the track and whether it says it is playing --
    /// without the track's details and artwork the full read fetches.
    private static func readPlayerPosition() async -> (position: Double, isPlaying: Bool)? {
        let script = """
        tell application "Music"
            try
                return {player position, player state is playing}
            on error
                return {}
            end try
        end tell
        """
        guard let descriptor = try? await AppleScriptHelper.execute(script),
              descriptor.numberOfItems >= 2,
              let position = descriptor.atIndex(1)?.doubleValue
        else { return nil }
        return (position, descriptor.atIndex(2)?.booleanValue ?? false)
    }
    
    func toggleShuffle() async {
        await executeCommand("set shuffle enabled to not shuffle enabled")
        try? await Task.sleep(for: .milliseconds(150))
        await updatePlaybackInfo()
    }
    
    func toggleRepeat() async {
        await executeCommand("""
            if song repeat is off then
                set song repeat to all
            else if song repeat is all then
                set song repeat to one
            else
                set song repeat to off
            end if
            """)
        try? await Task.sleep(for: .milliseconds(150))
        await updatePlaybackInfo()
    }
    
    func isActive() -> Bool {
        isRunning()
    }
    
    func updatePlaybackInfo() async {
        let generation = await beginPlaybackInfoRequest()
        // The script reads `player position` near its start, then fetches the
        // artwork's raw data, which can take a good fraction of a second. The
        // position is a reading of when the request went out, not of when the
        // reply was applied; stamping it with the later instant made every
        // refresh -- including the one each notch open asks for -- pull the
        // progress bar back by the script's run time before it caught up.
        let sampledAt = Date()
        guard let info = await playbackInfoProvider() else { return }
        await applyPlaybackInfo(info, generation: generation, sampledAt: sampledAt)
    }

    @MainActor
    private func beginPlaybackInfoRequest() -> Int {
        playbackInfoRequestGeneration += 1
        return playbackInfoRequestGeneration
    }

    @MainActor
    private func applyPlaybackInfo(_ info: AppleMusicPlaybackInfo, generation: Int, sampledAt: Date) {
        guard generation == playbackInfoRequestGeneration else { return }
        let isSameTrack = playbackState.title == info.title
            && playbackState.artist == info.artist
            && playbackState.album == info.album
        var updatedState = playbackState
        // A seek's target means nothing on another track.
        if !isSameTrack, dropSeekHold() {
            updatedState.playbackRate = 1
        }

        updatedState.isPlaying = info.isPlaying
        updatedState.title = info.title
        updatedState.artist = info.artist
        updatedState.album = info.album
        // While a seek is held, a read that still finds Music where it was
        // keeps the target rather than pulling the bar back to the old
        // position (the hold's own reads take over from here).
        let stillBeforeSeek = seekHold.map {
            !Self.position(info.currentTime, hasReached: $0.target, since: $0.startedAt, sampledAt: sampledAt)
        } ?? false
        if !stillBeforeSeek {
            updatedState.currentTime = info.currentTime
            updatedState.lastUpdated = sampledAt
        }
        updatedState.duration = info.duration
        updatedState.isShuffled = info.isShuffled
        updatedState.repeatMode = info.repeatMode
        let artwork = acceptedEmbeddedArtwork(info.artwork, album: info.album)
        updatedState.artwork = artwork

        // A refresh of the track already showing -- the follow-up reads after
        // a notification or a track command -- keeps the catalog artwork it
        // already has, or lets the lookup in flight for it finish, instead of
        // clearing the poster and asking the catalog all over again.
        if artwork == nil, isSameTrack, playbackState.artwork != nil || artworkFetchTask != nil {
            updatedState.artwork = playbackState.artwork
            playbackState = updatedState
            return
        }

        artworkFetchTask?.cancel()
        artworkFetchTask = nil
        artworkRequestID = nil

        // Publish the new track immediately. Streamed Apple Music tracks often
        // have no embedded artwork, and the catalog fallback can take seconds.
        // Waiting for it here leaves the previous track's poster on screen.
        playbackState = updatedState

        guard artwork == nil else { return }

        let requestID = UUID()
        let artworkProvider = catalogArtworkProvider
        let artworkResolver = catalogArtworkResolver
        let title = info.title
        let artist = info.artist
        let album = info.album
        let duration = info.duration
        artworkRequestID = requestID
        artworkFetchTask = Task { @MainActor [weak self] in
            let artwork: Data?
            if let artworkProvider {
                artwork = await artworkProvider(title, artist, album)
            } else {
                artwork = await artworkResolver.fetch(
                    title: title,
                    artist: artist,
                    album: album,
                    duration: duration
                )
            }

            guard !Task.isCancelled else { return }
            self?.completeArtworkRequest(artwork, requestID: requestID)
        }
    }

    /// For streamed tracks that are not in the library, Music.app's `artwork 1 of current
    /// track` can still hold the artwork of the last library track, so the notch flipped
    /// to the same poster. The same bytes under a different album are treated as no
    /// artwork, which sends the track to the catalog fallback instead.
    @MainActor
    private func acceptedEmbeddedArtwork(_ artwork: Data?, album: String) -> Data? {
        guard let artwork else { return nil }
        if let lastEmbeddedArtworkAlbum,
           lastEmbeddedArtworkAlbum != album,
           artwork == lastEmbeddedArtwork {
            return nil
        }
        lastEmbeddedArtwork = artwork
        lastEmbeddedArtworkAlbum = album
        return artwork
    }

    @MainActor
    private func completeArtworkRequest(_ artwork: Data?, requestID: UUID) {
        guard artworkRequestID == requestID else { return }
        defer {
            artworkRequestID = nil
            artworkFetchTask = nil
        }
        guard let artwork else { return }

        var artworkState = playbackState
        artworkState.artwork = artwork
        playbackState = artworkState
    }

    // MARK: - Private Methods

    private func executeCommand(_ command: String) async {
        await commandExecutor(command)
    }

    // MARK: - Favouriting

    @MainActor
    var canEverFavorite: Bool { true }

    @MainActor
    var supportsFavoriting: Bool { AppleMusicFavoriting.isAvailable }

    func isCurrentTrackFavorited() async -> Bool? {
        await AppleMusicFavoriting.isCurrentTrackFavorited()
    }

    @discardableResult
    func setCurrentTrackFavorited(_ favorited: Bool) async -> Bool {
        await AppleMusicFavoriting.setCurrentTrackFavorited(favorited)
    }

    private static func executeAppleMusicCommand(_ command: String) async {
        let script = "tell application \"Music\" to \(command)"
        try? await AppleScriptHelper.executeVoid(script)
    }

    private func executeAndRefresh(_ command: String) async {
        await executeCommand(command)
        try? await Task.sleep(for: commandUpdateDelay)
        await updatePlaybackInfo()
    }
    
    private static func fetchAppleMusicPlaybackInfo() async -> AppleMusicPlaybackInfo? {
        guard let descriptor = try? await fetchPlaybackInfoDescriptor() else { return nil }
        guard descriptor.numberOfItems >= 9 else { return nil }

        let repeatModeValue = descriptor.atIndex(8)?.int32Value ?? 0
        let artworkData = descriptor.atIndex(9)?.data as Data?
        let validArtwork = artworkData.flatMap {
            $0.count > minimumArtworkSize ? $0 : nil
        }

        return AppleMusicPlaybackInfo(
            isPlaying: descriptor.atIndex(1)?.booleanValue ?? false,
            title: descriptor.atIndex(2)?.stringValue ?? "Unknown",
            artist: descriptor.atIndex(3)?.stringValue ?? "Unknown",
            album: descriptor.atIndex(4)?.stringValue ?? "Unknown",
            currentTime: descriptor.atIndex(5)?.doubleValue ?? 0,
            duration: descriptor.atIndex(6)?.doubleValue ?? 0,
            isShuffled: descriptor.atIndex(7)?.booleanValue ?? false,
            repeatMode: RepeatMode(rawValue: Int(repeatModeValue)) ?? .off,
            artwork: validArtwork
        )
    }

    private static func fetchPlaybackInfoDescriptor() async throws -> NSAppleEventDescriptor? {
        let script = """
        tell application "Music"
            try
                set playerState to player state is playing
                set currentTrackName to name of current track
                set currentTrackArtist to artist of current track
                set currentTrackAlbum to album of current track
                set trackPosition to player position
                set trackDuration to duration of current track
                set shuffleState to shuffle enabled
                set repeatState to song repeat
                if repeatState is off then
                    set repeatValue to 1
                else if repeatState is one then
                    set repeatValue to 2
                else if repeatState is all then
                    set repeatValue to 3
                end if

                set artData to ""
                try
                    set artData to raw data of artwork 1 of current track
                end try

                return {playerState, currentTrackName, currentTrackArtist, currentTrackAlbum, trackPosition, trackDuration, shuffleState, repeatValue, artData}
            on error
                return {false, "Not Playing", "Unknown", "Unknown", 0, 0, false, 0, ""}
            end try
        end tell
        """
        return try await AppleScriptHelper.execute(script)
    }
}


/// Favouriting the track Music.app is playing.
///
/// Music.app is scriptable and favouriting is a plain read/write property on
/// `current track` -- no MusicKit, no developer token, and no Apple Music
/// subscription, which is what had this feature stuck. Anything in the library
/// can be favourited whether or not the user subscribes to anything.
///
/// Lives apart from ``AppleMusicController`` because the Now Playing source
/// needs it too: that controller fronts whatever app is playing, and when that
/// app is Music.app the same script is the answer.
enum AppleMusicFavoriting {
    static let bundleIdentifier = "com.apple.Music"

    /// Only ever true while Music.app is already running.
    ///
    /// Scripting an app that is not running launches it, and a heart appearing
    /// in the notch is not a reason to open Music.
    @MainActor
    static var isAvailable: Bool {
        RunningApplicationsCache.shared.isRunning(bundleIdentifier)
    }

    static func isCurrentTrackFavorited() async -> Bool? {
        guard await isAvailable else { return nil }
        for property in propertyNames {
            guard let descriptor = try? await AppleScriptHelper.execute(
                "tell application \"Music\" to return \(property) of current track"
            ) else { continue }
            return descriptor.booleanValue
        }
        return nil
    }

    @discardableResult
    static func setCurrentTrackFavorited(_ favorited: Bool) async -> Bool {
        guard await isAvailable else { return false }
        for property in propertyNames {
            do {
                try await AppleScriptHelper.executeVoid(
                    "tell application \"Music\" to set \(property) of current track to \(favorited)"
                )
                return true
            } catch {
                continue
            }
        }
        return false
    }

    /// `favorited` and `loved` are the same property under the same AppleEvent
    /// code (`pLov`); Music.app renamed it when Love became Favorite. A script
    /// is compiled against the name, though, so the one the running version
    /// does not know fails to compile -- and Atoll still supports macOS 14,
    /// where it is `loved`. Try the current name first and fall back, rather
    /// than branching on an OS version that only approximates which Music.app
    /// is installed.
    private static let propertyNames = ["favorited", "loved"]
}
