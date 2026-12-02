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
import Combine
import SwiftUI

private func applyClipboardCornerMask(_ view: NSView, radius: CGFloat) {
    view.wantsLayer = true
    view.layer?.masksToBounds = true
    view.layer?.cornerRadius = radius
    view.layer?.backgroundColor = NSColor.clear.cgColor
    if #available(macOS 13.0, *) {
        view.layer?.cornerCurve = .continuous
    }
}

enum ClipboardPanelKeyAction: Equatable {
    case moveDown
    case moveUp
    case confirmSelection
    case close
}

enum ClipboardPanelNavigationDirection {
    case down
    case up
}

/// Manages keyboard selection, hover/keyboard preview dwell, and copy confirmation
/// triggers for `ClipboardPanelView` and its attached `ClipboardPreviewPanel`.
@MainActor
final class ClipboardPanelNavigationModel: ObservableObject {
    enum PreviewTrigger: Equatable {
        case hover
        case keyboard
    }

    @Published var selectedItemId: UUID?
    @Published private(set) var previewedItemId: UUID?

    private var visibleItems: [ClipboardItem] = []
    private var previewTrigger: PreviewTrigger?
    private var hoveredItemId: UUID?
    private var isPreviewPanelHovered = false
    private var pendingOpenWork: DispatchWorkItem?
    private var pendingDismissWork: DispatchWorkItem?
    private var pendingOpenItemId: UUID?
    private var pendingOpenTrigger: PreviewTrigger?
    private let copyItem: (ClipboardItem) -> Bool

    let previewOpenDelay: TimeInterval
    let previewDismissGraceDelay: TimeInterval

    init(
        previewOpenDelay: TimeInterval = ClipboardPanelMetrics.previewOpenDelay,
        previewDismissGraceDelay: TimeInterval = ClipboardPanelMetrics.previewDismissGraceDelay,
        copyItem: @escaping (ClipboardItem) -> Bool = { ClipboardManager.shared.copyToClipboard($0) }
    ) {
        self.previewOpenDelay = previewOpenDelay
        self.previewDismissGraceDelay = previewDismissGraceDelay
        self.copyItem = copyItem
    }

    var previewedItem: ClipboardItem? {
        guard let previewedItemId else { return nil }
        return visibleItems.first(where: { $0.id == previewedItemId })
    }

    func item(withId id: UUID) -> ClipboardItem? {
        visibleItems.first(where: { $0.id == id })
    }

    func updateVisibleItems(_ items: [ClipboardItem]) {
        visibleItems = items
        let validIDs = Set(items.map(\.id))

        if let selectedItemId, !validIDs.contains(selectedItemId) {
            self.selectedItemId = items.first?.id
        } else if selectedItemId == nil {
            self.selectedItemId = items.first?.id
        }

        if let hoveredItemId, !validIDs.contains(hoveredItemId) {
            self.hoveredItemId = nil
        }

        if let pendingOpenItemId, !validIDs.contains(pendingOpenItemId) {
            cancelPendingOpen()
        }

        if let previewedItemId, !validIDs.contains(previewedItemId) {
            if previewTrigger == .keyboard, let nextSelected = self.selectedItemId {
                self.previewedItemId = nextSelected
            } else {
                hidePreviewImmediately()
            }
        }
    }

    func move(_ direction: ClipboardPanelNavigationDirection) {
        let nextID = Self.nextSelectedID(
            current: selectedItemId,
            in: visibleItems.map(\.id),
            direction: direction
        )
        selectedItemId = nextID
        guard let nextID else {
            hidePreviewImmediately()
            return
        }
        requestPreview(for: nextID, trigger: .keyboard)
    }

    func setHoveredItem(_ id: UUID?) {
        if let id {
            hoveredItemId = id
            requestPreview(for: id, trigger: .hover)
        } else {
            hoveredItemId = nil
            if previewTrigger == .hover {
                cancelPendingOpen()
                if previewedItemId != nil, !isPreviewPanelHovered {
                    schedulePreviewDismiss()
                }
            }
        }
    }

    func setPreviewPanelHovered(_ hovering: Bool) {
        isPreviewPanelHovered = hovering
        if hovering {
            cancelPendingDismiss()
        } else if previewTrigger == .hover, hoveredItemId == nil, previewedItemId != nil {
            schedulePreviewDismiss()
        }
    }

