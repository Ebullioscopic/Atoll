import XCTest
@testable import Atoll

final class ClockTimerMirrorTests: XCTestCase {
    private let id = "D06E88D0-6B73-4588-8919-4A2EF856233C"
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let formatters: [DateFormatter] = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.dateStyle = .full
        formatter.timeStyle = .full
        return [formatter]
    }()

    private func timer(_ state: String, id: String? = nil) -> String {
        "<MTMutableTimer:0x7ae31b4070 TimerID: \(id ?? self.id), Title: Tea, state:\(state), duration:300, firedDate: (null), dismissedDate: (null), sound: <MTSound:0x7ae2c29a70 toneID: system:Radial, mediaItemID: (null), vibeID: (null), volume: (null), siriContext: (null)>, timerContext: (null)>"
    }

    private func record(_ state: ClockTimerMirror.TimerState, id: String? = nil) -> ClockTimerMirror.TimerRecord {
        ClockTimerMirror.TimerRecord(identifier: id ?? self.id, state: state, title: "Tea", duration: 300)
    }

    private func at(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    // MARK: - Parsing (messages captured from mobiletimerd and Clock on macOS 27.2)

    func testParsesStateChangesFromTheDaemon() {
        let added = ClockTimerLogParser.events(from: "<MTTimerDurationManager: 0x7ae307ea00> didAddTimers (\n    \"\(timer("Running"))\"\n)", triggerDateFormatters: formatters)
        XCTAssertEqual(added, [.added(record(.running))])

        // Only the new state counts, not the "fromTimers" side.
        let updated = ClockTimerLogParser.events(from: "<MTTimerDurationManager: 0x7ae307ea00> didUpdateTimers fromTimers: (\n    \"\(timer("Running"))\"\n) toTimers: (\n    \"\(timer("Stopped"))\"\n)", triggerDateFormatters: formatters)
        XCTAssertEqual(updated, [.updated(record(.stopped))])

        XCTAssertEqual(ClockTimerLogParser.events(from: "<MTTimerScheduler: 0x7ae30bc230> next timer changed: (null)"), [.nextTimerChanged(nil)])
        XCTAssertEqual(ClockTimerLogParser.events(from: "<MTTimerManager: 0x7be0880740> notified next timer changed: \(id)"), [.nextTimerChanged(id)])
    }

    func testParsesScheduleAndTriggerDates() {
        let end = formatters[0].date(from: "Monday, November 30, 2026 at 11:20:16 PM India Standard Time")
        XCTAssertNotNil(end)

        let scheduled = ClockTimerLogParser.events(from: "<MTTimerScheduler: 0x7ae30bc230> scheduled timers: Alerts: {(\n    <MTScheduledObject:0x7ae30a3400 \(timer("Running")), Trigger: <MTTrigger: 0x7ae30a2ce0; trigger: Alert; date: \"Monday, November 30, 2026 at 11:20:16 PM India Standard Time\">>\n)}, Notifications: {(\n)}, Events: {(\n)}", triggerDateFormatters: formatters)
        XCTAssertEqual(scheduled, [.scheduled([ClockTimerMirror.TimerRecord(identifier: id, state: .running, title: "Tea", duration: 300, fireDate: end)])])

        let empty = ClockTimerLogParser.events(from: "<MTTimerScheduler: 0x7ae30bc230> scheduled timers: Alerts: {(\n)}, Notifications: {(\n)}, Events: {(\n)}")
        XCTAssertEqual(empty, [.scheduled([])])

        let trigger = ClockTimerLogParser.events(from: "\(id) has next trigger <MTTrigger: 0x7ae30a2ce0; trigger: Alert; date: \"Monday, November 30, 2026 at 11:20:16 PM India Standard Time\">", triggerDateFormatters: formatters)
        XCTAssertEqual(trigger, [.nextTrigger(identifier: id, date: end!)])
    }

    func testParsesClockUIRemainingTimeOnly() {
        XCTAssertEqual(ClockTimerLogParser.events(from: "<MTATimerViewController: 0x7bdfbd2300> remainingTime: 299.716764"), [.clockUIRemaining(299.716764)])
        XCTAssertEqual(ClockTimerLogParser.events(from: "<MTATimerCellView: 0x7bdf43d200> setRemainingTime: 294.49, duration: 300.000000, new state: 3"), [])
    }

    // MARK: - State machine

    func testStartedTimerKeepsCountingWithoutFurtherEvents() {
        var mirror = ClockTimerMirror()
        XCTAssertEqual(mirror.apply(.added(record(.running)), at: start), .changed)
        XCTAssertEqual(mirror.title, "Tea")
        XCTAssertEqual(mirror.duration, 300)

        // Clock in the background logs nothing; the countdown must still advance.
        XCTAssertEqual(mirror.remaining(at: at(120)), 180)
        XCTAssertEqual(mirror.remaining(at: at(400)), 0)
    }

    func testClockUIUpdatesOnlyResyncRealDrift() {
        var mirror = ClockTimerMirror()
        _ = mirror.apply(.added(record(.running)), at: start)

        XCTAssertEqual(mirror.apply(.clockUIRemaining(239.6), at: at(60)), .none)
        XCTAssertEqual(mirror.apply(.clockUIRemaining(230), at: at(60)), .changed)
        XCTAssertEqual(mirror.remaining(at: at(60)), 230)
    }

    func testPauseFreezesAndResumeContinuesFromWhereItPaused() {
        var mirror = ClockTimerMirror()
        _ = mirror.apply(.added(record(.running)), at: start)

        XCTAssertEqual(mirror.apply(.updated(record(.paused)), at: at(100)), .changed)
        XCTAssertEqual(mirror.remaining(at: at(500)), 200)
        XCTAssertFalse(mirror.isCountingDown)
        // Nothing is scheduled while paused; that is expected, not a stop.
        XCTAssertEqual(mirror.apply(.nextTimerChanged(nil), at: at(100)), .none)

        XCTAssertEqual(mirror.apply(.updated(record(.running)), at: at(600)), .changed)
        XCTAssertEqual(mirror.remaining(at: at(650)), 150)
        // The daemon's trigger date refines the end only when it really differs.
        XCTAssertEqual(mirror.apply(.nextTrigger(identifier: id, date: at(800.4)), at: at(600)), .none)
        XCTAssertEqual(mirror.apply(.nextTrigger(identifier: id, date: at(810)), at: at(600)), .changed)
        XCTAssertEqual(mirror.remaining(at: at(700)), 110)
    }

    func testResumeOfUnknownTimerWaitsForTheTriggerDate() {
        var mirror = ClockTimerMirror()
        XCTAssertEqual(mirror.apply(.updated(record(.running)), at: start), .none)
        XCTAssertNil(mirror.remaining(at: start))
        XCTAssertEqual(mirror.apply(.nextTrigger(identifier: id, date: at(42)), at: start), .changed)
        XCTAssertEqual(mirror.remaining(at: at(2)), 40)

        // The trigger can also be logged just before the state change.
        var early = ClockTimerMirror()
        XCTAssertEqual(early.apply(.nextTrigger(identifier: id, date: at(42)), at: start), .none)
        XCTAssertEqual(early.apply(.updated(record(.running)), at: at(0.5)), .changed)
        XCTAssertEqual(early.remaining(at: at(2)), 40)
    }

    func testStopFromClockEndsTheMirror() {
        var mirror = ClockTimerMirror()
        _ = mirror.apply(.added(record(.running)), at: start)

        XCTAssertEqual(mirror.apply(.updated(record(.stopped)), at: at(3)), .ended(completed: false))
        XCTAssertFalse(mirror.isTracking)
        XCTAssertEqual(mirror.apply(.nextTimerChanged(nil), at: at(3)), .none)
    }

    func testTimerLeavingTheScheduleSilentlyNeedsVerification() {
        var mirror = ClockTimerMirror()
        _ = mirror.apply(.added(record(.running)), at: start)

        XCTAssertEqual(mirror.apply(.nextTimerChanged(nil), at: at(10)), .needsVerification)
        XCTAssertEqual(mirror.apply(.scheduled([]), at: at(10)), .needsVerification)
        XCTAssertEqual(mirror.end(at: at(11)), .ended(completed: false))

        _ = mirror.apply(.added(record(.running)), at: start)
        XCTAssertEqual(mirror.confirmPaused(at: at(10)), .changed)
        XCTAssertEqual(mirror.remaining(at: at(99)), 290)
    }

    func testFiredTimerFinishesThenEndsAsCompleted() {
        var mirror = ClockTimerMirror()
        _ = mirror.apply(.added(record(.running)), at: start)

        XCTAssertEqual(mirror.apply(.updated(record(.fired)), at: at(300)), .changed)
        XCTAssertEqual(mirror.remaining(at: at(300)), 0)
        XCTAssertEqual(mirror.apply(.updated(record(.stopped)), at: at(304)), .ended(completed: true))
    }

    func testOtherTimersAreIgnoredWhileOursIsActive() {
        let other = "CBBFC0CE-FA94-4089-AFB2-450E325793B0"
        var mirror = ClockTimerMirror()
        _ = mirror.apply(.added(record(.running)), at: start)

        XCTAssertEqual(mirror.apply(.added(record(.running, id: other)), at: at(5)), .none)
        XCTAssertEqual(mirror.apply(.updated(record(.stopped, id: other)), at: at(6)), .none)
        XCTAssertEqual(mirror.apply(.nextTimerChanged(other), at: at(6)), .none)
        XCTAssertEqual(mirror.identifier, id)
    }

    func testRealStartThenCancelSequence() {
        // Order observed in the log: trigger and schedule are logged before the add.
        let end = at(300)
        var mirror = ClockTimerMirror()
        let fireRecord = ClockTimerMirror.TimerRecord(identifier: id, state: .running, title: "Tea", duration: 300, fireDate: end)

        XCTAssertEqual(mirror.apply(.nextTrigger(identifier: id, date: end), at: start), .none)
        XCTAssertEqual(mirror.apply(.scheduled([fireRecord]), at: start), .changed)
        XCTAssertEqual(mirror.apply(.added(record(.running)), at: at(0.02)), .none)
        XCTAssertEqual(mirror.apply(.nextTimerChanged(id), at: at(0.02)), .none)
        XCTAssertEqual(mirror.remaining(at: at(10)), 290)

        XCTAssertEqual(mirror.apply(.updated(record(.stopped)), at: at(16)), .ended(completed: false))
        XCTAssertEqual(mirror.apply(.nextTimerChanged(nil), at: at(16)), .none)
        XCTAssertEqual(mirror.apply(.scheduled([]), at: at(16)), .none)
    }
}
