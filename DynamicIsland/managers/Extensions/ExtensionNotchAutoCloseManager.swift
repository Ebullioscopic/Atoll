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

import Foundation

extension Notification.Name {
    /// Posted when the last extension hold is released, so an open notch the
    /// cursor has already left can close the way a hover exit would have.
    static let extensionNotchAutoCloseHoldsDidEnd = Notification.Name("com.ebullioscopic.extensionNotchAutoCloseHoldsDidEnd")
}

/// Keeps the open notch from closing on hover exit while an extension shows UI
/// outside it — typically a native menu popped from a button in its notch tab.
/// Without this, moving the cursor onto the menu leaves the notch's hit area
/// and the notch closes under the menu.
///
/// The open notch closes almost only on hover exit, so a hold that is never
/// released leaves it hanging open. A hold therefore ends on its own: it is
/// released explicitly, when its notch experience goes away, when the RPC
/// connection that took it closes, when the notch closes for any reason, and
/// after `maxHoldDuration` at the latest. Holds are global, like the other
/// auto-close suppressors in `ContentView.shouldPreventAutoClose()`: they apply
/// to every open notch, and closing any notch clears them.
@MainActor
final class ExtensionNotchAutoCloseManager {
    static let shared = ExtensionNotchAutoCloseManager()

    struct Hold: Hashable {
        let connectionID: UUID
        let bundleIdentifier: String
        let experienceID: String
    }

    /// Long enough for any menu; a client keeping one open longer can take the hold again.
    let maxHoldDuration: Duration

    private(set) var isSuppressingAutoClose = false

    /// View models whose notch is open, reported by `DynamicIslandViewModel`.
    /// Weak, so a display that goes away while its notch is open does not count.
    private let openNotches = NSHashTable<AnyObject>.weakObjects()

    /// A hold is only accepted while some notch is open.
    var isAnyNotchOpen: Bool { !openNotches.allObjects.isEmpty }

    /// Each hold with the task that releases it once `maxHoldDuration` is up.
    private var holds: [Hold: Task<Void, Never>] = [:] {
        didSet {
            let suppressing = !holds.isEmpty
            guard suppressing != isSuppressingAutoClose else { return }
            isSuppressingAutoClose = suppressing
            if !suppressing {
                NotificationCenter.default.post(name: .extensionNotchAutoCloseHoldsDidEnd, object: nil)
            }
        }
    }

    init(maxHoldDuration: Duration = .seconds(120)) {
        self.maxHoldDuration = maxHoldDuration
    }

    func setHold(_ active: Bool, _ hold: Hold) {
        holds[hold]?.cancel()
        guard active else {
            holds[hold] = nil
            return
        }
        let duration = maxHoldDuration
        holds[hold] = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.release { $0 == hold }
        }
    }

    func releaseHolds(connectionID: UUID) {
        release { $0.connectionID == connectionID }
    }

    func releaseHolds(bundleIdentifier: String, experienceID: String? = nil) {
        release { $0.bundleIdentifier == bundleIdentifier && (experienceID == nil || $0.experienceID == experienceID) }
    }

    /// Experiences were replaced wholesale (a snapshot from another process): drop holds whose experience is gone.
    func releaseHolds(keepingExperiences experiences: [(bundleIdentifier: String, experienceID: String)]) {
        release { hold in
            !experiences.contains { $0.bundleIdentifier == hold.bundleIdentifier && $0.experienceID == hold.experienceID }
        }
    }

    func notchDidOpen(_ notch: AnyObject) {
        openNotches.add(notch)
    }

    /// An open notch closed, or its window was torn down while open: holds belong
    /// to the session that just ended. Another display's notch whose exit a hold
    /// deferred re-checks the cursor on the notification, like after an explicit
    /// release. A notch that was not open changes nothing.
    func notchDidClose(_ notch: AnyObject) {
        guard openNotches.contains(notch) else { return }
        openNotches.remove(notch)
        release { _ in true }
    }

    private func release(where matches: (Hold) -> Bool) {
        let ended = holds.keys.filter(matches)
        guard !ended.isEmpty else { return }
        var remaining = holds
        for hold in ended {
            remaining.removeValue(forKey: hold)?.cancel()
        }
        holds = remaining
    }
}