    func cancelPreview() {
        cancelPendingOpen()
        cancelPendingDismiss()
        hoveredItemId = nil
        isPreviewPanelHovered = false
        previewTrigger = nil
        previewedItemId = nil
    }

    @discardableResult
    func confirmSelection() -> Bool {
        guard let selectedItemId,
              let item = visibleItems.first(where: { $0.id == selectedItemId }) else {
            return false
        }
        return copyItem(item)
    }

    private func requestPreview(for id: UUID, trigger: PreviewTrigger) {
        previewTrigger = trigger
        cancelPendingDismiss()

        // Once the preview pane is already visible, switch immediately with no dwell lag.
        if previewedItemId != nil {
            cancelPendingOpen()
            previewedItemId = id
            return
        }

        if pendingOpenItemId == id && pendingOpenTrigger == trigger {
            return
        }

        cancelPendingOpen()
        pendingOpenItemId = id
        pendingOpenTrigger = trigger

        if previewOpenDelay <= 0 {
            pendingOpenItemId = nil
            pendingOpenTrigger = nil
            previewedItemId = id
            return
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self,
                  self.pendingOpenItemId == id,
                  self.pendingOpenTrigger == trigger else { return }
            self.pendingOpenWork = nil
            self.pendingOpenItemId = nil
            self.pendingOpenTrigger = nil
            guard self.visibleItems.contains(where: { $0.id == id }) else { return }
            switch trigger {
            case .hover:
                guard self.hoveredItemId == id else { return }
            case .keyboard:
                guard self.selectedItemId == id else { return }
            }
            self.previewedItemId = id
        }
        pendingOpenWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + previewOpenDelay, execute: work)
    }

    private func schedulePreviewDismiss() {
        cancelPendingDismiss()

        if previewDismissGraceDelay <= 0 {
            hidePreviewImmediately()
            return
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingDismissWork = nil
            guard self.previewTrigger == .hover,
                  self.hoveredItemId == nil,
                  !self.isPreviewPanelHovered else { return }
            self.previewedItemId = nil
            self.previewTrigger = nil
        }
        pendingDismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + previewDismissGraceDelay, execute: work)
    }

    private func hidePreviewImmediately() {
        cancelPendingOpen()
        cancelPendingDismiss()
        previewedItemId = nil
        previewTrigger = nil
    }

    private func cancelPendingOpen() {
        pendingOpenWork?.cancel()
        pendingOpenWork = nil
        pendingOpenItemId = nil
        pendingOpenTrigger = nil
    }

    private func cancelPendingDismiss() {
        pendingDismissWork?.cancel()
        pendingDismissWork = nil
    }

    /// Computes the next selected item ID when navigating with wrap-around.
    nonisolated static func nextSelectedID(
        current: UUID?,
        in itemIDs: [UUID],
        direction: ClipboardPanelNavigationDirection
    ) -> UUID? {
        guard !itemIDs.isEmpty else { return nil }
        guard let current, let index = itemIDs.firstIndex(of: current) else {
            return direction == .down ? itemIDs.first : itemIDs.last
        }
        switch direction {
        case .down:
            return itemIDs[(index + 1) % itemIDs.count]
        case .up:
            return itemIDs[(index - 1 + itemIDs.count) % itemIDs.count]
        }
    }
}

