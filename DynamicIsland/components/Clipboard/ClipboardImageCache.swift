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
import Foundation
import ImageIO

/// Bounded cache of downsampled clipboard thumbnails and preview images decoded
/// off the main thread via ImageIO. Prevents multi-hundred-MB full-resolution bitmap
/// retention and eliminates repeated main-thread disk reads/PNG decodes when reopening
/// the panel or hovering between items.
final class ClipboardImageCache: @unchecked Sendable {
    static let shared = ClipboardImageCache()

    static let thumbnailMaxPixelSize = 460
    static let previewMaxPixelSize = 720

    struct PreviewResult: Sendable {
        let image: NSImage?
        let pixelSize: CGSize?
        let byteCount: Int?
    }

    private struct CachedMetadata {
        let pixelSize: CGSize?
        let byteCount: Int?
    }

    private let imageCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        cache.totalCostLimit = 24 * 1024 * 1024 // 24 MB decoded bitmap budget
        return cache
    }()

    private let metadataLock = NSLock()
    private var metadataByItemID: [UUID: CachedMetadata] = [:]
    private var trackedKeysByItemID: [UUID: Set<NSString>] = [:]
    private var pruneEpoch: UInt64 = 0
    private var lastKeptIDs: Set<UUID>?

    init() {}

    /// Instant synchronous lookup for an already-decoded image (safe to call from SwiftUI `body`/init).
    func cachedImage(for itemID: UUID, maxPixelSize: Int) -> NSImage? {
        imageCache.object(forKey: cacheKey(for: itemID, maxPixelSize: maxPixelSize))
    }

    /// Loads a downsampled thumbnail off the main thread, returning immediately from cache when warm.
    func loadThumbnail(for item: ClipboardItem) async -> NSImage? {
        guard item.type == .image else { return nil }
        let maxPixels = Self.thumbnailMaxPixelSize
        if let hit = cachedImage(for: item.id, maxPixelSize: maxPixels) {
            return hit
        }
        let itemID = item.id
        let fileURL = item.imageFileName.map { ClipboardManager.clipboardDataDirectory.appendingPathComponent($0) }
        let startEpoch = currentPruneEpoch()
        return await Task.detached(priority: .userInitiated) {
            self.decodeAndCache(
                itemID: itemID,
                fileURL: fileURL,
                maxPixelSize: maxPixels,
                startEpoch: startEpoch
            ).image
        }.value
    }

    /// Loads a downsampled preview image plus pixel dimensions and byte size off the main thread.
    func loadPreview(for item: ClipboardItem) async -> PreviewResult {
        guard item.type == .image else {
            return PreviewResult(image: nil, pixelSize: nil, byteCount: nil)
        }
        let maxPixels = Self.previewMaxPixelSize
        if let hit = cachedImage(for: item.id, maxPixelSize: maxPixels),
           let meta = cachedMetadata(for: item.id) {
            return PreviewResult(image: hit, pixelSize: meta.pixelSize, byteCount: meta.byteCount)
        }
        let itemID = item.id
        let fileURL = item.imageFileName.map { ClipboardManager.clipboardDataDirectory.appendingPathComponent($0) }
        let startEpoch = currentPruneEpoch()
        return await Task.detached(priority: .userInitiated) {
            self.decodeAndCache(
                itemID: itemID,
                fileURL: fileURL,
                maxPixelSize: maxPixels,
                startEpoch: startEpoch
            )
        }.value
    }

    /// Evicts cached images and metadata for items no longer present in history or favorites.
    func prune(keeping validIDs: Set<UUID>) {
        metadataLock.lock()
        pruneEpoch &+= 1
        lastKeptIDs = validIDs
        let staleIDs = trackedKeysByItemID.keys.filter { !validIDs.contains($0) }
        for id in staleIDs {
            if let keys = trackedKeysByItemID.removeValue(forKey: id) {
                for key in keys {
                    imageCache.removeObject(forKey: key)
                }
            }
            metadataByItemID.removeValue(forKey: id)
        }
        metadataLock.unlock()
    }

    private func currentPruneEpoch() -> UInt64 {
        metadataLock.lock()
        defer { metadataLock.unlock() }
        return pruneEpoch
    }

    private func cacheKey(for itemID: UUID, maxPixelSize: Int) -> NSString {
        "\(itemID.uuidString)-\(maxPixelSize)" as NSString
    }

    private func cachedMetadata(for itemID: UUID) -> CachedMetadata? {
        metadataLock.lock()
        defer { metadataLock.unlock() }
        return metadataByItemID[itemID]
    }

    private func decodeAndCache(
        itemID: UUID,
        fileURL: URL?,
        maxPixelSize: Int,
        startEpoch: UInt64
    ) -> PreviewResult {
        let source: CGImageSource?
        let byteCount: Int?

        if let inMemory = ClipboardItem.inMemoryImage(for: itemID) {
            source = CGImageSourceCreateWithData(inMemory as CFData, nil)
            byteCount = inMemory.count
        } else if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            source = CGImageSourceCreateWithURL(fileURL as CFURL, nil)
            let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
            byteCount = (attrs?[.size] as? NSNumber)?.intValue
        } else {
            return PreviewResult(image: nil, pixelSize: nil, byteCount: nil)
        }

        guard let source else {
            return PreviewResult(image: nil, pixelSize: nil, byteCount: byteCount)
        }

        var pixelSize: CGSize?
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = props[kCGImagePropertyPixelWidth] as? CGFloat,
           let height = props[kCGImagePropertyPixelHeight] as? CGFloat,
           width > 0, height > 0 {
            pixelSize = CGSize(width: width, height: height)
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]

        let image: NSImage?
        let cost: Int
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            cost = cgImage.bytesPerRow * cgImage.height
            if pixelSize == nil {
                pixelSize = CGSize(width: cgImage.width, height: cgImage.height)
            }
        } else {
            image = nil
            cost = 0
        }

        let key = cacheKey(for: itemID, maxPixelSize: maxPixelSize)

        metadataLock.lock()
        let excludedByPrune = (pruneEpoch != startEpoch) && (lastKeptIDs.map { !$0.contains(itemID) } ?? false)
        if !excludedByPrune {
            if let image {
                imageCache.setObject(image, forKey: key, cost: cost)
            }
            metadataByItemID[itemID] = CachedMetadata(pixelSize: pixelSize, byteCount: byteCount)
            trackedKeysByItemID[itemID, default: []].insert(key)
        }
        metadataLock.unlock()

        return PreviewResult(image: image, pixelSize: pixelSize, byteCount: byteCount)
    }
}
