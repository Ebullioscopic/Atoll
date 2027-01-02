/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

import Foundation

@main
struct FocusLogRegression {
    static func main() {
        var failures: [String] = []

        func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
            if actual != expected {
                failures.append("FAIL: \(message)\n  expected: \(expected)\n  actual:   \(actual)")
            }
        }

        // 1. Turning Gaming ON via duetexpertd `semanticModeIdentifier ... starting: 1`.
        let gamingOnLine = "2026-11-28 19:00:01.123 I  duetexpertd[707:1234] [com.apple.duetexpertd.atx:general] semanticModeIdentifier: com.apple.focus.gaming, semanticType: Gaming, starting: 1"
        expectEqual(
            FocusLogLineParser.parse(gamingOnLine),
            .metadata(identifier: "com.apple.focus.gaming", name: "Gaming", isActive: true),
            "Gaming starting: 1 should activate Gaming"
        )

        // 2. Turning Gaming OFF via duetexpertd `semanticModeIdentifier ... starting: 0` (Issue #1014).
        let gamingOffLine = "2026-11-28 19:05:02.456 I  duetexpertd[707:1234] [com.apple.duetexpertd.atx:general] semanticModeIdentifier: com.apple.focus.gaming, semanticType: Gaming, starting: 0"
        expectEqual(
            FocusLogLineParser.parse(gamingOffLine),
            .deactivated(identifier: "com.apple.focus.gaming"),
            "Gaming starting: 0 must emit deactivation instead of re-emitting Gaming metadata"
        )

        // 3. Variant formatting for starting=0 / starting:0 and null/nil clear markers.
        let startingEqualsZero = "duetexpertd[707:1] semanticModeIdentifier: com.apple.focus.work starting=0"
        expectEqual(
            FocusLogLineParser.parse(startingEqualsZero),
            .deactivated(identifier: "com.apple.focus.work"),
            "starting=0 must emit deactivation"
        )

        let semanticNull = "duetexpertd[707:1] semanticModeIdentifier: (null)"
        expectEqual(
            FocusLogLineParser.parse(semanticNull),
            .deactivated(identifier: nil),
            "semanticModeIdentifier: (null) must emit deactivation"
        )

        let semanticNil = "duetexpertd[707:1] semanticModeIdentifier: nil"
        expectEqual(
            FocusLogLineParser.parse(semanticNil),
            .deactivated(identifier: nil),
            "semanticModeIdentifier: nil must emit deactivation instead of identifier 'nil'"
        )

        let activeModeEqualsNull = "donotdisturbd[607:1] activeModeIdentifier=(null)"
        expectEqual(
            FocusLogLineParser.parse(activeModeEqualsNull),
            .deactivated(identifier: nil),
            "activeModeIdentifier=(null) must emit deactivation"
        )

        let activeModeNil = "donotdisturbd[607:1] activeModeIdentifier: nil"
        expectEqual(
            FocusLogLineParser.parse(activeModeNil),
            .deactivated(identifier: nil),
            "activeModeIdentifier: nil must emit deactivation"
        )

        let assertionNull = "donotdisturbd[607:1] active mode assertion: (null)"
        expectEqual(
            FocusLogLineParser.parse(assertionNull),
            .deactivated(identifier: nil),
            "active mode assertion: (null) must emit deactivation"
        )

        // 4. Real macOS 27.3.1 donotdisturbd DNDMode line must still parse metadata and NOT falsely deactivate on `symbolDescriptor: (null)`.
        let dndModeLine = "2027-01-02 11:40:23.213 Df donotdisturbd[607:1c8d] [com.apple.donotdisturb:HearingTestTrigger] Updated assertions for hearing test trigger: mode=<DNDMode: 0x76cd139040; name: Do Not Disturb; modeIdentifier: com.apple.donotdisturb.mode.default; symbolImageName: moon.fill; tintColorName: systemIndigoColor; symbolDescriptor: (null); semanticType: 0; visibility: 0; identifier: 368C678F-78D3-427D-907B-D50A33A68C07; isPlaceHolder: NO>"
        expectEqual(
            FocusLogLineParser.parse(dndModeLine),
            .metadata(identifier: "com.apple.donotdisturb.mode.default", name: "Do Not Disturb", isActive: nil),
            "DNDMode line with symbolDescriptor: (null) must parse as metadata-only"
        )

        // 5. Real macOS 27.3.1 resolver line with `activeModeUUID: (null)` must NOT trigger deactivation.
        let resolverLine = "2027-01-02 20:35:14.837 Df donotdisturbd[607:4b3670] [com.apple.donotdisturb:Resolver] Event was resolved: resolutionReason: disabled; activeModeUUID: (null)"
        expectEqual(
            FocusLogLineParser.parse(resolverLine),
            nil,
            "Resolver line with activeModeUUID: (null) should be ignored"
        )

        // 6. `starting: 10` must not be misread as `starting: 1`.
        let startingTen = "duetexpertd[707:1] semanticModeIdentifier: com.apple.focus.gaming starting: 10"
        expectEqual(
            FocusLogLineParser.parse(startingTen),
            .metadata(identifier: "com.apple.focus.gaming", name: nil, isActive: nil),
            "starting: 10 must not match starting: 1"
        )