class ClipboardPanel: NSPanel {
    private let navigation = ClipboardPanelNavigationModel()
    private var previewPanel: ClipboardPreviewPanel?
    private var previewCancellable: AnyCancellable?
    private var windowObservers: [NSObjectProtocol] = []
    var onClosePanel: (() -> Void)?
    
    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        
        setupWindow()
        setupContentView()
        observePreviewState()
        observeWindowMovement()
    }

    deinit {
        removeWindowObservers()
    }

    override func close() {
        let handler = onClosePanel
        onClosePanel = nil
        previewCancellable?.cancel()
        previewCancellable = nil
        removeWindowObservers()
        navigation.cancelPreview()
        teardownPreviewPanel()
        ScreenCaptureVisibilityManager.shared.unregister(self)
        super.close()
        handler?()
    }
    
    // Override to allow the panel to become key window (required for TextField focus)
    override var canBecomeKey: Bool {
        return true
    }
    
    // Override to allow the panel to become main window (required for text input)
    override var canBecomeMain: Bool {
        return true
    }

    private var hasMarkedTextInFirstResponder: Bool {
        (firstResponder as? NSTextInputClient)?.hasMarkedText() == true
    }

    /// Maps keyboard events to panel navigation actions so shortcuts work even
    /// while the search field's `NSTextView` field editor is first responder.
    /// Returns `nil` while IME composition (`hasMarkedText`) is active so the
    /// input method handles candidate navigation and commit/cancel keys.
    static func keyAction(
        keyCode: UInt16,
        charactersIgnoringModifiers: String?,
        modifierFlags: NSEvent.ModifierFlags,
        hasMarkedText: Bool = false
    ) -> ClipboardPanelKeyAction? {
        guard !hasMarkedText else { return nil }

        let modifiers = modifierFlags.intersection([.command, .option, .control, .shift])

        if modifiers.isEmpty {
            switch keyCode {
            case 125: return .moveDown           // Down Arrow
            case 126: return .moveUp             // Up Arrow
            case 36, 76: return .confirmSelection // Return / Keypad Enter
            case 53: return .close               // Escape
            default: return nil
            }
        }

        if modifiers == .control, let key = charactersIgnoringModifiers?.lowercased() {
            switch key {
            case "n": return .moveDown
            case "p": return .moveUp
            default: return nil
            }
        }

        return nil
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown,
           let action = ClipboardPanel.keyAction(
               keyCode: event.keyCode,
               charactersIgnoringModifiers: event.charactersIgnoringModifiers,
               modifierFlags: event.modifierFlags,
               hasMarkedText: hasMarkedTextInFirstResponder
           ) {
            switch action {
            case .moveDown:
                navigation.move(.down)
            case .moveUp:
                navigation.move(.up)
            case .confirmSelection:
                if navigation.confirmSelection() {
                    close()
                }
            case .close:
                close()
            }
            return
        }
        super.sendEvent(event)
    }
    
    private func setupWindow() {
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        level = .floating
        isMovableByWindowBackground = true  // Enable dragging
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isFloatingPanel = true  // Mark as floating panel for proper behavior
        
        // Allow dragging from any part of the window
        styleMask.insert(.fullSizeContentView)
        
        collectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .fullScreenAuxiliary  // Float above full-screen apps
        ]

        ScreenCaptureVisibilityManager.shared.register(self, scope: .panelsOnly)
        
        // Accept mouse moved events for proper hover behavior
        acceptsMouseMovedEvents = true
    }
    
    private func setupContentView() {
        let contentView = ClipboardPanelView(navigation: navigation) { [weak self] in
            self?.close()
        }
        
        let hostingView = NSHostingView(rootView: contentView)
        applyClipboardCornerMask(hostingView, radius: ClipboardPanelMetrics.cornerRadius)
        self.contentView = hostingView
        
        // Set initial size
        let preferredSize = ClipboardPanelMetrics.panelSize
        hostingView.setFrameSize(preferredSize)
        setContentSize(preferredSize)
    }

    private func observePreviewState() {
        previewCancellable = navigation.$previewedItemId
            .receive(on: DispatchQueue.main)
            .sink { [weak self] itemId in
                self?.syncPreviewPanel(for: itemId)
            }
    }

    private func observeWindowMovement() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didMoveNotification,
            NSWindow.didChangeScreenNotification
        ]
        windowObservers = names.map { name in
            center.addObserver(forName: name, object: self, queue: .main) { [weak self] _ in
                self?.repositionPreviewPanelIfVisible()
            }
        }
    }

    private func removeWindowObservers() {
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        windowObservers.removeAll()
    }

    private func repositionPreviewPanelIfVisible() {
        guard isVisible, let panel = previewPanel, panel.isVisible else { return }
        positionPreviewPanel(panel)
    }

    private func positionPreviewPanel(_ panel: ClipboardPreviewPanel) {
        let visibleFrame = screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSScreen.screens.first?.visibleFrame
        guard let visibleFrame else { return }
        let previewFrame = ClipboardPreviewPanel.frame(
            beside: frame,
            previewSize: ClipboardPanelMetrics.previewSize,
            within: visibleFrame
        )
        if panel.frame != previewFrame {
            panel.setFrame(previewFrame, display: true)
        }
    }

    private func syncPreviewPanel(for itemId: UUID?) {
        guard isVisible,
              let itemId,
              let item = navigation.item(withId: itemId) else {
            hidePreviewPanel()
            return
        }

        let panel = ensurePreviewPanel()
        panel.update(item: item)
        positionPreviewPanel(panel)

        if panel.parent !== self {
            addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
    }

    private func ensurePreviewPanel() -> ClipboardPreviewPanel {
        if let existing = previewPanel {
            return existing
        }
        let panel = ClipboardPreviewPanel(
            onHoverChange: { [weak self] hovering in
                self?.navigation.setPreviewPanelHovered(hovering)
            }
        )
        previewPanel = panel
        return panel
    }

    private func hidePreviewPanel() {
        guard let panel = previewPanel else { return }
        if panel.parent === self {
            removeChildWindow(panel)
        }
        panel.update(item: nil)
        panel.orderOut(nil)
    }

    private func teardownPreviewPanel() {
        guard let panel = previewPanel else { return }
        previewPanel = nil
        if panel.parent === self {
            removeChildWindow(panel)
        }
        panel.close()
    }
    
    func positionNearNotch() {
        guard let screen = NSScreen.main else { return }
        
        let screenFrame = screen.visibleFrame
        let panelFrame = frame
        
        // Check if we have a saved position
        if let savedPosition = getSavedPosition() {
            let savedFrame = NSRect(origin: savedPosition, size: panelFrame.size)
            if screenFrame.contains(savedFrame) {
                setFrameOrigin(savedPosition)
                return
            }
            // Merely intersecting is not enough: a position saved when the
            // panel was narrower can now hang off the edge. Nudge it back
            // inside rather than throwing the user's placement away.
            if screenFrame.intersects(savedFrame) {
                setFrameOrigin(
                    ClipboardPanel.clampedOrigin(savedPosition, size: panelFrame.size, within: screenFrame)
                )
                return
            }
        }
        
        // Default to center of screen (not top center)
        let xPosition = (screenFrame.width - panelFrame.width) / 2 + screenFrame.minX
        let yPosition = (screenFrame.height - panelFrame.height) / 2 + screenFrame.minY
        
        setFrameOrigin(NSPoint(x: xPosition, y: yPosition))
    }
    
    /// Keeps a frame of `size` fully inside `bounds`, pinning to the origin
    /// edges if the panel is somehow larger than the visible frame.
    static func clampedOrigin(_ origin: NSPoint, size: NSSize, within bounds: NSRect) -> NSPoint {
        let maxX = max(bounds.minX, bounds.maxX - size.width)
        let maxY = max(bounds.minY, bounds.maxY - size.height)
        return NSPoint(
            x: min(max(origin.x, bounds.minX), maxX),
            y: min(max(origin.y, bounds.minY), maxY)
        )
    }

    /// Whether moving the panel remembers its place for the next opening.
    /// Off while it opens at the pointer, so that placement doesn't overwrite
    /// the one the user dragged it to.
    var persistsPosition = true

    private func getSavedPosition() -> NSPoint? {
        let defaults = UserDefaults.standard
        let x = defaults.double(forKey: "clipboardPanelPositionX")
        let y = defaults.double(forKey: "clipboardPanelPositionY")
        
        // Check if we have valid saved coordinates (not default 0.0)
        if x != 0.0 || y != 0.0 {
            return NSPoint(x: x, y: y)
        }
        return nil
    }
    
    private func saveCurrentPosition() {
        let currentOrigin = frame.origin
        let defaults = UserDefaults.standard
        defaults.set(currentOrigin.x, forKey: "clipboardPanelPositionX")
        defaults.set(currentOrigin.y, forKey: "clipboardPanelPositionY")
    }
    
    override func setFrameOrigin(_ point: NSPoint) {
        super.setFrameOrigin(point)
        // Save position whenever it changes (user dragging)
        if persistsPosition {
            saveCurrentPosition()
        }
    }

    /// Resolves the visible frame of the display containing `mouseLocation`,
    /// including pointers resting on the outer maxX/maxY edge of a display.
    static func targetVisibleFrame(
        for mouseLocation: NSPoint,
        screens: [(frame: NSRect, visibleFrame: NSRect)],
        fallbackVisibleFrame: NSRect?
    ) -> NSRect? {
        if let match = screens.first(where: { $0.frame.contains(mouseLocation) }) {
            return match.visibleFrame
        }
        if let edgeMatch = screens.first(where: {
            mouseLocation.x >= $0.frame.minX && mouseLocation.x <= $0.frame.maxX &&
            mouseLocation.y >= $0.frame.minY && mouseLocation.y <= $0.frame.maxY
        }) {
            return edgeMatch.visibleFrame
        }
        return fallbackVisibleFrame ?? screens.first?.visibleFrame
    }

    /// Computes the panel origin with one of its four corners anchored next to
    /// `mouseLocation` (Maccy-style), offset horizontally by `pointerOffset` so
    /// the cursor never overlaps the panel, and flipping horizontally and/or
    /// vertically based on available space inside `visibleFrame`:
    /// - Default: opens left and down (pointer outside top-right corner)
    /// - Near left edge: flips right (pointer outside top-left corner)
    /// - Near bottom edge: flips up (pointer outside bottom-right corner)
    /// - Near bottom-left edge: flips right and up (pointer outside bottom-left corner)
    static func originNearMouse(
        _ mouseLocation: NSPoint,
        panelSize: NSSize,
        within visibleFrame: NSRect,
        pointerOffset: CGFloat = ClipboardPanelMetrics.pointerHorizontalOffset
    ) -> NSPoint {
        let spaceLeft = mouseLocation.x - visibleFrame.minX
        let spaceRight = visibleFrame.maxX - mouseLocation.x
        let requiredHorizontalSpace = panelSize.width + pointerOffset
        let x: CGFloat
        if spaceLeft >= requiredHorizontalSpace {
            // Default: open on the left side of the cursor without overlapping it.
            x = mouseLocation.x - panelSize.width - pointerOffset
        } else if spaceRight >= requiredHorizontalSpace {
            // Near left edge: flip to the right side of the cursor without overlapping it.
            x = mouseLocation.x + pointerOffset
        } else {
            // Narrow screen where neither side fits completely: favor the wider side.
            x = spaceLeft >= spaceRight
                ? mouseLocation.x - panelSize.width - pointerOffset
                : mouseLocation.x + pointerOffset
        }

        let spaceBelow = mouseLocation.y - visibleFrame.minY
        let spaceAbove = visibleFrame.maxY - mouseLocation.y
        let y: CGFloat
        if spaceBelow >= panelSize.height {
            // Pointer at top edge: open downward.
            y = mouseLocation.y - panelSize.height
        } else if spaceAbove >= panelSize.height {
            // Pointer at bottom edge: flip upward.
            y = mouseLocation.y
        } else {
            // Short screen middle band where neither side fits completely: favor the taller side.
            y = spaceBelow >= spaceAbove ? mouseLocation.y - panelSize.height : mouseLocation.y
        }

        return clampedOrigin(NSPoint(x: x, y: y), size: panelSize, within: visibleFrame)
    }

    /// Positions the panel at the given mouse pointer on the display containing
    /// the pointer, clamped to that display's visible frame.
    func positionNearMouse(at mouseLocation: NSPoint = NSEvent.mouseLocation) {
        let screens = NSScreen.screens.map { (frame: $0.frame, visibleFrame: $0.visibleFrame) }
        guard let visibleFrame = ClipboardPanel.targetVisibleFrame(
            for: mouseLocation,
            screens: screens,
            fallbackVisibleFrame: NSScreen.main?.visibleFrame
        ) else { return }

        let origin = ClipboardPanel.originNearMouse(
            mouseLocation,
            panelSize: frame.size,
            within: visibleFrame
        )
        setFrameOrigin(origin)
    }
    
}

