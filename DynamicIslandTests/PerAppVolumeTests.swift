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
import XCTest
@testable import Atoll

/// Covers the decisions the per-app volume feature makes before it touches
/// CoreAudio: which apps get a tap, what gain that tap runs at, how helper
/// processes are folded into the app the user recognises, and the row order.
final class PerAppVolumeTests: XCTestCase {

    // MARK: - needsTap

    func testAppAtFullVolumeAndUnmutedIsNotTapped() {
        // The whole point of the check: Atoll must not insert itself into the
        // audio path of every app on the Mac just to list it.
        XCTAssertFalse(PerAppVolumeManager.needsTap(volume: 1.0, isMuted: false))
    }

    func testAnyAdjustmentRequiresATap() {
        XCTAssertTrue(PerAppVolumeManager.needsTap(volume: 0.5, isMuted: false))
        XCTAssertTrue(PerAppVolumeManager.needsTap(volume: 0.0, isMuted: false))
        XCTAssertTrue(PerAppVolumeManager.needsTap(volume: 1.0, isMuted: true))
    }

    func testOutOfRangeVolumesClampBeforeTheTapDecision() {
        // A stored 1.4 would otherwise read as "adjusted" forever, holding a
        // tap that applies a gain of exactly 1.
        XCTAssertFalse(PerAppVolumeManager.needsTap(volume: 1.4, isMuted: false))
        XCTAssertTrue(PerAppVolumeManager.needsTap(volume: -0.2, isMuted: false))
    }

    // MARK: - effectiveGain

    func testGainFollowsVolumeWhenUnmuted() {
        XCTAssertEqual(PerAppVolumeManager.effectiveGain(volume: 0.25, isMuted: false), 0.25)
        XCTAssertEqual(PerAppVolumeManager.effectiveGain(volume: 1.0, isMuted: false), 1.0)
    }

    func testMuteWinsOverTheSlider() {
        // Changing the level of a muted app must not make it audible again.
        XCTAssertEqual(PerAppVolumeManager.effectiveGain(volume: 0.8, isMuted: true), 0)
    }

    func testGainIsClamped() {
        XCTAssertEqual(PerAppVolumeManager.effectiveGain(volume: 3.0, isMuted: false), 1.0)
        XCTAssertEqual(PerAppVolumeManager.effectiveGain(volume: -1.0, isMuted: false), 0.0)
    }

    // MARK: - percentLabel

    func testPercentLabelRoundsToWholePercent() {
        XCTAssertEqual(PerAppVolumeManager.percentLabel(0), "0%")
        XCTAssertEqual(PerAppVolumeManager.percentLabel(0.5), "50%")
        XCTAssertEqual(PerAppVolumeManager.percentLabel(0.333), "33%")
        XCTAssertEqual(PerAppVolumeManager.percentLabel(1), "100%")
    }

    // MARK: - canonicalBundleIdentifier

    func testRunningAppKeepsItsOwnIdentifier() {
        XCTAssertEqual(
            PerAppVolumeManager.canonicalBundleIdentifier("com.spotify.client", among: ["com.spotify.client"]),
            "com.spotify.client"
        )
    }

    func testHelperProcessRollsUpToItsParentApp() {
        // CoreAudio reports TIDAL's audio under the player helper, which is not
        // an app the user would recognise in a list.
        XCTAssertEqual(
            PerAppVolumeManager.canonicalBundleIdentifier(
                "com.tidal.desktop.player",
                among: ["com.tidal.desktop"]
            ),
            "com.tidal.desktop"
        )
    }

    func testLongestRunningAncestorWins() {
        XCTAssertEqual(
            PerAppVolumeManager.canonicalBundleIdentifier(
                "com.foo.bar.helper.renderer",
                among: ["com.foo", "com.foo.bar"]
            ),
            "com.foo.bar"
        )
    }

    func testUnknownProcessKeepsItsOwnIdentifier() {
        XCTAssertEqual(
            PerAppVolumeManager.canonicalBundleIdentifier("com.unknown.thing", among: []),
            "com.unknown.thing"
        )
    }

    func testSingleComponentIdentifierIsLeftAlone() {
        // The roll-up loop must not run itself down to an empty string.
        XCTAssertEqual(PerAppVolumeManager.canonicalBundleIdentifier("coreaudiod", among: []), "coreaudiod")
    }

    // MARK: - sorting

