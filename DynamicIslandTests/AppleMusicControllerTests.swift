/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import AppKit
import Combine
import XCTest
@testable import Atoll

@MainActor
final class AppleMusicControllerTests: XCTestCase {
    private actor EventRecorder {
        private var events: [String] = []

        func record(_ event: String) {
            events.append(event)
        }

        func snapshot() -> [String] {
            events
        }
    }

    private actor PlaybackInfoProvider {
        private var values: [AppleMusicPlaybackInfo]

        init(values: [AppleMusicPlaybackInfo]) {
            self.values = values
        }

        func next() -> AppleMusicPlaybackInfo? {
            values.isEmpty ? nil : values.removeFirst()
        }
    }

    private actor OutOfOrderPlaybackInfoProvider {
        private var nextRequestID = 0
        private var continuations: [Int: CheckedContinuation<AppleMusicPlaybackInfo?, Never>] = [:]

        func next() async -> AppleMusicPlaybackInfo? {
            let requestID = nextRequestID
            nextRequestID += 1
            return await withCheckedContinuation { continuation in
                continuations[requestID] = continuation
            }
        }

        func waitForRequestCount(_ count: Int) async {
            while continuations.count < count {
                await Task.yield()
            }
        }

        func complete(requestID: Int, with info: AppleMusicPlaybackInfo?) {
            continuations.removeValue(forKey: requestID)?.resume(returning: info)
        }
    }

    private actor DeferredArtworkProvider {
        private var continuation: CheckedContinuation<Data?, Never>?
        private var completedArtwork: Data?
        private var isCompleted = false

        func fetch(title: String, artist: String, album: String) async -> Data? {
            if isCompleted {
                return completedArtwork
            }

            precondition(
                continuation == nil,
                "DeferredArtworkProvider supports one pending fetch"
            )
            return await withCheckedContinuation { continuation in
                self.continuation = continuation
            }
        }

        func waitUntilRequested(timeout: Duration) async -> Bool {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: timeout)

            while continuation == nil {
                guard clock.now < deadline else { return false }
                await Task.yield()
            }
            return true
        }

