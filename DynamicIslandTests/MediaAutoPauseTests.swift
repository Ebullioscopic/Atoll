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

/// Auto-pause: when the music pauses for another app, when it comes back, and
/// when it is left to the user. Time is passed in by hand.
final class MediaAutoPauseTests: XCTestCase {
    private let whatsApp = "net.whatsapp.WhatsApp"
    private let browser = "app.zen-browser.zen"

    /// Music playing, watch just started, nothing sounding, at t = 0.
    private func playingMachine() -> MediaAutoPauseMachine {
        var machine = MediaAutoPauseMachine()
        machine.reset(musicPlaying: true, sounding: [])
        return machine
    }

    /// Runs the machine's deadlines up to `time`, as the manager's timer
    /// would, collecting the effects.
    private func advance(_ machine: inout MediaAutoPauseMachine, to time: TimeInterval) -> [MediaAutoPauseMachine.Effect] {
        var effects: [MediaAutoPauseMachine.Effect] = []
        var ticks = 0
        while let deadline = machine.nextDeadline, deadline <= time, ticks < 20 {
            effects += machine.tick(at: deadline)
            ticks += 1
        }
        effects += machine.tick(at: time)
        return effects
    }

    /// Paused for WhatsApp at t = 1, and the pause confirmed by the player.
    private func heldMachine() -> MediaAutoPauseMachine {
        var machine = playingMachine()
        XCTAssertEqual(machine.soundingChanged([whatsApp], at: 0), [])
        XCTAssertEqual(advance(&machine, to: 1), [.pause])
        XCTAssertEqual(machine.musicPlaybackChanged(false, at: 1.1), [])
        return machine
    }

    // MARK: - Pausing

    func testPausesAfterTheTriggerSoundsForTheMinimumDuration() {
        var machine = playingMachine()
        XCTAssertEqual(machine.soundingChanged([whatsApp], at: 0), [])
        XCTAssertEqual(machine.nextDeadline, MediaAutoPause.minimumTriggerDuration)
        XCTAssertEqual(machine.tick(at: 0.99), [])
        XCTAssertEqual(machine.tick(at: 1.0), [.pause])
        XCTAssertEqual(machine.holdingTrigger, whatsApp)
    }

    func testShortSoundDoesNotPause() {
        var machine = playingMachine()
        _ = machine.soundingChanged([whatsApp], at: 0)
        XCTAssertEqual(machine.soundingChanged([], at: 0.4), [])
        XCTAssertNil(machine.nextDeadline)
        XCTAssertEqual(advance(&machine, to: 5), [])
        XCTAssertFalse(machine.isHolding)
    }

    func testRestartingTheSoundRestartsTheMinimum() {
        var machine = playingMachine()
        _ = machine.soundingChanged([whatsApp], at: 0)
        _ = machine.soundingChanged([], at: 0.6)
        _ = machine.soundingChanged([whatsApp], at: 0.8)
        XCTAssertEqual(machine.tick(at: 1.5), [])
        XCTAssertEqual(machine.tick(at: 1.85), [.pause])
    }

    func testDoesNotPauseWhenTheMusicIsNotPlaying() {
        var machine = MediaAutoPauseMachine()
        machine.reset(musicPlaying: false, sounding: [])
        _ = machine.soundingChanged([whatsApp], at: 0)
        XCTAssertNil(machine.nextDeadline)
        XCTAssertEqual(advance(&machine, to: 5), [])
    }

    func testTriggerAlreadySoundingWhenWatchStartsNeverPauses() {
        var machine = MediaAutoPauseMachine()
        machine.reset(musicPlaying: true, sounding: [whatsApp])
        XCTAssertNil(machine.nextDeadline)
        XCTAssertEqual(advance(&machine, to: 10), [])
    }

    func testTriggerStartedBeforeTheMusicDoesNotPauseWhenMusicStarts() {
        var machine = MediaAutoPauseMachine()
        machine.reset(musicPlaying: false, sounding: [])
        _ = machine.soundingChanged([whatsApp], at: 0)
        XCTAssertEqual(machine.musicPlaybackChanged(true, at: 2), [])
        XCTAssertEqual(advance(&machine, to: 10), [])
    }

    func testUserPausingDuringTheMinimumCancelsAndPlayingAgainDoesNotRearm() {
        var machine = playingMachine()
        _ = machine.soundingChanged([whatsApp], at: 0)
        XCTAssertEqual(machine.musicPlaybackChanged(false, at: 0.5), [])
        XCTAssertEqual(machine.musicPlaybackChanged(true, at: 0.7), [])
        XCTAssertEqual(advance(&machine, to: 5), [])
    }