    func testPlayingAppsSortAboveEverythingElse() {
        let apps = [
            makeApp("com.b", name: "Bravo", isPlaying: false),
            makeApp("com.a", name: "Alpha", isPlaying: true)
        ]

        let sorted = PerAppVolumeManager.sorted(apps, adjusted: { _ in false })
        XCTAssertEqual(sorted.map(\.bundleIdentifier), ["com.a", "com.b"])
    }

    func testAdjustedAppsSortAboveUntouchedOnes() {
        let apps = [
            makeApp("com.a", name: "Alpha", isPlaying: false),
            makeApp("com.z", name: "Zulu", isPlaying: false)
        ]

        // Alphabetical order would put Alpha first; the adjustment overrides it.
        let sorted = PerAppVolumeManager.sorted(apps, adjusted: { $0 == "com.z" })
        XCTAssertEqual(sorted.map(\.bundleIdentifier), ["com.z", "com.a"])
    }

    func testOtherwiseAppsSortByName() {
        let apps = [
            makeApp("com.c", name: "Charlie", isPlaying: false),
            makeApp("com.a", name: "alpha", isPlaying: false),
            makeApp("com.b", name: "Bravo", isPlaying: false)
        ]

        let sorted = PerAppVolumeManager.sorted(apps, adjusted: { _ in false })
        XCTAssertEqual(sorted.map(\.name), ["alpha", "Bravo", "Charlie"])
    }

    // MARK: - Now Playing mixer

    func testMixerListsPlayingAndAdjustedAppsOnly() {
        let apps = [
            makeApp("com.playing", name: "Playing", isPlaying: true),
            makeApp("com.adjusted", name: "Adjusted", isPlaying: false),
            makeApp("com.idle", name: "Idle", isPlaying: false)
        ]

        let rows = PerAppVolumeManager.mixerApps(apps, adjusted: { $0 == "com.adjusted" })
        XCTAssertEqual(rows.map(\.bundleIdentifier), ["com.playing", "com.adjusted"])
    }

    func testMixerKeepsTheOrderItIsGiven() {
        let apps = [
            makeApp("com.b", name: "Bravo", isPlaying: true),
            makeApp("com.a", name: "Alpha", isPlaying: true)
        ]

        let rows = PerAppVolumeManager.mixerApps(apps, adjusted: { _ in false })
        XCTAssertEqual(rows.map(\.bundleIdentifier), ["com.b", "com.a"])
    }

    func testMixerKeepsAnAppAlreadyOnScreenAfterItIsReset() {
        // A silent app dragged back to 100% is no longer adjusted, but must not
        // vanish from under the pointer while the column is open.
        let apps = [makeApp("com.quiet", name: "Quiet", isPlaying: false)]

        XCTAssertTrue(PerAppVolumeManager.mixerApps(apps, adjusted: { _ in false }).isEmpty)
        XCTAssertEqual(
            PerAppVolumeManager.mixerApps(apps, adjusted: { _ in false }, keeping: ["com.quiet"]).map(\.bundleIdentifier),
            ["com.quiet"]
        )
    }

    func testMixerDropsAnAppThatHasNoAudioProcessEvenIfKept() {
        let apps = [makeApp("com.here", name: "Here", isPlaying: true)]
        let rows = PerAppVolumeManager.mixerApps(apps, adjusted: { _ in true }, keeping: ["com.gone"])
        XCTAssertEqual(rows.map(\.bundleIdentifier), ["com.here"])
    }

    func testMixerLivesInNowPlayingOnlyWhereThatTabExists() {
        XCTAssertTrue(PerAppVolumeManager.mixerLivesInNowPlaying(showStandardMediaControls: true, isMinimalistic: false))
        XCTAssertFalse(PerAppVolumeManager.mixerLivesInNowPlaying(showStandardMediaControls: false, isMinimalistic: false))
        XCTAssertFalse(PerAppVolumeManager.mixerLivesInNowPlaying(showStandardMediaControls: true, isMinimalistic: true))
    }

    // MARK: - Stable order

    func testRowsKeepTheirSlotWhenPlayingStateFlips() {
        // The manager re-ranks playing apps first on every refresh; a row
        // already on screen must not move because its app paused.
        let order = ["com.a", "com.b"]
        let reRanked = [
            makeApp("com.b", name: "Bravo", isPlaying: true),
            makeApp("com.a", name: "Alpha", isPlaying: false)
        ]

        let rows = PerAppVolumeManager.stablyOrdered(reRanked, following: order)
        XCTAssertEqual(rows.map(\.bundleIdentifier), ["com.a", "com.b"])
        // The dot still follows the live state.
        XCTAssertEqual(rows.map(\.isPlaying), [false, true])
    }

