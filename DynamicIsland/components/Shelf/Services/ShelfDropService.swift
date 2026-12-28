/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Originally from boring.notch project
 * Modified and adapted for Atoll (DynamicIsland)
 * See NOTICE for details.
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
import Foundation
import UniformTypeIdentifiers

struct ShelfDropService {
    struct PasteboardPayload: Sendable {
        let fileURLs: [URL]
        let imagePNGData: Data?
        let webURLs: [URL]
        let text: String?

        var isEmpty: Bool {
            fileURLs.isEmpty && imagePNGData == nil && webURLs.isEmpty && (text?.isEmpty ?? true)
        }

        static let draggedTypes: [NSPasteboard.PasteboardType] = [
            .fileURL,
            .URL,
            .png,
            .tiff,
            .string,
            NSPasteboard.PasteboardType("NSFilenamesPboardType"),
            NSPasteboard.PasteboardType("public.image")
        ]

        @MainActor
        static func extract(from pasteboard: NSPasteboard) -> PasteboardPayload {
            var fileURLs = (pasteboard.readObjects(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]
            ) as? [URL])?.map(\.standardizedFileURL) ?? []

            if fileURLs.isEmpty,
               let items = pasteboard.pasteboardItems {
                fileURLs = items.compactMap { item in
                    guard let str = item.string(forType: .fileURL),
                          let url = URL(string: str) else { return nil }
                    return url.isFileURL ? url.standardizedFileURL : nil
                }
            }

            if fileURLs.isEmpty,
               let paths = pasteboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
                fileURLs = paths.map { URL(fileURLWithPath: $0).standardizedFileURL }
            }

            if !fileURLs.isEmpty {
                return PasteboardPayload(fileURLs: fileURLs, imagePNGData: nil, webURLs: [], text: nil)
            }

            if let pngData = extractPNGData(from: pasteboard) {
                return PasteboardPayload(fileURLs: [], imagePNGData: pngData, webURLs: [], text: nil)
            }

            let allURLs = (pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
            let webURLs = allURLs.filter { url in
                guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return false }
                return !url.isFileURL
            }
            if !webURLs.isEmpty {
                return PasteboardPayload(fileURLs: [], imagePNGData: nil, webURLs: webURLs, text: nil)
            }

            if let url = NSURL(from: pasteboard) as URL?, let scheme = url.scheme?.lowercased(), !scheme.isEmpty {
                if url.isFileURL {
                    return PasteboardPayload(fileURLs: [url.standardizedFileURL], imagePNGData: nil, webURLs: [], text: nil)
                }
                return PasteboardPayload(fileURLs: [], imagePNGData: nil, webURLs: [url], text: nil)
            }

            if let text = pasteboard.string(forType: .string), !text.isEmpty {
                if let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
                   let scheme = url.scheme?.lowercased(),
                   scheme == "http" || scheme == "https" {
                    return PasteboardPayload(fileURLs: [], imagePNGData: nil, webURLs: [url], text: nil)
                }
                return PasteboardPayload(fileURLs: [], imagePNGData: nil, webURLs: [], text: text)
            }