enum ClipboardPanelMetrics {
    static let panelSize = CGSize(width: 380, height: 480)
    static let previewSize = CGSize(width: 360, height: 480)
    static let previewGap: CGFloat = 8
    static let previewOpenDelay: TimeInterval = 0.4
    static let previewDismissGraceDelay: TimeInterval = 0.25
    static let cornerRadius: CGFloat = 18
    static let rowCornerRadius: CGFloat = 10
    static let contentInset: CGFloat = 12
    /// Horizontal gap between the mouse pointer and the panel edge so the
    /// cursor glyph and the panel never overlap.
    static let pointerHorizontalOffset: CGFloat = 14
}

/// High-contrast adaptive tints tuned separately for Dark and Light appearances so
/// type labels and fallback badges remain readable over bright or dark backdrops.
extension ClipboardItemType {
    func adaptiveTint(for colorScheme: ColorScheme) -> Color {
        if colorScheme == .dark {
            switch self {
            case .text: return Color(red: 0.72, green: 0.76, blue: 0.83)
            case .url: return Color(red: 0.45, green: 0.68, blue: 1.00)
            case .file: return Color(red: 0.98, green: 0.73, blue: 0.34)
            case .image: return Color(red: 0.78, green: 0.58, blue: 0.98)
            case .rtf: return Color(red: 0.40, green: 0.84, blue: 0.72)
            case .unknown: return Color(red: 0.72, green: 0.76, blue: 0.83)
            }
        } else {
            switch self {
            case .text: return Color(red: 0.36, green: 0.40, blue: 0.47)
            case .url: return Color(red: 0.12, green: 0.40, blue: 0.84)
            case .file: return Color(red: 0.74, green: 0.44, blue: 0.08)
            case .image: return Color(red: 0.50, green: 0.26, blue: 0.78)
            case .rtf: return Color(red: 0.09, green: 0.54, blue: 0.44)
            case .unknown: return Color(red: 0.36, green: 0.40, blue: 0.47)
            }
        }
    }
}