    func testNewAppsJoinAtTheEndInTheOrderTheyArrive() {
        let order = ["com.b"]
        let incoming = [
            makeApp("com.z", name: "Zulu", isPlaying: true),
            makeApp("com.b", name: "Bravo", isPlaying: false),
            makeApp("com.c", name: "Charlie", isPlaying: true)
        ]

        let rows = PerAppVolumeManager.stablyOrdered(incoming, following: order)
        XCTAssertEqual(rows.map(\.bundleIdentifier), ["com.b", "com.z", "com.c"])
    }

    func testWithNoRememberedOrderTheIncomingRankingStands() {
        let incoming = [
            makeApp("com.z", name: "Zulu", isPlaying: true),
            makeApp("com.a", name: "Alpha", isPlaying: false)
        ]
        XCTAssertEqual(
            PerAppVolumeManager.stablyOrdered(incoming, following: []).map(\.bundleIdentifier),
            ["com.z", "com.a"]
        )
    }

    func testMergedOrderAppendsOnlyNewcomers() {
        XCTAssertEqual(
            PerAppVolumeManager.mergedOrder(["com.a", "com.b"], appending: ["com.b", "com.c", "com.a"]),
            ["com.a", "com.b", "com.c"]
        )
    }

    func testAnAppThatDropsOutComesBackToItsSlot() {
        // Its slot survives a refresh without it.
        var order = PerAppVolumeManager.mergedOrder([], appending: ["com.a", "com.b", "com.c"])
        order = PerAppVolumeManager.mergedOrder(order, appending: ["com.a", "com.c"])
        let rows = PerAppVolumeManager.stablyOrdered(
            [makeApp("com.c", name: "C", isPlaying: true),
             makeApp("com.b", name: "B", isPlaying: true),
             makeApp("com.a", name: "A", isPlaying: true)],
            following: order
        )
        XCTAssertEqual(rows.map(\.bundleIdentifier), ["com.a", "com.b", "com.c"])
    }

    // MARK: - Hidden apps

    func testHiddenAppsNeverShowEvenWhenPlayingAdjustedOrKept() {
        let apps = [
            makeApp("com.attenuator", name: "Attenuator", isPlaying: true),
            makeApp("com.music", name: "Music", isPlaying: true)
        ]

        let rows = PerAppVolumeManager.mixerApps(
            apps,
            adjusted: { _ in true },
            hidden: ["com.attenuator"],
            keeping: ["com.attenuator"]
        )
        XCTAssertEqual(rows.map(\.bundleIdentifier), ["com.music"])
    }

    // MARK: - Tracking with no mixer open

    func testAdjustedAppsAreFollowedOnlyWithTheFeatureOn() {
        XCTAssertFalse(PerAppVolumeManager.shouldKeepAdjustedAppsApplied(
            isEnabled: false, levels: ["com.a": 0.2], muted: ["com.b"]
        ))
        XCTAssertTrue(PerAppVolumeManager.shouldKeepAdjustedAppsApplied(
            isEnabled: true, levels: ["com.a": 0.2], muted: []
        ))
        XCTAssertTrue(PerAppVolumeManager.shouldKeepAdjustedAppsApplied(
            isEnabled: true, levels: [:], muted: ["com.b"]
        ))
    }

    func testNothingIsFollowedWithoutAnAdjustment() {
        XCTAssertFalse(PerAppVolumeManager.shouldKeepAdjustedAppsApplied(isEnabled: true, levels: [:], muted: []))
        // A stored 100% (or above) is not an adjustment.
        XCTAssertFalse(PerAppVolumeManager.shouldKeepAdjustedAppsApplied(
            isEnabled: true, levels: ["com.a": 1.0, "com.b": 1.3], muted: []
        ))
    }

    // MARK: - Published active taps (contract with the QuadCast attenuator)

    func testContractKeyNamesAreFixed() {
        XCTAssertEqual(PerAppVolumeActiveTapsPublisher.tapsKey, "perAppVolumeActiveTaps")
        XCTAssertEqual(PerAppVolumeActiveTapsPublisher.ownerPIDKey, "perAppVolumeActiveTapsOwnerPID")
    }