            return PasteboardPayload(fileURLs: [], imagePNGData: nil, webURLs: [], text: nil)
        }

        @MainActor
        private static func extractPNGData(from pasteboard: NSPasteboard) -> Data? {
            if let pngData = pasteboard.data(forType: .png), !pngData.isEmpty {
                return pngData
            }
            if let tiffData = pasteboard.data(forType: .tiff),
               let bitmap = NSBitmapImageRep(data: tiffData),
               let pngData = bitmap.representation(using: .png, properties: [:]) {
                return pngData
            }
            if let image = NSImage(pasteboard: pasteboard),
               let tiffData = image.tiffRepresentation,
               let bitmap = NSBitmapImageRep(data: tiffData),
               let pngData = bitmap.representation(using: .png, properties: [:]) {
                return pngData
            }
            return nil
        }
    }

    static func items(from payload: PasteboardPayload) async -> [ShelfItem] {
        if !payload.fileURLs.isEmpty {
            return await items(from: payload.fileURLs)
        }
        if let pngData = payload.imagePNGData {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let filename = "Screenshot-\(formatter.string(from: Date())).png"
            guard let tempURL = await TemporaryFileStorageService.shared.createTempFile(
                for: .data(pngData, suggestedName: filename)
            ) else {
                return []
            }
            if let item = await fileItem(for: tempURL, isTemporary: true) {
                return [item]
            }
            return []
        }
        if !payload.webURLs.isEmpty {
            var linkItems: [ShelfItem] = []
            for url in payload.webURLs {
                linkItems.append(await ShelfItem(kind: .link(url: url), isTemporary: false))
            }
            return linkItems
        }
        if let text = payload.text, !text.isEmpty {
            return [await ShelfItem(kind: .text(string: text), isTemporary: false)]
        }
        return []
    }

    static func items(from providers: [NSItemProvider]) async -> [ShelfItem] {
        var results: [ShelfItem] = []

        for provider in providers {
            if let item = await processProvider(provider) {
                results.append(item)
            }
        }

        return results
    }

    static func items(from fileURLs: [URL]) async -> [ShelfItem] {
        var results: [ShelfItem] = []
        let fileManager = FileManager.default

        for fileURL in fileURLs {
            let resolvedURL = fileURL.standardizedFileURL
            guard resolvedURL.isFileURL else { continue }
            guard fileManager.fileExists(atPath: resolvedURL.path) else {
                NSLog("⚠️ Ignoring non-existent file URL: \(resolvedURL.path)")
                continue
            }

            if let item = await fileItem(for: resolvedURL, isTemporary: false) {
                results.append(item)
            }
        }

        return results
    }

    private static func processProvider(_ provider: NSItemProvider) async -> ShelfItem? {
        if let actualFileURL = await provider.extractFileURL() {
            return await fileItem(for: actualFileURL, isTemporary: false)
        }

        if let url = await provider.extractURL() {
            if url.isFileURL {
                return await fileItem(for: url, isTemporary: false)
            }
            return await ShelfItem(kind: .link(url: url), isTemporary: false)
        }

        if let text = await provider.extractText() {
            return await ShelfItem(kind: .text(string: text), isTemporary: false)
        }

        if let data = await provider.loadData() {
            guard let tempDataURL = await TemporaryFileStorageService.shared.createTempFile(for: .data(data, suggestedName: provider.suggestedName)) else {
                return nil
            }
            return await fileItem(for: tempDataURL, isTemporary: true)
        }

        if let fileURL = await provider.extractItem() {
            return await fileItem(for: fileURL, isTemporary: false)
        }

        return nil
    }

    /// Builds a `.file` item, recording the path alongside the bookmark so that
    /// dedup, drag-out and the context menu never have to resolve the bookmark
    /// on the main actor.
    private static func fileItem(for url: URL, isTemporary: Bool) async -> ShelfItem? {
        guard let bookmark = createBookmark(for: url) else { return nil }
        return await ShelfItem(
            kind: .file(bookmark: bookmark),
            isTemporary: isTemporary,
            cachedPath: url.standardizedFileURL.path
        )
    }

    private static func createBookmark(for url: URL) -> Data? {
        return (try? Bookmark(url: url))?.data
    }
}

/// Tracks the active Quick Share drop target view per notch window so the
/// root AppKit `NSHostingView` can route drags deterministically on macOS 27
/// without competing SwiftUI `.onDrop` handlers.
@MainActor
final class NotchQuickShareDropRegistry {
    static let shared = NotchQuickShareDropRegistry()

    struct Entry {
        weak var view: NSView?
        var onDrop: (ShelfDropService.PasteboardPayload) -> Void
    }

    private var entries: [ObjectIdentifier: Entry] = [:]

    func register(view: NSView, onDrop: @escaping (ShelfDropService.PasteboardPayload) -> Void) {
        guard let window = view.window else { return }
        entries[ObjectIdentifier(window)] = Entry(view: view, onDrop: onDrop)
    }

    func unregister(view: NSView) {
        entries = entries.filter { _, entry in
            guard let existing = entry.view else { return false }
            return existing !== view
        }
    }

    func matchingEntry(in window: NSWindow, windowPoint: NSPoint) -> Entry? {
        guard let entry = entries[ObjectIdentifier(window)],
              let view = entry.view,
              view.window === window,
              !view.isHiddenOrHasHiddenAncestor else {
            return nil
        }
        let local = view.convert(windowPoint, from: nil)
        return view.bounds.contains(local) ? entry : nil
    }
}