struct ClipboardPanelView: View {
    @ObservedObject var navigation: ClipboardPanelNavigationModel
    let onClose: () -> Void
    @ObservedObject var clipboardManager = ClipboardManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedTab: ClipboardTab = .history
    @State private var searchText = ""
    @State private var hoveredItemId: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var filteredItems: [ClipboardItem] {
        let allItems = selectedTab == .history ? clipboardManager.regularHistory : clipboardManager.pinnedItems
        guard !searchText.isEmpty else { return allItems }
        return allItems.filter { $0.matchesSearch(searchText) }
    }

    var body: some View {
        VStack(spacing: 10) {
            ClipboardPanelHeader(
                selectedTab: $selectedTab,
                searchText: $searchText
            )

            if filteredItems.isEmpty {
                ClipboardPanelEmptyState(
                    hasSearch: !searchText.isEmpty,
                    isHistoryTab: selectedTab == .history
                )
            } else {
                let pinnedIDs = Set(clipboardManager.pinnedItems.map(\.id))
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 4) {
                            ForEach(filteredItems) { item in
                                ClipboardPanelItemRow(
                                    item: item,
                                    isHovered: hoveredItemId == item.id,
                                    isSelected: navigation.selectedItemId == item.id,
                                    isPinned: pinnedIDs.contains(item.id),
                                    onHoverChange: { hovering in
                                        if hovering {
                                            hoveredItemId = item.id
                                            navigation.setHoveredItem(item.id)
                                        } else if hoveredItemId == item.id {
                                            hoveredItemId = nil
                                            navigation.setHoveredItem(nil)
                                        }
                                    },
                                    onSelect: {
                                        navigation.selectedItemId = item.id
                                    },
                                    onCopyAndClose: onClose
                                )
                                .id(item.id)
                            }
                        }
                        .padding(.horizontal, ClipboardPanelMetrics.contentInset)
                        .padding(.bottom, ClipboardPanelMetrics.contentInset)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .onChange(of: navigation.selectedItemId) { _, newId in
                        guard let newId else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                            proxy.scrollTo(newId, anchor: .center)
                        }
                    }
                }
            }
        }
        .onAppear {
            navigation.updateVisibleItems(filteredItems)
        }
        .onChange(of: filteredItems.map(\.id)) { _, _ in
            navigation.updateVisibleItems(filteredItems)
        }
        .frame(width: ClipboardPanelMetrics.panelSize.width, height: ClipboardPanelMetrics.panelSize.height)
        .background { ClipboardPanelSurfaceBackground() }
        .clipShape(RoundedRectangle(cornerRadius: ClipboardPanelMetrics.cornerRadius, style: .continuous))
        .overlay { ClipboardPanelBorderOverlay(cornerRadius: ClipboardPanelMetrics.cornerRadius) }
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.45 : 0.22), radius: 24, x: 0, y: 12)
        .animation(.easeOut(duration: 0.18), value: filteredItems.count)
    }
}

