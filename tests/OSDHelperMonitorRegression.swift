// swiftc -parse-as-library DynamicIsland/managers/SystemOSDManager.swift tests/OSDHelperMonitorRegression.swift -o /tmp/test-osd
// Watch disposable children. No system helper, media key or device is modified.
import Foundation
import os

private struct Probe {
    var helper: OSDHelper?
    var checks = 0
    var missingHelperAttempts = 0
    var freezes = 0
    var checksAtFreeze = 0

    mutating func check() -> OSDHelper? {
        checks += 1
        return helper
    }

    mutating func freeze(_ pid: pid_t?) {
        guard let pid else {
            missingHelperAttempts += 1
            return
        }
        guard let helper else { preconditionFailure("unexpected PID") }
        precondition(helper.pid == pid && !helper.isSuspended)
        freezes += 1
        checksAtFreeze = checks
        self.helper = OSDHelper(pid: pid, isSuspended: true)
    }
}

private final class Child {
    let process = Process()
    let pipe = Pipe()
    var pid: pid_t { process.processIdentifier }

    init() throws {
        process.executableURL = URL(fileURLWithPath: "/bin/cat")
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        try process.run()
    }

    func finish() {
        pipe.fileHandleForWriting.closeFile()
        process.waitUntilExit()
    }
}

@main
struct OSDHelperMonitorRegression {
    private static func eventually(_ message: String, _ predicate: () -> Bool) async throws {
        for _ in 0..<400 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        fatalError(message)
    }

    static func main() async throws {
        let first = try Child()
        let second = try Child()
        defer { second.finish() }
        let probe = OSAllocatedUnfairLock(initialState: Probe())
        func snapshot() -> Probe { probe.withLock { $0 } }
        func running(_ pid: pid_t) {
            probe.withLock { $0.helper = OSDHelper(pid: pid, isSuspended: false) }
        }
        func start(_ monitor: OSDHelperMonitor) -> Task<Void, Never> {
            Task.detached {
                await monitor.run(lookup: { probe.withLock { $0.check() } }) { pid in
                    probe.withLock { $0.freeze(pid) }
                }
            }
        }
        func expectQuiet() async throws {
            let count = snapshot().checks
            try await Task.sleep(for: .milliseconds(1200))
            precondition(snapshot().checks == count, "idle lookup")
        }
        func stop(_ task: Task<Void, Never>) async throws {
            let drained = OSAllocatedUnfairLock(initialState: false)
            task.cancel()
            Task.detached { await task.value; drained.withLock { $0 = true } }
            try await eventually("cancelling the watcher did not drain it") { drained.withLock { $0 } }
        }

        // A helper can vanish between lookup and the exit source being armed.
        // Change the model on the very first registration check without a key.
        let race = OSAllocatedUnfairLock(initialState: 0)
        let (oldPID, newPID) = (first.pid, second.pid)
        let racingMonitor = OSDHelperMonitor()
        let racing = Task.detached {
            await racingMonitor.run(lookup: {
                race.withLock { checks in
                    checks += 1
                    return OSDHelper(pid: checks == 1 ? oldPID : newPID, isSuspended: true)
                }
            }, freeze: { _ in preconditionFailure("already suspended") })
        }
        try await eventually("missed replacement during registration") { race.withLock { $0 >= 3 } }
        try await stop(racing)

        // A media key can arrive before the consumer starts. The first retry
        // must preserve the request and the burst should cause just one attempt.
        let monitor = OSDHelperMonitor()
        for _ in 0..<100 { monitor.requestCheck() }
        let task = start(monitor)
        try await eventually("missing initial retry") { snapshot().checks >= 2 }
        precondition(snapshot().missingHelperAttempts == 1, "lost or repeated startup request")
        running(first.pid)
        try await eventually("missed delayed launch") { snapshot().freezes == 1 }
        try await eventually("missing suspension and registration checks") {
            let current = snapshot()
            return current.checks >= current.checksAtFreeze + 2
        }
        try await expectQuiet()

        // No request is sent here. The exit of the first child drives detection.
        running(second.pid)
        first.finish()
        try await eventually("missed replacement") { snapshot().freezes == 2 }
        try await eventually("replacement was not registered") {
            let current = snapshot()
            return current.checks >= current.checksAtFreeze + 2
        }
        try await expectQuiet()

        // A key burst must catch an external resume of the same PID once.
        running(second.pid)
        for _ in 0..<100 { monitor.requestCheck() }
        try await eventually("missed resume") { snapshot().freezes == 3 }
        try await eventually("resumed helper was not registered") {
            let current = snapshot()
            return current.checks >= current.checksAtFreeze + 2
        }
        try await stop(task)
        monitor.requestCheck()
        running(second.pid)
        try await expectQuiet()

        let wake = start(OSDHelperMonitor())
        try await eventually("missing wake check") { snapshot().freezes == 4 }
        try await stop(wake)
        try await expectQuiet()
        if CommandLine.arguments.contains("--expect-system-helper") {
            precondition(SystemOSDManager.osduiHelper()?.isSuspended == true)
        }
        print("PASS: startup request, delayed launch, registration, idle, exit, replacement, key burst, resume, stop and wake")
    }
}
