/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import XCTest
@testable import Atoll

/// Which tab the notch opens to, and which tabs treat themselves as the player.
final class NotchTabRoutingTests: XCTestCase {
    private let allTabs = StandardNotchTabAvailability(
        nowPlaying: true, shelf: true, timer: true,
        stats: true, llmUsage: true, notes: true, terminal: true
    ).available

    // MARK: - Home

    func testHomeIsAvailableWithEveryOtherTabOff() {
        let none = StandardNotchTabAvailability(
            nowPlaying: false, shelf: false, timer: false,
            stats: false, llmUsage: false, notes: false, terminal: false
        ).available
        XCTAssertEqual(none, [.home])
    }

    // MARK: - Automatic

    func testAutomaticOpensNowPlayingWhileMusicPlays() {
        XCTAssertEqual(NotchOpenDestination.automaticTab(isPlaying: true, available: allTabs), .nowPlaying)
    }

    func testAutomaticOpensHomeWhenNothingPlays() {
        XCTAssertEqual(NotchOpenDestination.automaticTab(isPlaying: false, available: allTabs), .home)
    }

    func testAutomaticFallsBackToHomeWithoutMediaControls() {
        let available = allTabs.filter { $0 != .nowPlaying }
        XCTAssertEqual(NotchOpenDestination.automaticTab(isPlaying: true, available: available), .home)
    }


    // MARK: - Fixed destinations

    func testNowPlayingFollowsHomeInTabOrder() {
        XCTAssertEqual(Array(allTabs.prefix(3)), [.home, .nowPlaying, .shelf])
    }

    func testFixedNowPlayingOpensItselfOrFallsBackToHome() {
        XCTAssertEqual(NotchOpenDestination.nowPlaying.resolved(available: allTabs), .nowPlaying)
        let available = allTabs.filter { $0 != .nowPlaying }
        XCTAssertEqual(NotchOpenDestination.nowPlaying.resolved(available: available), .home)
    }

    func testAFixedTabThatIsOffOpensHome() {
        let available = allTabs.filter { $0 != .shelf }
        XCTAssertEqual(NotchOpenDestination.shelf.resolved(available: available), .home)
        XCTAssertEqual(NotchOpenDestination.home.resolved(available: available), .home)
    }

    func testStoredNowPlayingPreferenceRoundTrips() {
        XCTAssertEqual(NotchOpenDestination.selected("nowPlaying", rememberLast: false), .nowPlaying)
    }

    func testEveryTabMapsToItsNotchView() {
        for destination in NotchOpenDestination.allCases {
            if destination.isFixed {
                XCTAssertNotNil(destination.notchView, "\(destination)")
            } else {
                XCTAssertNil(destination.notchView, "\(destination)")
            }
        }
        XCTAssertEqual(NotchOpenDestination.nowPlaying.notchView, .nowPlaying)
        XCTAssertEqual(NotchOpenDestination.home.notchView, .home)
    }

    // MARK: - The player

    func testOnlyNowPlayingAndMinimalisticHomeShowThePlayer() {
        XCTAssertTrue(NotchViews.nowPlaying.showsMusicPlayer(isMinimalistic: false))
        XCTAssertFalse(NotchViews.home.showsMusicPlayer(isMinimalistic: false))
        XCTAssertTrue(NotchViews.home.showsMusicPlayer(isMinimalistic: true))
        XCTAssertFalse(NotchViews.shelf.showsMusicPlayer(isMinimalistic: false))
        XCTAssertFalse(NotchViews.shelf.showsMusicPlayer(isMinimalistic: true))
    }

    func testArrowKeySeekTakesTheKeyboardOnlyOnThePlayer() {
        XCTAssertTrue(notchTabTakesKeyboardInput(.nowPlaying, arrowKeySeekEnabled: true, isMinimalistic: false))
        XCTAssertFalse(notchTabTakesKeyboardInput(.nowPlaying, arrowKeySeekEnabled: false, isMinimalistic: false))
        XCTAssertFalse(notchTabTakesKeyboardInput(.home, arrowKeySeekEnabled: true, isMinimalistic: false))
        XCTAssertTrue(notchTabTakesKeyboardInput(.home, arrowKeySeekEnabled: true, isMinimalistic: true))
    }

    func testThePlayerFitsTheNarrowestOpenNotch() {
        // Now Playing asks for no width of its own; this keeps that true.
        XCTAssertLessThanOrEqual(nowPlayingContentMinimumWidth, recommendedMinimumNotchWidth(forTabCount: 1))
    }

    func testHomeColumnsFitTheNarrowestOpenNotch() {
        // The date and month columns leave the third column its minimum on
        // the narrowest notch, so Home asks for no width of its own either.
        XCTAssertLessThanOrEqual(homeContentMinimumWidth, recommendedMinimumNotchWidth(forTabCount: 1))
        // 160 + 160 + two separators with their gaps + 192, inside 39pt of
        // padding a side: exactly the narrowest notch, 640pt.
        XCTAssertEqual(homeContentMinimumWidth, 640)
    }

    func testThePlayerKeepsItsMinimumWidthBesideTheMixer() {
        // The mixer column comes out of the room beside the player, not out of
        // a wider notch: with it, Now Playing still fits the narrowest notch.
        XCTAssertLessThanOrEqual(nowPlayingWithMixerContentMinimumWidth, recommendedMinimumNotchWidth(forTabCount: 1))
    }
}