struct ClipboardPanelHeader: View {
    @Binding var selectedTab: ClipboardTab
    @Binding var searchText: String
    @ObservedObject var clipboardManager = ClipboardManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isSearchFieldFocused: Bool
    @State private var isSearchHovered = false
    @State private var isClearHovered = false

    private var canClear: Bool {
        selectedTab == .history ? !clipboardManager.regularHistory.isEmpty : !clipboardManager.pinnedItems.isEmpty
    }

    private var searchFill: Color {
        if colorScheme == .dark {
            Color.white.opacity(isSearchFieldFocused ? 0.12 : (isSearchHovered ? 0.10 : 0.08))
        } else {
            Color.black.opacity(isSearchFieldFocused ? 0.07 : (isSearchHovered ? 0.06 : 0.05))
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            // Full-width search bar (panel dismisses on Esc or outside click).
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)

                TextField("Search clipboard", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($isSearchFieldFocused)
                    // Type to search: the field takes the keyboard as soon
                    // as the panel opens; arrows and Return still reach
                    // the list through `ClipboardPanel.sendEvent`.
                    .onAppear {
                        DispatchQueue.main.async { isSearchFieldFocused = true }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                        if note.object is ClipboardPanel {
                            isSearchFieldFocused = true
                        }
                    }

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .transition(.opacity.combined(with: .scale(scale: 0.7)))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(searchFill)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        isSearchFieldFocused
                            ? Color.accentColor.opacity(0.75)
                            : (colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)),
                        lineWidth: isSearchFieldFocused ? 1.5 : 1
                    )
            }
            .onHover { isSearchHovered = $0 }
            .animation(.easeOut(duration: 0.16), value: isSearchFieldFocused)
            .animation(.easeOut(duration: 0.16), value: searchText.isEmpty)

            HStack(spacing: 8) {
                ClipboardSegmentedTabs(selectedTab: $selectedTab)

                Spacer(minLength: 0)

                Button {
                    if selectedTab == .history {
                        clipboardManager.clearHistory()
                    } else {
                        clipboardManager.clearPinnedItems()
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5, weight: .medium))
                        // Red only once you are actually on it — a permanently
                        // red destructive glyph pulls the eye off the content.
                        .foregroundStyle(isClearHovered && canClear ? Color.red : Color.secondary)
                        .frame(width: 26, height: 24)
                        .background {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.primary.opacity(isClearHovered && canClear ? 0.1 : 0))
                        }
                }
                .buttonStyle(.plain)
                .disabled(!canClear)
                .opacity(canClear ? 1 : 0.35)
                .onHover { isClearHovered = $0 }
                .animation(.easeOut(duration: 0.16), value: isClearHovered)
                .help(selectedTab == .history ? "Clear history" : "Clear favorites")
            }
        }
        .padding(.horizontal, ClipboardPanelMetrics.contentInset)
        .padding(.top, ClipboardPanelMetrics.contentInset)
    }
}

