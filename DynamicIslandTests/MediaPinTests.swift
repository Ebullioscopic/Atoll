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

import XCTest

@testable import Atoll

/// Pinning a music app: which keys the tap takes, and what the chip offers.
final class MediaPinTests: XCTestCase {
    // NX_KEYTYPE_* from IOKit's ev_keymap.h.
    private let play: Int32 = 16
    private let next: Int32 = 17
    private let previous: Int32 = 18
    private let fast: Int32 = 19
    private let rewind: Int32 = 20
    private let soundUp: Int32 = 0

    private func press(
        _ router: inout PinnedPlaybackKeyRouter,
        _ keyCode: Int32,
        down: Bool = true,
        isRepeat: Bool = false,
        pinned: Bool = true,
        ready: Bool = true
    ) -> PinnedPlaybackKeyRouter.Decision {
        router.route(
            keyCode: keyCode,
            isKeyDown: down,
            isRepeat: isRepeat,
            isPinned: pinned,
            targetAcceptsKeys: { ready }
        )
    }

    // MARK: - Key routing

    func testMapsEachPlaybackKey() {
        XCTAssertEqual(PinnedPlaybackKeyRouter.command(forKeyCode: play), .playPause)
        XCTAssertEqual(PinnedPlaybackKeyRouter.command(forKeyCode: next), .nextTrack)
        XCTAssertEqual(PinnedPlaybackKeyRouter.command(forKeyCode: fast), .nextTrack)
        XCTAssertEqual(PinnedPlaybackKeyRouter.command(forKeyCode: previous), .previousTrack)
        XCTAssertEqual(PinnedPlaybackKeyRouter.command(forKeyCode: rewind), .previousTrack)
        XCTAssertNil(PinnedPlaybackKeyRouter.command(forKeyCode: soundUp))
    }

    func testWithoutPinEveryKeyPassesUntouched() {
        var router = PinnedPlaybackKeyRouter()
        XCTAssertEqual(press(&router, play, pinned: false), .passThrough)
        XCTAssertEqual(press(&router, play, down: false, pinned: false), .passThrough)
        XCTAssertTrue(router.swallowedKeys.isEmpty)
    }

    func testWithoutPinTheTargetIsNeverAsked() {
        var router = PinnedPlaybackKeyRouter()
        var asked = false
        _ = router.route(keyCode: play, isKeyDown: true, isRepeat: false, isPinned: false) {
            asked = true
            return true
        }
        XCTAssertFalse(asked)
    }

    func testPinnedPressDispatchesAndSwallowsItsKeyUp() {
        var router = PinnedPlaybackKeyRouter()
        XCTAssertEqual(press(&router, play), .dispatch(.playPause))
        XCTAssertEqual(press(&router, play, down: false), .swallow)
        XCTAssertTrue(router.swallowedKeys.isEmpty)
    }

    func testNotRespondingTargetLeavesTheWholePressToMacOS() {
        var router = PinnedPlaybackKeyRouter()
        XCTAssertEqual(press(&router, play, ready: false), .passThrough)
        XCTAssertEqual(press(&router, play, down: false, ready: false), .passThrough)
    }

    func testHeldKeyRepeatsAreSwallowedWithoutAnotherCommand() {
        var router = PinnedPlaybackKeyRouter()
        XCTAssertEqual(press(&router, fast), .dispatch(.nextTrack))
        XCTAssertEqual(press(&router, fast, isRepeat: true), .swallow)
        XCTAssertEqual(press(&router, fast, isRepeat: true), .swallow)
        XCTAssertEqual(press(&router, fast, down: false), .swallow)
    }

    func testRepeatsOfAPassedPressPassToo() {
        var router = PinnedPlaybackKeyRouter()
        XCTAssertEqual(press(&router, fast, ready: false), .passThrough)
        // The app comes back mid-hold: the press still belongs to macOS.
        XCTAssertEqual(press(&router, fast, isRepeat: true, ready: true), .passThrough)
        XCTAssertEqual(press(&router, fast, down: false, ready: true), .passThrough)
    }

