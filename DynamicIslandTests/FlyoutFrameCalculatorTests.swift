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

#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import Atoll

final class FlyoutFrameCalculatorTests: XCTestCase {

    func testPlacesFrameToRightOfNotch() {
        let screen = NSRect(x: 0, y: 0, width: 3024, height: 1964)
        let size = CGSize(width: 300, height: 100)

        let frame = FlyoutFrameCalculator.frame(
            for: size,
            screenFrame: screen,
            notchWidth: 300,
            rightWingWidth: 20,
            spacing: 12
        )

        XCTAssertEqual(frame, NSRect(x: 1694, y: 1864, width: 300, height: 100))
    }

    func testClampsFrameToRightScreenInset() {
        let screen = NSRect(x: 100, y: 50, width: 1000, height: 800)
        let size = CGSize(width: 700, height: 125)

        let frame = FlyoutFrameCalculator.frame(
            for: size,
            screenFrame: screen,
            notchWidth: 300,
            rightWingWidth: 500,
            spacing: 20
        )

        XCTAssertEqual(frame.minX, 392)
        XCTAssertEqual(frame.maxX, screen.maxX - 8)
        XCTAssertEqual(frame.minY, 725)
    }

    func testRoundsOriginAndSizeToWholePixels() {
        let screen = NSRect(x: 0.25, y: 0.5, width: 1200.5, height: 900.5)
        let size = CGSize(width: 231.49, height: 77.51)

        let frame = FlyoutFrameCalculator.frame(
            for: size,
            screenFrame: screen,
            notchWidth: 200.25,
            rightWingWidth: 10.25,
            spacing: 7.25
        )

        XCTAssertEqual(frame.origin.x, 718)
        XCTAssertEqual(frame.origin.y, 823)
        XCTAssertEqual(frame.size, CGSize(width: 231, height: 78))
    }

    func testPreservesLeftInsetWhenContentIsWiderThanUsableArea() {
        let screen = NSRect(x: 200, y: 0, width: 500, height: 400)
        let size = CGSize(width: 600, height: 90)

        let frame = FlyoutFrameCalculator.frame(
            for: size,
            screenFrame: screen,
            notchWidth: 100,
            rightWingWidth: 0,
            spacing: 8
        )

        XCTAssertEqual(frame.minX, screen.minX + 8)
        XCTAssertEqual(frame.width, 600)
    }

    private let dropSize = CGSize(width: 168, height: 32)

    private func dropProfile(_ progress: CGFloat) -> NotchDropShape.Profile {
        NotchDropShape.profile(progress: progress, size: dropSize, topCornerRadius: 6, bottomCornerRadius: 10)
    }

    func testSettledDropMatchesNotchGeometry() {
        let profile = dropProfile(1)

        XCTAssertEqual(profile.height, 32, accuracy: 0.001)
        XCTAssertEqual(profile.earRadius, 6, accuracy: 0.001)
        XCTAssertEqual(profile.neckHalfWidth, 78, accuracy: 0.001)
        XCTAssertEqual(profile.bodyHalfWidth, 78, accuracy: 0.001)
        XCTAssertEqual(profile.bottomRadiusX, 10, accuracy: 0.001)
        XCTAssertEqual(profile.bottomRadiusY, 10, accuracy: 0.001)
    }

    func testCollapsedDropDrawsNothing() {
        let rect = CGRect(origin: .zero, size: dropSize)
        XCTAssertTrue(NotchDropShape(progress: 0).path(in: rect).isEmpty)
        XCTAssertTrue(NotchDropShape(progress: -0.05).path(in: rect).isEmpty)
    }

    func testFormingDropHasNarrowNeckAboveRoundBody() {
        let profile = dropProfile(0.35)

        XCTAssertLessThan(profile.height, dropSize.height)
        XCTAssertGreaterThan(profile.height, 0)
        XCTAssertLessThan(profile.neckHalfWidth, profile.bodyHalfWidth * 0.7)
        XCTAssertLessThan(profile.bodyHalfWidth, 78)
        XCTAssertGreaterThan(profile.bottomRadiusX, 10)
    }

    func testSpringOvershootStaysInsideWindow() {
        let rect = CGRect(origin: .zero, size: dropSize)
        let bounds = NotchDropShape(progress: 1.3).path(in: rect).boundingRect

        XCTAssertGreaterThanOrEqual(bounds.minX, rect.minX)
        XCTAssertLessThanOrEqual(bounds.maxX, rect.maxX)
        XCTAssertLessThanOrEqual(bounds.maxY, rect.maxY)
    }
}
#endif