    func testEarliestTriggerIsTheOneNamed() {
        var machine = playingMachine()
        _ = machine.soundingChanged([browser], at: 0)
        _ = machine.soundingChanged([browser, whatsApp], at: 0.5)
        XCTAssertEqual(advance(&machine, to: 2), [.pause])
        XCTAssertEqual(machine.holdingTrigger, browser)
    }

    // MARK: - Resuming

    func testResumesAfterTheGracePeriodOfSilence() {
        var machine = heldMachine()
        XCTAssertEqual(machine.soundingChanged([], at: 6), [])
        XCTAssertEqual(machine.nextDeadline, 6 + MediaAutoPause.resumeGracePeriod)
        XCTAssertEqual(machine.tick(at: 7.7), [])
        XCTAssertEqual(machine.tick(at: 7.75), [.resume])
        XCTAssertFalse(machine.isHolding)
    }

    func testSecondMessageWithinTheGracePeriodKeepsTheMusicPaused() {
        var machine = heldMachine()
        _ = machine.soundingChanged([], at: 6)
        XCTAssertEqual(machine.soundingChanged([whatsApp], at: 7), [])
        XCTAssertNil(machine.nextDeadline)
        XCTAssertEqual(advance(&machine, to: 9), [])
        _ = machine.soundingChanged([], at: 12)
        XCTAssertEqual(advance(&machine, to: 14), [.resume])
    }

    func testAnotherTriggerStartingDuringTheHoldAlsoKeepsItPaused() {
        var machine = heldMachine()
        _ = machine.soundingChanged([whatsApp, browser], at: 3)
        _ = machine.soundingChanged([browser], at: 4)
        XCTAssertEqual(advance(&machine, to: 8), [])
        _ = machine.soundingChanged([], at: 8)
        XCTAssertEqual(advance(&machine, to: 10), [.resume])
    }

    func testTriggerSoundingBeforeTheHoldDoesNotBlockTheResume() {
        var machine = MediaAutoPauseMachine()
        // The browser was already playing a video when the watch started.
        machine.reset(musicPlaying: true, sounding: [browser])
        _ = machine.soundingChanged([browser, whatsApp], at: 0)
        XCTAssertEqual(advance(&machine, to: 1), [.pause])
        _ = machine.musicPlaybackChanged(false, at: 1.1)
        _ = machine.soundingChanged([browser], at: 5)
        XCTAssertEqual(advance(&machine, to: 7), [.resume])
    }

    func testNoResumeWhenThePauseNeverLanded() {
        var machine = playingMachine()
        _ = machine.soundingChanged([whatsApp], at: 0)
        XCTAssertEqual(advance(&machine, to: 1), [.pause])
        // The player still reports playing: its update is late, or the pause failed.
        XCTAssertEqual(machine.musicPlaybackChanged(true, at: 1.2), [])
        XCTAssertTrue(machine.isHolding)
        _ = machine.soundingChanged([], at: 4)
        XCTAssertEqual(advance(&machine, to: 8), [])
        XCTAssertFalse(machine.isHolding)
    }

    // MARK: - Handing back to the user

    func testPlayingDuringTheHoldCancelsTheResume() {
        var machine = heldMachine()
        XCTAssertEqual(machine.musicPlaybackChanged(true, at: 3), [])
        XCTAssertFalse(machine.isHolding)
        _ = machine.soundingChanged([], at: 5)
        XCTAssertEqual(advance(&machine, to: 10), [])
    }

    func testPlayingOverAStillSoundingTriggerDoesNotPauseAgain() {
        var machine = heldMachine()
        _ = machine.musicPlaybackChanged(true, at: 3)
        XCTAssertNil(machine.nextDeadline)
        XCTAssertEqual(advance(&machine, to: 10), [])
    }

    func testUserCommandDuringTheHoldCancelsTheResume() {
        var machine = heldMachine()
        machine.userIntervened()
        XCTAssertFalse(machine.isHolding)
        _ = machine.soundingChanged([], at: 5)
        XCTAssertEqual(advance(&machine, to: 10), [])
    }

    func testUserCommandWhileIdleChangesNothing() {
        var machine = playingMachine()
        _ = machine.soundingChanged([whatsApp], at: 0)
        machine.userIntervened()
        XCTAssertEqual(advance(&machine, to: 1), [.pause])
    }