        // 7. Full lifecycle: Gaming ON -> Gaming OFF -> clears cached state; second mode ON -> OFF clears again.
        var tracker = FocusLogStateTracker()
        expectEqual(
            tracker.apply(FocusLogLineParser.parse(gamingOnLine)!),
            .metadata(identifier: "com.apple.focus.gaming", name: "Gaming", isActive: true),
            "Tracker should record Gaming ON"
        )
        expectEqual(
            tracker.apply(FocusLogLineParser.parse(gamingOffLine)!),
            .deactivated(identifier: "com.apple.focus.gaming"),
            "Tracker should deactivate Gaming on starting: 0"
        )
        expectEqual(tracker.lastIdentifier, nil, "Tracker must clear lastIdentifier after Gaming OFF")
        expectEqual(tracker.lastName, nil, "Tracker must clear lastName after Gaming OFF")

        let workOnLine = "duetexpertd[707:1] semanticModeIdentifier: com.apple.focus.work, starting: 1"
        let workOffLine = "duetexpertd[707:1] semanticModeIdentifier: com.apple.focus.work, starting: 0"
        expectEqual(
            tracker.apply(FocusLogLineParser.parse(workOnLine)!),
            .metadata(identifier: "com.apple.focus.work", name: nil, isActive: true),
            "Tracker should record Work ON without stale Gaming name"
        )
        expectEqual(
            tracker.apply(FocusLogLineParser.parse(workOffLine)!),
            .deactivated(identifier: "com.apple.focus.work"),
            "Tracker should deactivate Work on starting: 0"
        )
        expectEqual(tracker.lastIdentifier, nil, "Tracker must clear lastIdentifier after Work OFF")

        // 8. Out-of-order stale Gaming `starting: 0` after Work `starting: 1` must NOT clear Work.
        _ = tracker.apply(FocusLogLineParser.parse(workOnLine)!)
        expectEqual(
            tracker.apply(FocusLogLineParser.parse(gamingOffLine)!),
            nil,
            "Stale Gaming starting: 0 must not deactivate active Work mode"
        )
        expectEqual(tracker.lastIdentifier, "com.apple.focus.work", "Work identifier must remain intact")

        // 9. Switching directly to another identifier with no name must not retain the previous mode's name.
        tracker.clear()
        _ = tracker.apply(FocusLogLineParser.parse(gamingOnLine)!)
        expectEqual(
            tracker.apply(FocusLogLineParser.parse(workOnLine)!),
            .metadata(identifier: "com.apple.focus.work", name: nil, isActive: true),
            "Switching from Gaming to Work (no name) must drop stale Gaming name"
        )

        // 9b. Generic ON followed by specific OFF must clear the tracker consistently with shouldDeactivate.
        tracker.clear()
        let genericOnLine = "duetexpertd[707:1] semanticModeIdentifier: com.apple.focus, semanticType: Gaming, starting: 1"
        expectEqual(
            tracker.apply(FocusLogLineParser.parse(genericOnLine)!),
            .metadata(identifier: "com.apple.focus", name: "Gaming", isActive: true),
            "Tracker should record generic Focus ON"
        )
        expectEqual(
            tracker.apply(FocusLogLineParser.parse(gamingOffLine)!),
            .deactivated(identifier: "com.apple.focus.gaming"),
            "Specific Gaming OFF must deactivate generic com.apple.focus in tracker"
        )
        expectEqual(tracker.lastIdentifier, nil, "Tracker must clear lastIdentifier after generic ON -> specific OFF")
        expectEqual(tracker.lastName, nil, "Tracker must clear lastName after generic ON -> specific OFF")

        // 10. Manager deactivation guard for out-of-order events when tracker had nil state (e.g. startup log-initial).
        expectEqual(
            FocusLogStateTracker.shouldDeactivate(endedIdentifier: "com.apple.focus.gaming", currentIdentifier: "com.apple.focus.work"),
            false,
            "Stale Gaming end must not deactivate current Work mode"
        )
        expectEqual(
            FocusLogStateTracker.shouldDeactivate(endedIdentifier: "com.apple.focus.gaming", currentIdentifier: "com.apple.focus.gaming"),
            true,
            "Matching Gaming end must deactivate Gaming mode"
        )
        expectEqual(
            FocusLogStateTracker.shouldDeactivate(endedIdentifier: "com.apple.focus.gaming", currentIdentifier: "com.apple.donotdisturb.mode"),
            true,
            "Generic fallback DND identifier must allow specific Gaming deactivation"
        )
        expectEqual(
            FocusLogStateTracker.shouldDeactivate(endedIdentifier: "com.apple.focus.gaming", currentIdentifier: "com.apple.donotdisturb.mode.default"),
            false,
            "Explicit default DND identifier must ignore stale Gaming deactivation"
        )
        expectEqual(
            FocusLogStateTracker.shouldDeactivate(endedIdentifier: nil, currentIdentifier: "com.apple.focus.work"),
            true,
            "Unscoped null deactivation must deactivate current mode"
        )

        if !failures.isEmpty {
            for failure in failures {
                print(failure)
            }
            print("Focus log regression checks failed (\(failures.count) failure(s))")
            exit(1)
        }

        print("Focus log regression checks passed")
    }
}
