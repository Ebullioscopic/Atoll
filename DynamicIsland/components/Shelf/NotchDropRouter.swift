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
import UniformTypeIdentifiers

/// The parts of the open notch that take a drop.
enum NotchDropZone: Hashable {
    /// The AirDrop / Quick Share square.
    case share
    /// The Shelf panel.
    case shelf
}

/// The notch takes drops through a single SwiftUI drop target, the window-wide
/// `ContentView.dragDetector`, which hands each drop to the zone under the
/// pointer.
///
/// The AirDrop square and the Shelf panel used to carry their own `onDrop`,
/// drawn on top of `dragDetector`. SwiftUI delivered every drop to
/// `dragDetector` anyway — it accepted the files and threw them away, so
/// nothing reached the Shelf and the notch closed. All of them also wrote the
/// same `isTargeted` flag, which flipped while the pointer moved between them
/// and opened or closed the notch mid-drag. Routing by position keeps a single
/// owner for both the drop and the targeting state.
@MainActor
final class NotchDropZoneRegistry {
    /// Everything the notch accepts: the union of what the Shelf and the share
    /// square handle.
    static let acceptedTypes: [UTType] = [.fileURL, .url, .utf8PlainText, .plainText, .image, .data]

    private struct Entry {
        var frame: CGRect = .null
        var handler: (([NSItemProvider]) -> Bool)?
    }

    private var entries: [NotchDropZone: Entry] = [:]

    /// `frame` is in SwiftUI's `.global` space (the window's content, origin top-left).
    func setFrame(_ frame: CGRect, for zone: NotchDropZone) {
        entries[zone, default: Entry()].frame = frame
    }

    func setHandler(_ handler: (([NSItemProvider]) -> Bool)?, for zone: NotchDropZone) {
        if let handler {
            entries[zone, default: Entry()].handler = handler
        } else {
            entries[zone] = nil
        }
    }

    /// The share square wins inside its own frame. Anywhere else, the Shelf
    /// takes the drop while it is on screen, so the header and the panel's
    /// padding are not dead spots. The Shelf never takes its own items back
    /// (a drag out that is let go over the notch).
    func zone(at point: CGPoint) -> NotchDropZone? {
        if let share = entries[.share], share.handler != nil, share.frame.contains(point) {
            return .share
        }
        if entries[.shelf]?.handler != nil, !ShelfSelectionModel.shared.isDragging {
            return .shelf
        }
        return nil
    }

    func perform(_ zone: NotchDropZone, providers: [NSItemProvider]) -> Bool {
        entries[zone]?.handler?(providers) ?? false
    }
}

/// Drop delegate behind the whole notch window. It owns `dragDetectorTargeting`
/// (a drag is over the notch, which opens it), `dropZoneTargeting` (the share
/// square is lit) and `shelfDropTargeting` (the Shelf panel is lit).
struct NotchDropDelegate: DropDelegate {
    let vm: DynamicIslandViewModel
    /// Global origin of the view carrying the delegate; `DropInfo.location`
    /// is local to it.
    let origin: CGPoint

    func validateDrop(info: DropInfo) -> Bool { true }

    func dropEntered(info: DropInfo) {
        vm.dragDetectorTargeting = true
        highlight(zone(for: info))
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let zone = zone(for: info)
        highlight(zone)
        return DropProposal(operation: zone == nil ? .forbidden : .copy)
    }

    func dropExited(info: DropInfo) {
        highlight(nil)
        vm.dragDetectorTargeting = false
    }

    func performDrop(info: DropInfo) -> Bool {
        let zone = zone(for: info)
        highlight(nil)
        let providers = info.itemProviders(for: NotchDropZoneRegistry.acceptedTypes)
        guard let zone, !providers.isEmpty else {
            vm.dragDetectorTargeting = false
            return false
        }
        // Set before targeting drops, so the close-on-exit handler in
        // `dragDetector` sees a drop rather than a drag that left.
        vm.dropEvent = true
        vm.dragDetectorTargeting = false
        return vm.dropZones.perform(zone, providers: providers)
    }

    private func zone(for info: DropInfo) -> NotchDropZone? {
        let point = CGPoint(x: origin.x + info.location.x, y: origin.y + info.location.y)
        return vm.dropZones.zone(at: point)
    }

    private func highlight(_ zone: NotchDropZone?) {
        let share = zone == .share
        let shelf = zone == .shelf
        if vm.dropZoneTargeting != share { vm.dropZoneTargeting = share }
        if vm.shelfDropTargeting != shelf { vm.shelfDropTargeting = shelf }
    }
}

private struct NotchDropZoneModifier: ViewModifier {
    let zone: NotchDropZone
    let registry: NotchDropZoneRegistry
    let handler: ([NSItemProvider]) -> Bool

    func body(content: Content) -> some View {
        content
            .background(
                GeometryReader { proxy in
                    let frame = proxy.frame(in: .global)
                    Color.clear
                        .onAppear { registry.setFrame(frame, for: zone) }
                        .onChange(of: frame) { _, newFrame in registry.setFrame(newFrame, for: zone) }
                }
            )
            .onAppear { registry.setHandler(handler, for: zone) }
            .onDisappear { registry.setHandler(nil, for: zone) }
    }
}

extension View {
    /// Registers this view as a drop zone of the notch. The drop itself is
    /// received by `ContentView.dragDetector`; see `NotchDropZoneRegistry`.
    func notchDropZone(
        _ zone: NotchDropZone,
        in registry: NotchDropZoneRegistry,
        perform handler: @escaping ([NSItemProvider]) -> Bool
    ) -> some View {
        modifier(NotchDropZoneModifier(zone: zone, registry: registry, handler: handler))
    }
}