    func testCancelDropsTheHoldWithoutResuming() {
        var machine = heldMachine()
        machine.cancel()
        XCTAssertNil(machine.holdingTrigger)
        _ = machine.soundingChanged([], at: 5)
        XCTAssertEqual(advance(&machine, to: 10), [])
    }

    func testANewMessageAfterTheResumePausesAgain() {
        var machine = heldMachine()
        _ = machine.soundingChanged([], at: 6)
        XCTAssertEqual(advance(&machine, to: 8), [.resume])
        _ = machine.musicPlaybackChanged(true, at: 8.2)
        _ = machine.soundingChanged([whatsApp], at: 20)
        XCTAssertEqual(advance(&machine, to: 21), [.pause])
    }

    // MARK: - Target and triggers

    func testTargetIsThePinnedApp() {
        XCTAssertEqual(MediaAutoPause.target(pinned: .spotify, active: .spotify), .spotify)
    }

    func testPinWhoseControllerIsNotActiveHasNoTarget() {
        XCTAssertNil(MediaAutoPause.target(pinned: .spotify, active: .nowPlaying))
    }

    func testWithoutAPinTheActiveSourceCountsOnlyWhenItAddressesItsApp() {
        XCTAssertEqual(MediaAutoPause.target(pinned: nil, active: .youtubeMusic), .youtubeMusic)
        XCTAssertEqual(MediaAutoPause.target(pinned: nil, active: .appleMusic), .appleMusic)
        XCTAssertNil(MediaAutoPause.target(pinned: nil, active: .nowPlaying))
        XCTAssertNil(MediaAutoPause.target(pinned: nil, active: .tidal))
        XCTAssertNil(MediaAutoPause.target(pinned: nil, active: nil))
    }

    func testHelperProcessesBelongToTheirApp() {
        let triggers = ["com.google.Chrome", whatsApp]
        XCTAssertEqual(
            MediaAutoPause.trigger(forProcessBundleIdentifier: "com.google.Chrome.helper", triggers: triggers, excluding: nil),
            "com.google.Chrome"
        )
        XCTAssertEqual(
            MediaAutoPause.trigger(forProcessBundleIdentifier: whatsApp, triggers: triggers, excluding: nil),
            whatsApp
        )
        XCTAssertNil(
            MediaAutoPause.trigger(forProcessBundleIdentifier: "com.google.Chromebook", triggers: triggers, excluding: nil)
        )
    }

    func testTheTargetNeverTriggersItself() {
        let youTubeMusic = "com.github.th-ch.youtube-music"
        XCTAssertNil(
            MediaAutoPause.trigger(
                forProcessBundleIdentifier: "com.github.th-ch.youtube-music.helper",
                triggers: [youTubeMusic],
                excluding: youTubeMusic
            )
        )
    }

    func testTheMostSpecificTriggerWins() {
        XCTAssertEqual(
            MediaAutoPause.trigger(
                forProcessBundleIdentifier: "com.foo.bar.helper",
                triggers: ["com.foo", "com.foo.bar"],
                excluding: nil
            ),
            "com.foo.bar"
        )
    }

    func testOnlyATitleChangeIsANewTrack() {
        XCTAssertTrue(MediaAutoPause.isNewTrack(title: "Next Song", previousTitle: "Song"))
        XCTAssertFalse(MediaAutoPause.isNewTrack(title: "Song", previousTitle: "Song"))
        XCTAssertFalse(MediaAutoPause.isNewTrack(title: "", previousTitle: "Song"))
        XCTAssertFalse(MediaAutoPause.isNewTrack(title: "Song", previousTitle: nil))
    }

    func testUneditedListSuggestsInstalledWhatsAppOnly() {
        XCTAssertEqual(
            MediaAutoPause.effectiveTriggers(stored: nil, isInstalled: { $0 == "net.whatsapp.WhatsApp" }),
            ["net.whatsapp.WhatsApp"]
        )
        XCTAssertEqual(MediaAutoPause.effectiveTriggers(stored: nil, isInstalled: { _ in false }), [])
        XCTAssertEqual(MediaAutoPause.effectiveTriggers(stored: [], isInstalled: { _ in true }), [])
        XCTAssertEqual(MediaAutoPause.effectiveTriggers(stored: [browser], isInstalled: { _ in true }), [browser])
    }
}
