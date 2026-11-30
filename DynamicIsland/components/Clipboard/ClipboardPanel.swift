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

/// Manages keyboard selection and copy confirmation triggers for `ClipboardPanelView`.
@MainActor
final class ClipboardPanelNavigationModel: ObservableObject {
    @Published var selectedItemId: UUID?
    @Published private(set) var copyRequest: (id: UUID, token: Int)?

    private var visibleItems: [ClipboardItem] = []
    private var nextCopyToken = 0

    func updateVisibleItems(_ items: [ClipboardItem]) {
        visibleItems = items
        if let selectedItemId, items.contains(where: { $0.id == selectedItemId }) {
            return
        }
        selectedItemId = items.first?.id
    }

    func move(_ direction: ClipboardPanelNavigationDirection) {
        selectedItemId = Self.nextSelectedID(
            current: selectedItemId,
            in: visibleItems.map(\.id),
            direction: direction
        )
    }

    func confirmSelection() {
        guard let selectedItemId,
              let item = visibleItems.first(where: { $0.id == selectedItemId }) else {
            return
        }
        ClipboardManager.shared.copyToClipboard(item)
        nextCopyToken += 1
        copyRequest = (id: item.id, token: nextCopyToken)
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
    }

    override func close() {
        let handler = onClosePanel
        onClosePanel = nil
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
                navigation.confirmSelection()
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
        let contentView = ClipboardPanelView(navigation: navigation) {
            self.close()
        }
        
        let hostingView = NSHostingView(rootView: contentView)
        applyClipboardCornerMask(hostingView, radius: ClipboardPanelMetrics.cornerRadius)
        self.contentView = hostingView
        
        // Set initial size
        let preferredSize = ClipboardPanelMetrics.panelSize
        hostingView.setFrameSize(preferredSize)
        setContentSize(preferredSize)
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
    static let cornerRadius: CGFloat = 18
    static let rowCornerRadius: CGFloat = 12
    static let contentInset: CGFloat = 12
    /// Horizontal gap between the mouse pointer and the panel edge so the
    /// cursor glyph and the panel never overlap.
    static let pointerHorizontalOffset: CGFloat = 14
}

/// Muted per-type tints. Saturated primaries on every row read as noise; these
/// sit far enough apart to scan by colour without shouting.
private extension ClipboardItemType {
    var tint: Color {
        switch self {
        case .text: return Color(red: 0.55, green: 0.58, blue: 0.64)
        case .url: return Color(red: 0.35, green: 0.56, blue: 0.92)
        case .file: return Color(red: 0.92, green: 0.66, blue: 0.30)
        case .image: return Color(red: 0.66, green: 0.48, blue: 0.90)
        case .rtf: return Color(red: 0.36, green: 0.72, blue: 0.62)
        case .unknown: return Color(red: 0.55, green: 0.58, blue: 0.64)
        }
    }
}

struct ClipboardPanelView: View {
    @ObservedObject var navigation: ClipboardPanelNavigationModel
    let onClose: () -> Void
    @ObservedObject var clipboardManager = ClipboardManager.shared
    @State private var selectedTab: ClipboardTab = .history
    @State private var searchText = ""
    @State private var hoveredItemId: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var filteredItems: [ClipboardItem] {
        let allItems = selectedTab == .history ? clipboardManager.regularHistory : clipboardManager.pinnedItems

        if searchText.isEmpty {
            return allItems
        } else {
            return allItems.filter { item in
                item.preview.localizedCaseInsensitiveContains(searchText) ||
                item.type.displayName.localizedCaseInsensitiveContains(searchText)
            }
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            ClipboardPanelHeader(
                selectedTab: $selectedTab,
                searchText: $searchText,
                onClose: onClose
            )

            if filteredItems.isEmpty {
                ClipboardPanelEmptyState(
                    hasSearch: !searchText.isEmpty,
                    isHistoryTab: selectedTab == .history
                )
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 4) {
                            ForEach(filteredItems) { item in
                                ClipboardPanelItemRow(
                                    item: item,
                                    isHovered: hoveredItemId == item.id,
                                    isSelected: navigation.selectedItemId == item.id,
                                    isPinned: clipboardManager.pinnedItems.contains(where: { $0.id == item.id }),
                                    copyToken: navigation.copyRequest?.id == item.id ? navigation.copyRequest?.token : nil,
                                    onHover: { hoverId in
                                        hoveredItemId = hoverId
                                    },
                                    onSelect: {
                                        navigation.selectedItemId = item.id
                                    }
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
        .background {
            VisualEffectView(material: .hudWindow, blendingMode: .behindWindow)
                .overlay {
                    // Lifts the material away from flat grey and gives the panel
                    // a light source, the way macOS window chrome reads.
                    LinearGradient(
                        colors: [Color.white.opacity(0.07), Color.clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
        }
        .clipShape(RoundedRectangle(cornerRadius: ClipboardPanelMetrics.cornerRadius, style: .continuous))
        .overlay {
            // Hairline keeps the edge legible against light wallpapers.
            RoundedRectangle(cornerRadius: ClipboardPanelMetrics.cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.4), radius: 26, x: 0, y: 12)
        .animation(.easeOut(duration: 0.18), value: filteredItems.count)
    }
}

struct ClipboardPanelHeader: View {
    @Binding var selectedTab: ClipboardTab
    @Binding var searchText: String
    let onClose: () -> Void
    @ObservedObject var clipboardManager = ClipboardManager.shared
    @FocusState private var isSearchFieldFocused: Bool
    @State private var isSearchHovered = false
    @State private var isClearHovered = false

    private var canClear: Bool {
        selectedTab == .history ? !clipboardManager.regularHistory.isEmpty : !clipboardManager.pinnedItems.isEmpty
    }

    var body: some View {
        VStack(spacing: 10) {
            // Search carries the window's identity, so there is no separate
            // title bar competing for the 480pt of height.
            HStack(spacing: 6) {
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
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.primary.opacity(isSearchFieldFocused ? 0.12 : (isSearchHovered ? 0.09 : 0.07)))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(isSearchFieldFocused ? 0.65 : 0), lineWidth: 1.5)
                }
                .onHover { isSearchHovered = $0 }
                .animation(.easeOut(duration: 0.16), value: isSearchFieldFocused)
                .animation(.easeOut(duration: 0.16), value: searchText.isEmpty)

                // Match the 26pt column width of the clear button below so both
                // header trailing controls share the same vertical centerline.
                NativeStyleCloseButton(action: onClose)
                    .frame(width: 26, height: 28)
            }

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
    let copyToken: Int?
    let onHover: (UUID?) -> Void
    let onSelect: () -> Void
    @ObservedObject var clipboardManager = ClipboardManager.shared
    @State private var justCopied = false
    @State private var copyResetWorkItem: DispatchWorkItem?

    private var isHighlighted: Bool {
        isHovered || isSelected
    }

    private var thumbnail: NSImage? {
        guard item.type == .image, let data = item.getImageData() else { return nil }
        return NSImage(data: data)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            leadingBadge

            VStack(alignment: .leading, spacing: 2) {
                Text(item.preview)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 5) {
                    Text(item.type.displayName)
                        .foregroundStyle(item.type.tint.opacity(0.95))
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(timeAgoString(from: item.timestamp))
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 10.5, weight: .medium))
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint(Text("Copies the item"))
            .accessibilityAction {
                onSelect()
                copy()
            }

            Spacer(minLength: 4)

            actions
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background {
            RoundedRectangle(cornerRadius: ClipboardPanelMetrics.rowCornerRadius, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(isHovered ? 0.08 : 0.03))
        }
        .overlay {
            RoundedRectangle(cornerRadius: ClipboardPanelMetrics.rowCornerRadius, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(isHovered ? 0.08 : 0), lineWidth: 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: ClipboardPanelMetrics.rowCornerRadius, style: .continuous))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.16)) {
                onHover(hovering ? item.id : nil)
            }
        }
        .onTapGesture {
            onSelect()
            copy()
        }
        .onChange(of: copyToken) { _, newToken in
            if newToken != nil {
                flashCopyConfirmation()
            }
        }
    }

    @ViewBuilder
    private var leadingBadge: some View {
        ZStack {
            if let thumbnail {
                // An actual preview beats a generic photo glyph for images.
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                item.type.tint.opacity(0.18)
                Image(systemName: justCopied ? "checkmark" : item.type.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(justCopied ? Color.green : item.type.tint)
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .frame(width: 34, height: 34)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
    }

    private var actions: some View {
        // Reserved width: the buttons fade in rather than appearing and
        // shoving the text sideways on every hover.
        HStack(spacing: 2) {
            ClipboardRowActionButton(
                icon: isPinned ? "pin.fill" : "pin",
                tint: isPinned ? Color.accentColor : nil,
                help: isPinned ? "Unpin" : "Pin"
            ) {
                if isPinned {
                    clipboardManager.unpinItem(item)
                } else {
                    clipboardManager.pinItem(item)
                }
            }
            // A pinned row keeps its marker visible so the state is readable
            // without hovering every row to find it.
            .opacity(isHighlighted || isPinned ? 1 : 0)

            ClipboardRowActionButton(
                icon: justCopied ? "checkmark" : "doc.on.doc",
                tint: justCopied ? Color.green : nil,
                help: "Copy"
            ) {
                onSelect()
                copy()
            }
            .opacity(isHighlighted ? 1 : 0)

            ClipboardRowActionButton(icon: "trash", tint: nil, hoverTint: .red, help: "Delete") {
                if isPinned {
                    clipboardManager.unpinItem(item)
                } else {
                    clipboardManager.deleteItem(item)
                }
            }
            .opacity(isHighlighted ? 1 : 0)
        }
        .frame(width: 78, alignment: .trailing)
    }

    private func copy() {
        clipboardManager.copyToClipboard(item)
        flashCopyConfirmation()
    }

    private func flashCopyConfirmation() {
        withAnimation(.easeOut(duration: 0.18)) {
            justCopied = true
        }

        // Copying the same row again restarts the confirmation: without
        // cancelling, the first timer clears the checkmark 1.5s after the
        // *first* press, cutting the second one short.
        copyResetWorkItem?.cancel()
        let reset = DispatchWorkItem {
            withAnimation(.easeOut(duration: 0.18)) {
                justCopied = false
            }
        }
        copyResetWorkItem = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: reset)
    }

    private func timeAgoString(from date: Date) -> String {
        let interval = Date().timeIntervalSince(date)

        if interval < 60 {
            return String(localized: "Just now")
        } else if interval < 3600 {
            let minutes = Int(interval / 60)
            return String(localized: "\(minutes)m ago")
        } else if interval < 86400 {
            let hours = Int(interval / 3600)
            return String(localized: "\(hours)h ago")
        } else {
            let days = Int(interval / 86400)
            return String(localized: "\(days)d ago")
        }
    }
}

private struct ClipboardRowActionButton: View {
    let icon: String
    var tint: Color? = nil
    var hoverTint: Color? = nil
    let help: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(resolvedTint)
                .frame(width: 24, height: 24)
                .background {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(isHovered ? 0.12 : 0))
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
        return .secondary
    }
}

#Preview {
    ClipboardPanelView(navigation: ClipboardPanelNavigationModel()) {
        print("Close panel")
    }
}