/// Sliding segmented control — the selection is one shape that moves, rather
/// than a filled blue rectangle appearing and disappearing under each tab.
struct ClipboardSegmentedTabs: View {
    @Binding var selectedTab: ClipboardTab
    @ObservedObject var clipboardManager = ClipboardManager.shared
    @Namespace private var selectionNamespace

    private func count(for tab: ClipboardTab) -> Int {
        switch tab {
        case .history: return clipboardManager.regularHistory.count
        case .favorites: return clipboardManager.pinnedItems.count
        }
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(ClipboardTab.allCases, id: \.self) { tab in
                let isSelected = selectedTab == tab

                Button {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                        selectedTab = tab
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 10, weight: .semibold))

                        Text(tab.localizedName)
                            .font(.system(size: 11.5, weight: .medium))

                        if count(for: tab) > 0 {
                            Text("\(count(for: tab))")
                                .font(.system(size: 9.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(isSelected ? Color.primary.opacity(0.55) : Color.secondary.opacity(0.7))
                        }
                    }
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.primary.opacity(0.14))
                                .matchedGeometryEffect(id: "selectedTab", in: selectionNamespace)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        }
    }
}

struct ClipboardPanelEmptyState: View {
    let hasSearch: Bool
    let isHistoryTab: Bool

    private var icon: String {
        hasSearch ? "magnifyingglass" : (isHistoryTab ? "doc.on.clipboard" : "heart")
    }

    private var title: String {
        if hasSearch { return String(localized: "No results") }
        return isHistoryTab ? String(localized: "No clipboard history") : String(localized: "No favorites")
    }

    private var subtitle: String {
        if hasSearch { return String(localized: "Try a different search term") }
        return isHistoryTab
            ? String(localized: "Copy something to get started")
            : String(localized: "Pin items to keep them here")
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(Color.primary.opacity(0.06))
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 56, height: 56)
            .padding(.bottom, 14)

            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)

            Text(subtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .padding(.top, 3)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 24)
    }
}

struct ClipboardPanelItemRow: View {
    let item: ClipboardItem
    let isHovered: Bool
    let isSelected: Bool
    let isPinned: Bool
    let onHoverChange: (Bool) -> Void
    let onSelect: () -> Void
    let onCopyAndClose: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var cachedThumbnail: NSImage?

