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
import Defaults
import SwiftUI

class ClipboardPanelManager: ObservableObject {
    static let shared = ClipboardPanelManager()

    /// Identifies the mouse-down event that dismissed the panel via a click in
    /// another Atoll window, so its matching mouse-up release can be suppressed
    /// from immediately toggling the panel back open.
    struct LocalDismissClick: Equatable {
        let eventNumber: Int
        let windowNumber: Int
        let buttonNumber: Int
        let expectedMouseUpType: NSEvent.EventType

        init?(mouseDownEvent event: NSEvent) {
            let mouseUpType: NSEvent.EventType
            switch event.type {
            case .leftMouseDown: mouseUpType = .leftMouseUp
            case .rightMouseDown: mouseUpType = .rightMouseUp
            case .otherMouseDown: mouseUpType = .otherMouseUp
            default: return nil
            }
            self.eventNumber = event.eventNumber
            self.windowNumber = event.windowNumber
            self.buttonNumber = event.buttonNumber
            self.expectedMouseUpType = mouseUpType
        }
    }

    private var clipboardPanel: ClipboardPanel?
    private var globalMouseDownMonitor: Any?
    private var localMouseDownMonitor: Any?
    private var appResignObserver: NSObjectProtocol?
    private var dismissingLocalClick: LocalDismissClick?

    private init() {}

    deinit {
        removeDismissMonitors()
    }

    static func shouldSuppressToggle(
        currentEvent: NSEvent?,
        dismissingClick: LocalDismissClick?
    ) -> Bool {
        guard let event = currentEvent, let click = dismissingClick else { return false }
        return event.type == click.expectedMouseUpType
            && event.eventNumber == click.eventNumber
            && event.windowNumber == click.windowNumber
            && event.buttonNumber == click.buttonNumber
    }

    func showClipboardPanel() {
        dismissingLocalClick = nil
        hideClipboardPanel() // Close any existing panel

        // Capture any recent copy/screenshot before activating Atoll, while the source
        // app is still `NSWorkspace.shared.frontmostApplication`.
        ClipboardManager.shared.checkClipboardNow()

        let opensAtPointer = Defaults[.clipboardPanelOpensAtPointer]
        let panel = ClipboardPanel()
        if opensAtPointer {
            panel.persistsPosition = false
            panel.positionNearMouse()
        } else {
            panel.positionNearNotch()
        }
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

        // A panel opened at the pointer is transient, like a menu; the
        // default floating panel stays until it is closed.
        if opensAtPointer {
            installDismissMonitors(for: panel)
        }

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
            let shouldSuppress = Self.shouldSuppressToggle(
                currentEvent: NSApp.currentEvent,
                dismissingClick: dismissingLocalClick
            )
            dismissingLocalClick = nil
            if shouldSuppress {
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
                self.dismissingLocalClick = LocalDismissClick(mouseDownEvent: event)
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