        func complete(with artwork: Data?) {
            isCompleted = true
            completedArtwork = artwork
            continuation?.resume(returning: artwork)
            continuation = nil
        }
    }

    func testCatalogSearchURLSafelyEncodesQueryItems() {
        let query = "Rock & Roll = Live + Remix?"
        let url = makeAppleMusicCatalogSearchURL(query: query)
        let components = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        let queryItems = Dictionary<String, String?>(
            uniqueKeysWithValues: components?.queryItems?.map { ($0.name, $0.value) } ?? []
        )

        XCTAssertEqual(queryItems["term"], query)
        XCTAssertEqual(queryItems["media"], "music")
        XCTAssertEqual(queryItems["entity"], "song")
        XCTAssertEqual(queryItems["limit"], "10")
    }

    private func catalogTrack(
        _ title: String,
        artist: String,
        album: String = "",
        seconds: Double? = nil,
        artwork: String = "https://example.com/100x100.jpg"
    ) -> ITunesTrack {
        ITunesTrack(
            trackName: title,
            artistName: artist,
            collectionName: album,
            trackTimeMillis: seconds.map { $0 * 1000 },
            artworkUrl100: artwork
        )
    }

    func testCatalogArtworkMatchRejectsUnrelatedResults() {
        let results = [
            catalogTrack("Another Song", artist: "Some Artist", album: "Voice Memos"),
            catalogTrack("Voice Memo", artist: "Different Artist", album: "Voice Memos")
        ]

        XCTAssertNil(bestAppleMusicCatalogArtworkMatch(
            in: results, title: "Voice Memo", artist: "Me", album: "Voice Memos", duration: 60))
        XCTAssertNil(bestAppleMusicCatalogArtworkMatch(
            in: results, title: "Voice Memo", artist: "", album: "", duration: 0))
    }

    func testCatalogArtworkMatchNormalizesAndPrefersAlbumThenDuration() {
        let single = catalogTrack("Héllo (Remastered 2011)", artist: "Adele & Friend", album: "Single", seconds: 200,
                                  artwork: "single")
        let albumCut = catalogTrack("Hello", artist: "ADELE", album: "25", seconds: 295, artwork: "album")
        let closest = catalogTrack("Hello - Live", artist: "Adele", album: "Live", seconds: 240, artwork: "live")

        XCTAssertEqual(bestAppleMusicCatalogArtworkMatch(
            in: [single, albumCut, closest], title: "hello", artist: "Adele", album: "25", duration: 240
        )?.artworkUrl100, "album")
        XCTAssertEqual(bestAppleMusicCatalogArtworkMatch(
            in: [single, albumCut, closest], title: "Hello", artist: "Adele", album: "Unknown", duration: 238
        )?.artworkUrl100, "live")
        XCTAssertEqual(bestAppleMusicCatalogArtworkMatch(
            in: [catalogTrack("夜曲", artist: "周杰伦", artwork: "cjk")], title: "夜曲", artist: "周杰伦", album: "",
            duration: 0
        )?.artworkUrl100, "cjk")
    }

    func testDeferredArtworkProviderWaitTimesOutWithoutRequest() async {
        let provider = DeferredArtworkProvider()

        let wasRequested = await provider.waitUntilRequested(timeout: .milliseconds(10))

        XCTAssertFalse(wasRequested)
    }

    func testOptimisticPauseIgnoresStalePlayingEventUntilPausedIsConfirmed() {
        var transition = OptimisticPlaybackTransition()
        transition.begin(expecting: false)

        XCTAssertFalse(transition.shouldApply(eventIsPlaying: true))
        XCTAssertEqual(transition.expectedState, false)
        XCTAssertTrue(transition.shouldApply(eventIsPlaying: false))
        XCTAssertNil(transition.expectedState)
    }

    func testOptimisticResumeIgnoresStalePausedEventUntilPlayingIsConfirmed() {
        var transition = OptimisticPlaybackTransition()
        transition.begin(expecting: true)

        XCTAssertFalse(transition.shouldApply(eventIsPlaying: false))
        XCTAssertEqual(transition.expectedState, true)
        XCTAssertTrue(transition.shouldApply(eventIsPlaying: true))
        XCTAssertNil(transition.expectedState)
    }

    func testManualTrackArtworkHandoffDelaysPosterBy225Milliseconds() async {
        let manager = MusicManager(startsControllerSetup: false)
        let newArtwork = NSImage(size: NSSize(width: 48, height: 48))
        let artworkPublished = expectation(description: "delayed artwork published")
        let startedAt = Date()
        var observedDelay: TimeInterval = 0
        let cancellable = manager.$albumArt.sink { artwork in
            guard artwork === newArtwork else { return }
            observedDelay = Date().timeIntervalSince(startedAt)
            artworkPublished.fulfill()
        }
        defer { manager.destroy() }

        manager.beginManualTrackArtworkHandoff()
        manager.updateAlbumArt(newAlbumArt: newArtwork)

        XCTAssertFalse(manager.albumArt === newArtwork)
        await fulfillment(of: [artworkPublished], timeout: 1)
        XCTAssertGreaterThanOrEqual(observedDelay, 0.20)
        withExtendedLifetime(cancellable) {}
    }

    func testRepeatedManualTrackHandoffPreservesPendingPosterWhenArtworkDoesNotChange() async {
        let manager = MusicManager(startsControllerSetup: false)
        let sharedArtwork = NSImage(size: NSSize(width: 48, height: 48))
        let artworkPublished = expectation(description: "pending shared artwork published")
        let cancellable = manager.$albumArt.sink { artwork in
            guard artwork === sharedArtwork else { return }
            artworkPublished.fulfill()
        }
        defer { manager.destroy() }

        manager.beginManualTrackArtworkHandoff()
        manager.updateAlbumArt(newAlbumArt: sharedArtwork)
        manager.beginManualTrackArtworkHandoff()

        await fulfillment(of: [artworkPublished], timeout: 1)
        withExtendedLifetime(cancellable) {}
    }

    func testRepeatedManualTrackHandoffPublishesOnlyNewestPoster() async {
        let manager = MusicManager(startsControllerSetup: false)
        let firstArtwork = NSImage(size: NSSize(width: 48, height: 48))
        let newestArtwork = NSImage(size: NSSize(width: 64, height: 64))
        let newestArtworkPublished = expectation(description: "newest artwork published")
        var firstArtworkWasPublished = false
        let cancellable = manager.$albumArt.sink { artwork in
            if artwork === firstArtwork {
                firstArtworkWasPublished = true
            } else if artwork === newestArtwork {
                newestArtworkPublished.fulfill()
            }
        }
        defer { manager.destroy() }

        manager.beginManualTrackArtworkHandoff()
        manager.updateAlbumArt(newAlbumArt: firstArtwork)
        manager.beginManualTrackArtworkHandoff()
        manager.updateAlbumArt(newAlbumArt: newestArtwork)

        await fulfillment(of: [newestArtworkPublished], timeout: 1)
        XCTAssertFalse(firstArtworkWasPublished)
        withExtendedLifetime(cancellable) {}
    }

    func testAutomaticTrackArtworkUpdateAppliesImmediatelyWithoutManualHandoff() {
        let manager = MusicManager(startsControllerSetup: false)
        let oldArtwork = NSImage(size: NSSize(width: 24, height: 24))
        let newArtwork = NSImage(size: NSSize(width: 32, height: 32))
        defer { manager.destroy() }

        manager.updateAlbumArt(newAlbumArt: oldArtwork)
        manager.updateAlbumArt(newAlbumArt: newArtwork)

        XCTAssertTrue(manager.albumArt === newArtwork)
    }

    func testNextTrackRefreshesPlaybackInfoWithoutWaitingForNotification() async {
        let recorder = EventRecorder()
        let controller = AppleMusicController(
            commandUpdateDelay: .zero,
            startsObservers: false,
            commandExecutor: { command in
                await recorder.record("command:\(command)")
            },
            playbackInfoProvider: {
                await recorder.record("refresh")
                return nil
            }
        )

        await controller.nextTrack()

        let events = await recorder.snapshot()
        XCTAssertEqual(events, ["command:next track", "refresh"])
    }

    func testPlaybackStatePublicationReturnsToMainActor() async {
        let statePublished = expectation(description: "playback state published on main actor")
        let controller = AppleMusicController(
            startsObservers: false,
            playbackInfoProvider: {
                AppleMusicPlaybackInfo(
                    isPlaying: true,
                    title: "Main Actor Song",
                    artist: "Main Actor Artist",
                    album: "Main Actor Album",
                    currentTime: 0,
                    duration: 180,
                    isShuffled: false,
                    repeatMode: .off,
                    artwork: Data("artwork".utf8)
                )
            }
        )
        let cancellable = controller.playbackStatePublisher
            .dropFirst()
            .sink { _ in
                XCTAssertTrue(Thread.isMainThread)
                statePublished.fulfill()
            }

        await Task.detached {
            await controller.updatePlaybackInfo()
        }.value

        await fulfillment(of: [statePublished], timeout: 1)
        withExtendedLifetime(cancellable) {}
    }

    func testPlaybackPositionIsAnchoredToWhenTheRequestWasSent() async {
        let controller = AppleMusicController(
            startsObservers: false,
            playbackInfoProvider: {
                // A slow script: the position was read before this delay.
                try? await Task.sleep(for: .milliseconds(300))
                return AppleMusicPlaybackInfo(
                    isPlaying: true,
                    title: "Anchored Song",
                    artist: "Anchored Artist",
                    album: "Anchored Album",
                    currentTime: 42,
                    duration: 180,
                    isShuffled: false,
                    repeatMode: .off,
                    artwork: nil
                )
            }
        )
        var published: PlaybackState?
        let cancellable = controller.playbackStatePublisher
            .dropFirst()
            .sink { published = $0 }

        let requestedAt = Date()
        await controller.updatePlaybackInfo()
        let appliedAt = Date()

        let state = try? XCTUnwrap(published)
        XCTAssertEqual(state?.currentTime, 42)
        if let anchor = state?.lastUpdated {
            XCTAssertLessThan(anchor.timeIntervalSince(requestedAt), 0.1)
            XCTAssertGreaterThan(appliedAt.timeIntervalSince(anchor), 0.25)
        } else {
            XCTFail("No playback state published")
        }
        withExtendedLifetime(cancellable) {}
    }

    func testOlderPlaybackRefreshCannotOverwriteNewerState() async {
        let provider = OutOfOrderPlaybackInfoProvider()
        let controller = AppleMusicController(
            startsObservers: false,
            playbackInfoProvider: { await provider.next() }
        )
        var publishedTitles: [String] = []
        let cancellable = controller.playbackStatePublisher
            .dropFirst()
            .sink { publishedTitles.append($0.title) }
        let oldInfo = AppleMusicPlaybackInfo(
            isPlaying: true,
            title: "Old Song",
            artist: "Old Artist",
            album: "Old Album",
            currentTime: 10,
            duration: 180,
            isShuffled: false,
            repeatMode: .off,
            artwork: Data("old-artwork".utf8)
        )
        let newInfo = AppleMusicPlaybackInfo(
            isPlaying: true,
            title: "New Song",
            artist: "New Artist",
            album: "New Album",
            currentTime: 0,
            duration: 180,
            isShuffled: false,
            repeatMode: .off,
            artwork: Data("new-artwork".utf8)
        )

        let olderRefresh = Task { await controller.updatePlaybackInfo() }
        await provider.waitForRequestCount(1)
        let newerRefresh = Task { await controller.updatePlaybackInfo() }
        await provider.waitForRequestCount(2)

        await provider.complete(requestID: 1, with: newInfo)
        await newerRefresh.value
        await provider.complete(requestID: 0, with: oldInfo)
        await olderRefresh.value

        XCTAssertEqual(publishedTitles, ["New Song"])
        withExtendedLifetime(cancellable) {}
    }

    func testControllerDeallocatesWhileArtworkProviderIsUnresolved() async {
        let deferredArtwork = DeferredArtworkProvider()
        var controller: AppleMusicController? = AppleMusicController(
            startsObservers: false,
            playbackInfoProvider: {
                AppleMusicPlaybackInfo(
                    isPlaying: true,
                    title: "Pending Artwork Song",
                    artist: "Pending Artwork Artist",
                    album: "Pending Artwork Album",
                    currentTime: 0,
                    duration: 180,
                    isShuffled: false,
                    repeatMode: .off,
                    artwork: nil
                )
            },
            catalogArtworkProvider: { title, artist, album in
                await deferredArtwork.fetch(title: title, artist: artist, album: album)
            }
        )
        weak var weakController = controller

        await controller?.updatePlaybackInfo()
        let artworkWasRequested = await deferredArtwork.waitUntilRequested(timeout: .seconds(1))
        XCTAssertTrue(artworkWasRequested)
        controller = nil

        XCTAssertNil(weakController)
        await deferredArtwork.complete(with: nil)
    }

    func testRefreshOfTheSameTrackKeepsCatalogArtwork() async throws {
        let catalogArtwork = Data("catalog-artwork".utf8)
        let lookups = EventRecorder()
        let controller = AppleMusicController(
            startsObservers: false,
            playbackInfoProvider: {
                AppleMusicPlaybackInfo(
                    isPlaying: true,
                    title: "Streamed Song",
                    artist: "Streamed Artist",
                    album: "Streamed Album",
                    currentTime: 10,
                    duration: 180,
                    isShuffled: false,
                    repeatMode: .off,
                    artwork: nil
                )
            },
            catalogArtworkProvider: { _, _, _ in
                await lookups.record("lookup")
                return catalogArtwork
            }
        )
        var latestArtwork: Data?
        let cancellable = controller.playbackStatePublisher.sink { latestArtwork = $0.artwork }

        await controller.updatePlaybackInfo()
        for _ in 0..<50 where latestArtwork == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(latestArtwork, catalogArtwork)

        // The follow-up reads after a notification refresh the same track.
        await controller.updatePlaybackInfo()
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(latestArtwork, catalogArtwork)
        let events = await lookups.snapshot()
        XCTAssertEqual(events, ["lookup"])
        withExtendedLifetime(cancellable) {}
    }

    func testPublishesNewTrackBeforeCatalogArtworkFinishes() async {
        let oldArtwork = Data("old-artwork".utf8)
        let newArtwork = Data("new-artwork".utf8)
        let deferredArtwork = DeferredArtworkProvider()
        let artworkPublished = expectation(description: "new artwork published")
        let playbackInfoProvider = PlaybackInfoProvider(values: [
            AppleMusicPlaybackInfo(
                isPlaying: true,
                title: "Old Song",
                artist: "Old Artist",
                album: "Old Album",
                currentTime: 30,
                duration: 180,
                isShuffled: false,
                repeatMode: .off,
                artwork: oldArtwork
            ),
            AppleMusicPlaybackInfo(
                isPlaying: true,
                title: "New Song",
                artist: "New Artist",
                album: "New Album",
                currentTime: 0,
                duration: 180,
                isShuffled: false,
                repeatMode: .off,
                artwork: nil
            )
        ])
        let controller = AppleMusicController(
            startsObservers: false,
            playbackInfoProvider: { await playbackInfoProvider.next() },
            catalogArtworkProvider: { title, artist, album in
                await deferredArtwork.fetch(title: title, artist: artist, album: album)
            }
        )
        var states: [PlaybackState] = []
        let cancellable = controller.playbackStatePublisher.sink { state in
            states.append(state)
            if state.artwork == newArtwork {
                artworkPublished.fulfill()
            }
        }

        await controller.updatePlaybackInfo()
        XCTAssertEqual(states.last?.artwork, oldArtwork)

        await controller.updatePlaybackInfo()

        XCTAssertEqual(states.last?.title, "New Song")
        XCTAssertNil(states.last?.artwork, "The previous song poster must clear before the network fallback completes")

        let artworkWasRequested = await deferredArtwork.waitUntilRequested(timeout: .seconds(1))
        XCTAssertTrue(artworkWasRequested)
        await deferredArtwork.complete(with: newArtwork)
        await fulfillment(of: [artworkPublished], timeout: 1)
        XCTAssertEqual(states.last?.artwork, newArtwork)

        withExtendedLifetime(cancellable) {}
    }

    func testRepeatedArtworkFromAnotherAlbumFallsBackToCatalog() async {
        let libraryArtwork = Data("library-artwork".utf8)
        let catalogArtwork = Data("catalog-artwork".utf8)
        let catalogPublished = expectation(description: "catalog artwork published")
        let playbackInfoProvider = PlaybackInfoProvider(values: [
            AppleMusicPlaybackInfo(
                isPlaying: true,
                title: "Library Song",
                artist: "Artist",
                album: "Library Album",
                currentTime: 0,
                duration: 180,
                isShuffled: false,
                repeatMode: .off,
                artwork: libraryArtwork
            ),
            AppleMusicPlaybackInfo(
                isPlaying: true,
                title: "Streamed Song",
                artist: "Other Artist",
                album: "Streamed Album",
                currentTime: 0,
                duration: 180,
                isShuffled: false,
                repeatMode: .off,
                artwork: libraryArtwork
            )
        ])
        let controller = AppleMusicController(
            startsObservers: false,
            playbackInfoProvider: { await playbackInfoProvider.next() },
            catalogArtworkProvider: { _, _, album in
                album == "Streamed Album" ? catalogArtwork : nil
            }
        )
        var states: [PlaybackState] = []
        let cancellable = controller.playbackStatePublisher.sink { state in
            states.append(state)
            if state.artwork == catalogArtwork {
                catalogPublished.fulfill()
            }
        }

        await controller.updatePlaybackInfo()
        XCTAssertEqual(states.last?.artwork, libraryArtwork)

        await controller.updatePlaybackInfo()
        await fulfillment(of: [catalogPublished], timeout: 1)

        let streamedStates = states.filter { $0.title == "Streamed Song" }
        XCTAssertFalse(streamedStates.isEmpty)
        XCTAssertFalse(
            streamedStates.contains { $0.artwork == libraryArtwork },
            "The previous album's poster must not be reused"
        )
        XCTAssertEqual(states.last?.artwork, catalogArtwork)
        withExtendedLifetime(cancellable) {}
    }

    // MARK: Seek hold

    private actor PlayerPositionProvider {
        private var readings: [(position: Double, isPlaying: Bool)]

        init(_ readings: [(position: Double, isPlaying: Bool)]) {
            self.readings = readings
        }

        /// The readings in turn, then the last one for every read after.
        func next() -> (position: Double, isPlaying: Bool)? {
            readings.count > 1 ? readings.removeFirst() : readings.first
        }
    }

    private func seekHoldController(
        readings: [(position: Double, isPlaying: Bool)],
        isRunning: @escaping () -> Bool = { true },
        playbackInfoProvider: @escaping () async -> AppleMusicPlaybackInfo? = { nil }
    ) -> AppleMusicController {
        let provider = PlayerPositionProvider(readings)
        return AppleMusicController(
            commandUpdateDelay: .zero,
            startsObservers: false,
            commandExecutor: { _ in },
            playbackInfoProvider: playbackInfoProvider,
            catalogArtworkProvider: { _, _, _ in nil },
            playerPositionProvider: { await provider.next() },
            isRunning: isRunning
        )
    }

    private static func songInfo(_ title: String = "Song", at position: Double) -> AppleMusicPlaybackInfo {
        AppleMusicPlaybackInfo(
            isPlaying: true, title: title, artist: "Artist", album: "Album",
            currentTime: position, duration: 300, isShuffled: false, repeatMode: .off, artwork: nil
        )
    }

    /// Full reads in turn, then the last one for every read after; the
    /// read numbered `gatedRead` (from 1) waits until it is released.
    private actor ScriptedPlaybackInfoProvider {
        private var infos: [AppleMusicPlaybackInfo]
        private let gatedRead: Int?
        private var reads = 0
        private var gate: CheckedContinuation<Void, Never>?

        init(_ infos: [AppleMusicPlaybackInfo], gatedRead: Int? = nil) {
            self.infos = infos
            self.gatedRead = gatedRead
        }

        func next() async -> AppleMusicPlaybackInfo? {
            reads += 1
            let info = infos.count > 1 ? infos.removeFirst() : infos.first
            if reads == gatedRead {
                await withCheckedContinuation { gate = $0 }
            }
            return info
        }

        func waitUntilGated() async {
            while gate == nil { await Task.yield() }
        }

        func release() {
            gate?.resume()
            gate = nil
        }
    }

    func testSeekHoldsPositionUntilMusicIsSeenPlayingFromTheTarget() async {
        let controller = seekHoldController(readings: [
            (60, true),   // Still answering with where it was.
            (30, true),   // At the target, still fetching the audio.
            (30, true),
            (30.6, true), // Playing from it.
        ])
        let released = expectation(description: "hold released")
        var states: [PlaybackState] = []
        let cancellable = controller.playbackStatePublisher
            .dropFirst()
            .sink { state in
                states.append(state)
                if state.playbackRate == 1 { released.fulfill() }
            }

        await controller.seek(to: 30)
        XCTAssertEqual(states.last?.currentTime, 30)
        XCTAssertEqual(states.last?.playbackRate, 0)

        await fulfillment(of: [released], timeout: 3)
        XCTAssertFalse(states.contains { $0.currentTime == 60 }, "The old position must not be passed on")
        XCTAssertTrue(states.dropLast().allSatisfy { $0.playbackRate == 0 })
        XCTAssertEqual(states.last?.currentTime, 30.6)
        XCTAssertEqual(states.last?.playbackRate, 1)
        withExtendedLifetime(cancellable) {}
    }

    func testSeekWhilePausedReleasesTheHoldOnTheFirstReading() async {
        let controller = seekHoldController(readings: [(30, false)])
        let released = expectation(description: "hold released")
        let cancellable = controller.playbackStatePublisher
            .dropFirst()
            .sink { state in
                guard state.playbackRate == 1 else { return }
                XCTAssertEqual(state.currentTime, 30)
                XCTAssertFalse(state.isPlaying)
                released.fulfill()
            }

        await controller.seek(to: 30)
        await fulfillment(of: [released], timeout: 1)
        withExtendedLifetime(cancellable) {}
    }

    func testSeekHoldIsReleasedWhenMusicQuits() async {
        let controller = seekHoldController(readings: [(30, true)], isRunning: { false })
        let released = expectation(description: "hold released")
        let cancellable = controller.playbackStatePublisher
            .dropFirst()
            .sink { state in
                if state.playbackRate == 1 { released.fulfill() }
            }

        await controller.seek(to: 30)
        await fulfillment(of: [released], timeout: 1)
        withExtendedLifetime(cancellable) {}
    }

    // MARK: Seek anchor

    func testReportSampledBeforeASeekDoesNotPullPlaybackBack() {
        let manager = MusicManager(startsControllerSetup: false)
        defer { manager.destroy() }
        var state = PlaybackState(bundleIdentifier: "test.player", title: "Song", artist: "Artist",
                                  album: "Album", currentTime: 60, duration: 180, lastUpdated: Date())
        manager.updateFromPlaybackState(state)
        XCTAssertEqual(manager.elapsedTime, 60)

        let clickedAt = Date()
        manager.seek(to: 10)
        XCTAssertEqual(manager.elapsedTime, 10)

        // A read that started before the click lands afterwards.
        state.currentTime = 61
        state.lastUpdated = clickedAt.addingTimeInterval(-0.1)
        manager.updateFromPlaybackState(state)
        XCTAssertEqual(manager.elapsedTime, 10)

        // The player's report of the new position goes through.
        state.currentTime = 10.2
        state.lastUpdated = Date().addingTimeInterval(0.01)
        manager.updateFromPlaybackState(state)
        XCTAssertEqual(manager.elapsedTime, 10.2)
    }

    func testDelayedArtworkDoesNotPullPlaybackBackAfterASeek() {
        let manager = MusicManager(startsControllerSetup: false)
        defer { manager.destroy() }
        var state = PlaybackState(bundleIdentifier: "com.apple.Music", title: "Song", artist: "Artist",
                                  album: "Album", currentTime: 60, duration: 180, lastUpdated: Date())
        manager.updateFromPlaybackState(state)

        manager.seek(to: 10)

        // The catalog artwork lands, republishing the position read before
        // the seek alongside it.
        state.artwork = Data("catalog-artwork".utf8)
        manager.updateFromPlaybackState(state)
        XCTAssertEqual(manager.elapsedTime, 10)
    }

    func testLateReportStillFarFromTheSeekTargetIsIgnored() {
        let manager = MusicManager(startsControllerSetup: false)
        defer { manager.destroy() }
        var state = PlaybackState(bundleIdentifier: "com.apple.Music", title: "Song", artist: "Artist",
                                  album: "Album", currentTime: 60, duration: 180, lastUpdated: Date())
        manager.updateFromPlaybackState(state)

        manager.seek(to: 10)

        // Sampled after the seek, but Music still answers with where it was.
        state.currentTime = 60.5
        state.lastUpdated = Date().addingTimeInterval(0.01)
        manager.updateFromPlaybackState(state)
        XCTAssertEqual(manager.elapsedTime, 10)
    }

    func testReportThatReachedTheSeekTargetEndsTheHold() {
        let manager = MusicManager(startsControllerSetup: false)
        defer { manager.destroy() }
        var state = PlaybackState(bundleIdentifier: "com.apple.Music", title: "Song", artist: "Artist",
                                  album: "Album", currentTime: 60, duration: 180, lastUpdated: Date())
        manager.updateFromPlaybackState(state)

        manager.seek(to: 10)

        state.currentTime = 11
        state.lastUpdated = Date().addingTimeInterval(0.01)
        manager.updateFromPlaybackState(state)
        XCTAssertEqual(manager.elapsedTime, 11)

        // The hold is over: a later report anywhere is taken as it is.
        state.currentTime = 90
        state.lastUpdated = Date().addingTimeInterval(0.02)
        manager.updateFromPlaybackState(state)
        XCTAssertEqual(manager.elapsedTime, 90)
    }

    // MARK: Seek hold against other reads

    func testFullReadThatStillFindsTheOldPositionDoesNotPullASeekBack() async {
        // Before the seek, then the seek's own read: Music still at 60.
        let infos = ScriptedPlaybackInfoProvider([Self.songInfo(at: 60), Self.songInfo(at: 60)])
        let controller = seekHoldController(
            readings: [(60, true), (10, true), (10.6, true)],
            playbackInfoProvider: { await infos.next() }
        )
        let manager = MusicManager(startsControllerSetup: false)
        defer { manager.destroy() }
        let released = expectation(description: "hold released")
        let forwarding = controller.playbackStatePublisher
            .dropFirst()
            .sink { state in
                manager.updateFromPlaybackState(state)
                if state.playbackRate == 1, state.currentTime == 10.6 { released.fulfill() }
            }
        await controller.updatePlaybackInfo()
        XCTAssertEqual(manager.elapsedTime, 60)

        var shown: [TimeInterval] = []
        let watching = manager.$elapsedTime.dropFirst().sink { shown.append($0) }
        manager.seek(to: 10)
        await controller.seek(to: 10)

        await fulfillment(of: [released], timeout: 3)
        XCTAssertFalse(shown.contains(60), "The old position must not come back: \(shown)")
        XCTAssertEqual(manager.elapsedTime, 10.6)
        XCTAssertEqual(manager.playbackRate, 1)
        withExtendedLifetime((forwarding, watching)) {}
    }

    func testEarlierSeekFinishingLateDoesNotReplaceANewerOne() async {
        // Read 2 is seek A's, held back until seek B has been made.
        let infos = ScriptedPlaybackInfoProvider(
            [Self.songInfo(at: 60), Self.songInfo(at: 30), Self.songInfo(at: 90)],
            gatedRead: 2
        )
        let controller = seekHoldController(
            readings: [(90, true), (90.6, true)],
            playbackInfoProvider: { await infos.next() }
        )
        await controller.updatePlaybackInfo()

        let released = expectation(description: "seek B released")
        var states: [PlaybackState] = []
        let cancellable = controller.playbackStatePublisher
            .dropFirst()
            .sink { state in
                states.append(state)
                if state.playbackRate == 1 { released.fulfill() }
            }

        let seekA = Task { await controller.seek(to: 30) }
        await infos.waitUntilGated()
        await controller.seek(to: 90)
        let afterB = states.count
        await infos.release()
        await seekA.value

        await fulfillment(of: [released], timeout: 3)
        XCTAssertFalse(states[afterB...].contains { $0.currentTime == 30 }, "Seek A's target must not return")
        XCTAssertEqual(states.last?.currentTime, 90.6)
        XCTAssertEqual(states.last?.playbackRate, 1)
        withExtendedLifetime(cancellable) {}
    }

    func testTrackCommandEndsASeekHold() async {
        let infos = ScriptedPlaybackInfoProvider([
            Self.songInfo(at: 60), Self.songInfo(at: 60), Self.songInfo("Next Song", at: 0),
        ])
        let controller = seekHoldController(
            readings: [(60, true)],
            playbackInfoProvider: { await infos.next() }
        )
        var latest: PlaybackState?
        let cancellable = controller.playbackStatePublisher.sink { latest = $0 }
        await controller.updatePlaybackInfo()

        await controller.seek(to: 120)
        XCTAssertEqual(latest?.playbackRate, 0)

        await controller.nextTrack()
        XCTAssertEqual(latest?.title, "Next Song")
        XCTAssertEqual(latest?.currentTime, 0)
        XCTAssertEqual(latest?.playbackRate, 1, "The new track must not start frozen")
        withExtendedLifetime(cancellable) {}
    }

    func testAnotherTrackReportedDuringASeekHoldEndsIt() async {
        let infos = ScriptedPlaybackInfoProvider([
            Self.songInfo(at: 60), Self.songInfo(at: 60), Self.songInfo("Next Song", at: 2),
        ])
        let controller = seekHoldController(
            readings: [(60, true)],
            playbackInfoProvider: { await infos.next() }
        )
        var latest: PlaybackState?
        let cancellable = controller.playbackStatePublisher.sink { latest = $0 }
        await controller.updatePlaybackInfo()

        await controller.seek(to: 120)
        XCTAssertEqual(latest?.playbackRate, 0)

        // The track ends on its own, as a notification would read it.
        await controller.updatePlaybackInfo()
        XCTAssertEqual(latest?.title, "Next Song")
        XCTAssertEqual(latest?.currentTime, 2)
        XCTAssertEqual(latest?.playbackRate, 1)
        withExtendedLifetime(cancellable) {}
    }

    func testPausedReadingAwayFromTheTargetEndsTheHoldPausedAtTheTarget() async {
        let infos = ScriptedPlaybackInfoProvider([Self.songInfo(at: 60)])
        let controller = seekHoldController(
            readings: [(60, false)],
            playbackInfoProvider: { await infos.next() }
        )
        await controller.updatePlaybackInfo()
        let released = expectation(description: "hold released")
        var final: PlaybackState?
        let cancellable = controller.playbackStatePublisher
            .dropFirst()
            .sink { state in
                guard state.playbackRate == 1 else { return }
                final = state
                released.fulfill()
            }

        await controller.seek(to: 30)
        await fulfillment(of: [released], timeout: 1)
        XCTAssertEqual(final?.currentTime, 30)
        XCTAssertEqual(final?.isPlaying, false, "Paused in Music must not run on in the notch")
        withExtendedLifetime(cancellable) {}
    }

    func testSlowFullReadDoesNotKeepTheHoldPastItsDeadline() async {
        // The seek's full read does not come back; Music never gets there.
        let infos = ScriptedPlaybackInfoProvider([Self.songInfo(at: 60)], gatedRead: 1)
        let controller = seekHoldController(
            readings: [(60, true)],
            playbackInfoProvider: { await infos.next() }
        )
        let released = expectation(description: "hold released")
        var releasedState: PlaybackState?
        let cancellable = controller.playbackStatePublisher
            .dropFirst()
            .sink { state in
                guard state.playbackRate == 1, releasedState == nil else { return }
                releasedState = state
                released.fulfill()
            }

        let startedAt = Date()
        let seek = Task { await controller.seek(to: 30) }
        await infos.waitUntilGated()
        await fulfillment(of: [released], timeout: 5.5)
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 4.8)
        XCTAssertEqual(releasedState?.currentTime, 30)

        await infos.release()
        await seek.value
        withExtendedLifetime(cancellable) {}
    }
}
