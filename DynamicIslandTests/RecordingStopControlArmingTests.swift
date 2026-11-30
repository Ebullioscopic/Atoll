import XCTest
@testable import Atoll

final class RecordingStopControlArmingTests: XCTestCase {
    private let shownAt = Date(timeIntervalSinceReferenceDate: 1_000)

    func testPressIgnoredWhileControlIsNotShowing() {
        XCTAssertFalse(RecordingHUDPresentation.acceptsStopPress(shownAt: nil, now: shownAt))
    }

    func testPressRightAfterControlAppearsIsIgnored() {
        XCTAssertFalse(RecordingHUDPresentation.acceptsStopPress(shownAt: shownAt, now: shownAt))
        XCTAssertFalse(RecordingHUDPresentation.acceptsStopPress(shownAt: shownAt, now: shownAt.addingTimeInterval(0.15)))
    }

    func testPressAfterArmingDelayStopsRecording() {
        let armed = shownAt.addingTimeInterval(RecordingHUDPresentation.stopControlArmingDelay + 0.01)
        XCTAssertTrue(RecordingHUDPresentation.acceptsStopPress(shownAt: shownAt, now: armed))
        XCTAssertTrue(RecordingHUDPresentation.acceptsStopPress(shownAt: shownAt, now: armed.addingTimeInterval(5)))
    }
}
