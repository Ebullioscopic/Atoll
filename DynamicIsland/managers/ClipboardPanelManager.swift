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

import AppKit
import SwiftUI

class ClipboardPanelManager: ObservableObject {
    static let shared = ClipboardPanelManager()

    /// Brief guard window after a local outside click dismisses the panel so
    /// clicking the notch clipboard button to dismiss does not immediately
    /// reopen on mouse-up.
    static let localDismissToggleGuardInterval: TimeInterval = 0.25

    private var clipboardPanel: ClipboardPanel?
    private var globalMouseDownMonitor: Any?
    private var localMouseDownMonitor: Any?
    private var appResignObserver: NSObjectProtocol?
    private var lastLocalOutsideClickDismissDate: Date?

    private init() {}

    deinit {
        removeDismissMonitors()
    }

    static func shouldSuppressToggle(
        now: Date,
        lastLocalOutsideClickDismissDate: Date?,
        guardInterval: TimeInterval = localDismissToggleGuardInterval
    ) -> Bool {
        guard let lastDismiss = lastLocalOutsideClickDismissDate else { return false }
        let elapsed = now.timeIntervalSince(lastDismiss)
        return elapsed >= 0 && elapsed < guardInterval
    }

    func showClipboardPanel() {
        hideClipboardPanel() // Close any existing panel

        let panel = ClipboardPanel()
        panel.positionNearMouse()
        panel.onClosePanel = { [weak self, weak panel] in
            guard let self, self.clipboardPanel === panel else { return }
            self.removeDismissMonitors()
            self.clipboardPanel = nil
        }

        self.clipboardPanel = panel

        // Make the panel key and order front to ensure it can receive focus
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()

        // Activate the app to ensure proper focus handling
        NSApp.activate(ignoringOtherApps: true)

        installDismissMonitors(for: panel)

        // Ensure the panel becomes the key window for text input
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak panel] in
            guard let self, let panel, self.clipboardPanel === panel, panel.isVisible else { return }
            panel.makeKey()
        }
    }

    func hideClipboardPanel() {
        removeDismissMonitors()
        let panel = clipboardPanel
        clipboardPanel = nil
        panel?.onClosePanel = nil
        panel?.close()
    }

    func toggleClipboardPanel() {
        if let panel = clipboardPanel, panel.isVisible {
            hideClipboardPanel()
        } else {
            if Self.shouldSuppressToggle(
                now: Date(),
                lastLocalOutsideClickDismissDate: lastLocalOutsideClickDismissDate
            ) {
                lastLocalOutsideClickDismissDate = nil
                return
            }
            showClipboardPanel()
        }
    }

    var isPanelVisible: Bool {
        return clipboardPanel?.isVisible ?? false
    }

    private func installDismissMonitors(for panel: ClipboardPanel) {
        removeDismissMonitors()

        let mouseDownMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

        // Clicks in other applications, the desktop, menu bar, or Dock.
        globalMouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseDownMask) { [weak self] _ in
            DispatchQueue.main.async {
                self?.hideClipboardPanel()
            }
        }

        // Clicks in another window owned by Atoll (e.g. notch header or Settings).
        localMouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseDownMask) { [weak self, weak panel] event in
            guard let self, let panel else { return event }
            let isInsidePanel = event.window === panel || event.window?.parent === panel
            if !isInsidePanel {
                self.lastLocalOutsideClickDismissDate = Date()
                self.hideClipboardPanel()
            }
            return event
        }

        // Switching away to another app (e.g. Cmd+Tab or clicking another app window).
        appResignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.hideClipboardPanel()
        }
    }

    private func removeDismissMonitors() {
        if let globalMouseDownMonitor {
            NSEvent.removeMonitor(globalMouseDownMonitor)
            self.globalMouseDownMonitor = nil
        }
        if let localMouseDownMonitor {
            NSEvent.removeMonitor(localMouseDownMonitor)
            self.localMouseDownMonitor = nil
        }
        if let appResignObserver {
            NotificationCenter.default.removeObserver(appResignObserver)
            self.appResignObserver = nil
        }
    }
}