    func testPayloadListsOnlyRenderingTapsWithSortedUniquePIDs() {
        let payload = PerAppVolumeManager.activeTapsPayload([
            "com.google.Chrome": (isRendering: true, processIDs: [512, 101, 512]),
            "com.pending": (isRendering: false, processIDs: [77]),
            "com.nopids": (isRendering: true, processIDs: [])
        ])
        XCTAssertEqual(payload, ["com.google.Chrome": [101, 512]])
    }

    func testPublisherWritesTheContractAndOnlyOnChange() throws {
        let suite = "PerAppVolumeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // A previous run left entries behind.
        defaults.set(["com.old": [1]], forKey: PerAppVolumeActiveTapsPublisher.tapsKey)
        defaults.set(1, forKey: PerAppVolumeActiveTapsPublisher.ownerPIDKey)

        var publisher = PerAppVolumeActiveTapsPublisher(defaults: defaults, ownerPID: 4242)

        // Launch: the first publish always lands, clearing the stale set.
        XCTAssertTrue(publisher.publish([:]))
        XCTAssertEqual(readTaps(defaults), [:])
        XCTAssertEqual(defaults.integer(forKey: PerAppVolumeActiveTapsPublisher.ownerPIDKey), 4242)

        XCTAssertTrue(publisher.publish(["app.zen-browser.zen": [60056, 60060]]))
        XCTAssertEqual(readTaps(defaults), ["app.zen-browser.zen": [60056, 60060]])

        // Same content: nothing written.
        defaults.set(["sentinel": [0]], forKey: PerAppVolumeActiveTapsPublisher.tapsKey)
        XCTAssertFalse(publisher.publish(["app.zen-browser.zen": [60056, 60060]]))
        XCTAssertEqual(readTaps(defaults), ["sentinel": [0]])

        // Tap dropped: the entry goes.
        XCTAssertTrue(publisher.publish([:]))
        XCTAssertEqual(readTaps(defaults), [:])
    }

    func testAQuittingInstanceLeavesTheKeysToItsReplacement() throws {
        let suite = "PerAppVolumeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var outgoing = PerAppVolumeActiveTapsPublisher(defaults: defaults, ownerPID: 100)
        outgoing.publish(["com.a": [1]])

        // A relaunch: the new instance starts and publishes before the old one quits.
        var replacement = PerAppVolumeActiveTapsPublisher(defaults: defaults, ownerPID: 200)
        replacement.publish(["com.a": [1]])

        outgoing.isTerminating = true
        XCTAssertFalse(outgoing.publish([:]))
        XCTAssertEqual(readTaps(defaults), ["com.a": [1]])
        XCTAssertEqual(defaults.integer(forKey: PerAppVolumeActiveTapsPublisher.ownerPIDKey), 200)

        // A quitting instance that still owns the keys clears them.
        replacement.isTerminating = true
        XCTAssertTrue(replacement.publish([:]))
        XCTAssertEqual(readTaps(defaults), [:])
    }

    func testRuntimeTapKeysStayOutOfSettingsBackups() {
        XCTAssertFalse(SettingsPorter.isPortable(PerAppVolumeActiveTapsPublisher.tapsKey))
        XCTAssertFalse(SettingsPorter.isPortable(PerAppVolumeActiveTapsPublisher.ownerPIDKey))
        XCTAssertTrue(SettingsPorter.isPortable("perAppVolumeHiddenApps"))
    }

    /// Reads the key the way another process would: a plain property-list
    /// dictionary of string to array of numbers.
    private func readTaps(_ defaults: UserDefaults) -> [String: [Int]]? {
        guard let raw = defaults.dictionary(forKey: PerAppVolumeActiveTapsPublisher.tapsKey) else { return nil }
        var result: [String: [Int]] = [:]
        for (key, value) in raw {
            guard let numbers = value as? [NSNumber] else { return nil }
            result[key] = numbers.map(\.intValue)
        }
        return result
    }

    // MARK: - fallbackName

    func testFallbackNameUsesTheLastIdentifierComponent() {
        XCTAssertEqual(PerAppVolumeManager.fallbackName(for: "com.example.Widget"), "Widget")
        XCTAssertEqual(PerAppVolumeManager.fallbackName(for: "coreaudiod"), "coreaudiod")
    }

    // MARK: - Helpers

    private func makeApp(_ identifier: String, name: String, isPlaying: Bool) -> AudioApp {
        AudioApp(
            bundleIdentifier: identifier,
            name: name,
            isPlaying: isPlaying,
            processObjectIDs: [AudioObjectID(1)]
        )
    }
}