    /// Unpinning while the key is down still swallows the key-up, so the app
    /// that got the key-down from macOS never sees a stray key-up.
    func testKeyUpFollowsItsKeyDownAcrossAnUnpin() {
        var router = PinnedPlaybackKeyRouter()
        XCTAssertEqual(press(&router, next), .dispatch(.nextTrack))
        XCTAssertEqual(press(&router, next, down: false, pinned: false), .swallow)
    }

    func testOtherKeysAreLeftAlone() {
        var router = PinnedPlaybackKeyRouter()
        XCTAssertEqual(press(&router, soundUp), .passThrough)
        XCTAssertTrue(router.swallowedKeys.isEmpty)
    }

    // MARK: - Which sources can be pinned

    func testOnlyDirectlyAddressedSourcesCanBePinned() {
        let pinnable = MediaControllerType.allCases.filter(\.canBePinned)
        XCTAssertEqual(Set(pinnable), [.appleMusic, .spotify, .youtubeMusic])
    }

    func testDedicatedSourceForABundleIdentifier() {
        XCTAssertEqual(MediaControllerType.dedicated(forBundleIdentifier: "com.github.th-ch.youtube-music"), .youtubeMusic)
        XCTAssertEqual(MediaControllerType.dedicated(forBundleIdentifier: "com.spotify.client"), .spotify)
        XCTAssertEqual(MediaControllerType.dedicated(forBundleIdentifier: "com.apple.Music"), .appleMusic)
        XCTAssertNil(MediaControllerType.dedicated(forBundleIdentifier: "net.whatsapp.WhatsApp"))
    }

    // MARK: - Chip

    private func chip(
        pinned: MediaControllerType? = nil,
        active: MediaControllerType? = .nowPlaying,
        bundle: String? = nil,
        tap: Bool = true,
        ready: Bool = true
    ) -> MediaPinChipState {
        MediaPinChipState.resolve(
            pinned: pinned,
            activeSource: active,
            nowPlayingBundleIdentifier: bundle,
            keysInterceptable: tap,
            pinnedAcceptsKeys: ready
        )
    }

    func testOffersTheDedicatedActiveController() {
        XCTAssertEqual(chip(active: .youtubeMusic), .unpinned(.youtubeMusic))
    }

    func testOffersTheDedicatedControllerBehindSystemNowPlaying() {
        XCTAssertEqual(chip(active: .nowPlaying, bundle: "com.spotify.client"), .unpinned(.spotify))
    }

    func testSystemNowPlayingWithoutAControllerIsUnavailable() {
        XCTAssertEqual(chip(active: .nowPlaying, bundle: "net.whatsapp.WhatsApp"), .unavailable(.noDedicatedController))
        XCTAssertEqual(chip(active: .nowPlaying, bundle: nil), .unavailable(.noSource))
        XCTAssertEqual(chip(active: nil), .unavailable(.noSource))
    }

    func testControllersThatGoThroughMediaRemoteAreUnavailable() {
        XCTAssertEqual(chip(active: .tidal), .unavailable(.notSupported(.tidal)))
        XCTAssertEqual(chip(active: .nowPlaying, bundle: "sh.cider.genten.mac"), .unavailable(.notSupported(.cider)))
    }

    func testPinnedStatusPrecedence() {
        XCTAssertEqual(chip(pinned: .youtubeMusic, active: .youtubeMusic), .pinned(.youtubeMusic, .routed))
        XCTAssertEqual(chip(pinned: .youtubeMusic, ready: false), .pinned(.youtubeMusic, .notResponding))
        // Without the tap no key is taken at all; that is the thing to say.
        XCTAssertEqual(chip(pinned: .youtubeMusic, tap: false, ready: false), .pinned(.youtubeMusic, .needsAccessibility))
    }
}