    private var resolvedThumbnail: NSImage? {
        cachedThumbnail ?? ClipboardImageCache.shared.cachedImage(
            for: item.id,
            maxPixelSize: ClipboardImageCache.thumbnailMaxPixelSize
        )
    }

    private var isHighlighted: Bool {
        isHovered || isSelected
    }

    private var rowFill: Color {
        if isSelected {
            return Color.accentColor
        }
        if isHovered {
            return colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.065)
        }
        return Color.clear
    }

    var body: some View {
        Group {
            if item.type == .image {
                imageRowBody
            } else {
                textRowBody
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, item.type == .image ? 7 : 6)
        .background {
            RoundedRectangle(cornerRadius: ClipboardPanelMetrics.rowCornerRadius, style: .continuous)
                .fill(rowFill)
        }
        .contentShape(RoundedRectangle(cornerRadius: ClipboardPanelMetrics.rowCornerRadius, style: .continuous))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                onHoverChange(hovering)
            }
        }
        .onTapGesture {
            onSelect()
            if ClipboardManager.shared.copyToClipboard(item) {
                onCopyAndClose()
            }
        }
        .task(id: item.id) {
            guard item.type == .image else {
                cachedThumbnail = nil
                return
            }
            cachedThumbnail = await ClipboardImageCache.shared.loadThumbnail(for: item)
        }
    }

    private var imageRowBody: some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                ClipboardSourceAppIcon(item: item, size: 20, selected: isSelected)

                imageThumbnail
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(item.preview))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint(Text("Copies the item"))
            .accessibilityAction {
                onSelect()
                if ClipboardManager.shared.copyToClipboard(item) {
                    onCopyAndClose()
                }
            }

            Spacer(minLength: 6)

            if isHighlighted || isPinned {
                actions
            }
        }
    }

    private var textRowBody: some View {
        HStack(alignment: .center, spacing: 9) {
            HStack(alignment: .center, spacing: 9) {
                ClipboardSourceAppIcon(item: item, size: 20, selected: isSelected)

                Text(item.listDisplayText)
                    .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint(Text("Copies the item"))
            .accessibilityAction {
                onSelect()
                if ClipboardManager.shared.copyToClipboard(item) {
                    onCopyAndClose()
                }
            }

            if isHighlighted || isPinned {
                actions
            }
        }
    }

    private var imageThumbnail: some View {
        Group {
            if let thumbnail = resolvedThumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 230, maxHeight: 58, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(isSelected ? Color.white : item.type.adaptiveTint(for: colorScheme))
                    .frame(width: 48, height: 40, alignment: .leading)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 2) {
            ClipboardPanelActionButton(
                icon: isPinned ? "pin.fill" : "pin",
                tint: isPinned ? (isSelected ? Color.white : Color.accentColor) : nil,
                isOnAccent: isSelected,
                size: 20,
                help: isPinned ? "Unpin" : "Pin"
            ) {
                if isPinned {
                    ClipboardManager.shared.unpinItem(item)
                } else {
                    ClipboardManager.shared.pinItem(item)
                }
            }

            if isHighlighted {
                ClipboardPanelActionButton(
                    icon: "trash",
                    hoverTint: isSelected ? Color(red: 1.0, green: 0.80, blue: 0.80) : .red,
                    isOnAccent: isSelected,
                    size: 20,
                    help: "Delete"
                ) {
                    if isPinned {
                        ClipboardManager.shared.deletePinnedItem(item)
                    } else {
                        ClipboardManager.shared.deleteItem(item)
                    }
                }
            }
        }
    }
}

struct ClipboardPanelActionButton: View {
    let icon: String
    var tint: Color? = nil
    var hoverTint: Color? = nil
    var isOnAccent: Bool = false
    var size: CGFloat = 24
    let help: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size <= 20 ? 10.5 : 11.5, weight: .medium))
                .foregroundStyle(resolvedTint)
                .frame(width: size, height: size)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            isOnAccent
                                ? Color.white.opacity(isHovered ? 0.22 : 0)
                                : Color.primary.opacity(isHovered ? 0.12 : 0)
                        )
                }
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        .help(help)
        .accessibilityLabel(Text(LocalizedStringKey(help)))
    }

    private var resolvedTint: Color {
        if let tint { return tint }
        if isHovered, let hoverTint { return hoverTint }
        return isOnAccent ? Color.white.opacity(0.88) : .secondary
    }
}

#Preview {
    ClipboardPanelView(navigation: ClipboardPanelNavigationModel()) {}
}
