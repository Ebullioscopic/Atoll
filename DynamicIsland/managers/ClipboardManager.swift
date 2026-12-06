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
import CryptoKit
import Defaults
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// Clipboard item data structure
struct ClipboardItem: Identifiable, Codable {
    let id: UUID
    let type: ClipboardItemType
    let timestamp: Date
    let preview: String
    var isPinned: Bool = false

    private enum CodingKeys: String, CodingKey {
        case id
        case type
        case timestamp
        case preview
        case isPinned
        case stringData
        case imageFileName
        case fileURLs
        case rtfData
        case sourceAppBundleID
        case sourceAppName
        case contentHash
    }
    
    /// Image bytes for items captured while history persistence is off.
    ///
    /// Held here rather than written to `clipboardDataDirectory`, because the
    /// setting promises nothing reaches disk — and a PNG of whatever you copied
    /// is the most sensitive thing the clipboard handles. Keyed by item id and
    /// pruned as items leave, so it stays bounded by the history size.
    private static var inMemoryImages: [UUID: Data] = [:]
    private static let inMemoryImagesLock = NSLock()
    /// Refcounts and deferred cleanups for active lazy drag providers so history
    /// eviction/cleanup cannot delete a dragged image's bytes or backing file before
    /// the drop target invokes lazy materialization.
    private static var dragLeaseItemCounts: [UUID: Int] = [:]
    private static var deferredPruneItemIDs: Set<UUID> = []
    private static var dragLeaseFileCounts: [URL: Int] = [:]
    private static var deferredDeleteFileURLs: Set<URL> = []

    final class DragLease: @unchecked Sendable {
        private let itemID: UUID
        private let fileURL: URL?
        private let lock = NSLock()
        private var released = false

        fileprivate init(itemID: UUID, fileURL: URL?) {
            self.itemID = itemID
            self.fileURL = fileURL?.standardizedFileURL
        }

        func release() {
            lock.lock()
            guard !released else {
                lock.unlock()
                return
            }
            released = true
            lock.unlock()

            ClipboardItem.releaseDragLease(itemID: itemID, fileURL: fileURL)
        }

        deinit {
            release()
        }
    }

    static func acquireDragLease(itemID: UUID, fileURL: URL?) -> DragLease {
        let normalizedURL = fileURL?.standardizedFileURL
        inMemoryImagesLock.lock()
        dragLeaseItemCounts[itemID, default: 0] += 1
        deferredPruneItemIDs.remove(itemID)
        if let normalizedURL {
            dragLeaseFileCounts[normalizedURL, default: 0] += 1
            deferredDeleteFileURLs.remove(normalizedURL)
        }
        inMemoryImagesLock.unlock()
        return DragLease(itemID: itemID, fileURL: normalizedURL)
    }

    private static func releaseDragLease(itemID: UUID, fileURL: URL?) {
        var fileToDelete: URL?
        inMemoryImagesLock.lock()
        let remainingItem = (dragLeaseItemCounts[itemID] ?? 1) - 1
        if remainingItem <= 0 {
            dragLeaseItemCounts.removeValue(forKey: itemID)
            if deferredPruneItemIDs.remove(itemID) != nil {
                inMemoryImages.removeValue(forKey: itemID)
            }
        } else {
            dragLeaseItemCounts[itemID] = remainingItem
        }

        if let fileURL {
            let remainingFile = (dragLeaseFileCounts[fileURL] ?? 1) - 1
            if remainingFile <= 0 {
                dragLeaseFileCounts.removeValue(forKey: fileURL)
                if deferredDeleteFileURLs.remove(fileURL) != nil {
                    fileToDelete = fileURL
                }
            } else {
                dragLeaseFileCounts[fileURL] = remainingFile
            }
        }
        inMemoryImagesLock.unlock()

        if let fileToDelete {
            try? FileManager.default.removeItem(at: fileToDelete)
        }
    }

    /// Removes an image file immediately unless an active lazy drag provider holds a lease
    /// on it, in which case deletion is deferred until the last lease releases.
    static func removeImageFileIfUnleased(at fileURL: URL) {
        let normalizedURL = fileURL.standardizedFileURL
        inMemoryImagesLock.lock()
        let isLeased = (dragLeaseFileCounts[normalizedURL] ?? 0) > 0
        if isLeased {
            deferredDeleteFileURLs.insert(normalizedURL)
        }
        inMemoryImagesLock.unlock()

        if !isLeased {
            try? FileManager.default.removeItem(at: normalizedURL)
        }
    }

    private static let listDisplayTextCache: NSCache<NSUUID, NSString> = {
        let cache = NSCache<NSUUID, NSString>()
        cache.countLimit = 128
        return cache
    }()

    static func pruneInMemoryImages(keeping ids: Set<UUID>) {
        inMemoryImagesLock.lock()
        defer { inMemoryImagesLock.unlock() }
        for key in Array(inMemoryImages.keys) where !ids.contains(key) {
            if (dragLeaseItemCounts[key] ?? 0) > 0 {
                deferredPruneItemIDs.insert(key)
            } else {
                inMemoryImages.removeValue(forKey: key)
            }
        }
    }

    static func storeInMemoryImage(_ data: Data, for id: UUID) {
        inMemoryImagesLock.lock()
        defer { inMemoryImagesLock.unlock() }
        inMemoryImages[id] = data
    }

    static func inMemoryImage(for id: UUID) -> Data? {
        inMemoryImagesLock.lock()
        defer { inMemoryImagesLock.unlock() }
        return inMemoryImages[id]
    }

    static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // Store different types of data - avoid large binary data in UserDefaults
    let stringData: String?
    var imageFileName: String? // Store filename instead of data
    let fileURLs: [String]?
    let rtfData: Data? // RTF is typically small, so we can keep this
    let sourceAppBundleID: String?
    let sourceAppName: String?
    let contentHash: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.type = try container.decode(ClipboardItemType.self, forKey: .type)
        self.timestamp = try container.decode(Date.self, forKey: .timestamp)
        self.preview = try container.decode(String.self, forKey: .preview)
        self.isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        self.stringData = try container.decodeIfPresent(String.self, forKey: .stringData)
        self.imageFileName = try container.decodeIfPresent(String.self, forKey: .imageFileName)
        self.fileURLs = try container.decodeIfPresent([String].self, forKey: .fileURLs)
        self.rtfData = try container.decodeIfPresent(Data.self, forKey: .rtfData)
        self.sourceAppBundleID = try container.decodeIfPresent(String.self, forKey: .sourceAppBundleID)
        self.sourceAppName = try container.decodeIfPresent(String.self, forKey: .sourceAppName)
        self.contentHash = try container.decodeIfPresent(String.self, forKey: .contentHash)
    }

    init(
        stringData: String,
        type: ClipboardItemType,
        sourceAppBundleID: String? = nil,
        sourceAppName: String? = nil,
        timestamp: Date = Date()
    ) {
        self.id = UUID()
        self.stringData = stringData
        self.imageFileName = nil
        self.fileURLs = nil
        self.rtfData = nil
        self.sourceAppBundleID = sourceAppBundleID
        self.sourceAppName = sourceAppName
        self.contentHash = nil
        self.type = type
        self.timestamp = timestamp
        self.preview = ClipboardItem.generatePreview(stringData: stringData, type: type)
    }

    init(
        imageData: Data,
        sourceAppBundleID: String? = nil,
        sourceAppName: String? = nil,
        contentHash: String? = nil,
        timestamp: Date = Date()
    ) {
        self.id = UUID()
        self.stringData = nil
        self.fileURLs = nil
        self.rtfData = nil
        self.sourceAppBundleID = sourceAppBundleID
        self.sourceAppName = sourceAppName
        self.contentHash = contentHash ?? Self.sha256Hex(imageData)
        self.type = .image
        self.timestamp = timestamp

        let sizeDescription = ByteCountFormatter.string(fromByteCount: Int64(imageData.count), countStyle: .file)

        guard Defaults[.persistClipboardHistory] else {
            // Session-only: keep the bytes in memory so the image never lands
            // in clipboardDataDirectory.
            self.imageFileName = nil
            self.preview = "Image (\(sizeDescription))"
            ClipboardItem.storeInMemoryImage(imageData, for: id)
            return
        }

        // Save image data to temporary file instead of storing in UserDefaults
        let fileName = "clipboard_image_\(UUID().uuidString).png"
        let fileURL = ClipboardManager.clipboardDataDirectory.appendingPathComponent(fileName)

        do {
            try imageData.write(to: fileURL)
            self.imageFileName = fileName
            self.preview = "Image (\(sizeDescription))"
        } catch {
            print("Failed to save image data: \(error)")
            // Retain bytes in memory when disk persistence fails so the entry stays
            // usable (preview/copy/drag) instead of leaving an unreadable stub.
            self.imageFileName = nil
            self.preview = "Image (\(sizeDescription))"
            ClipboardItem.storeInMemoryImage(imageData, for: id)
        }
    }

    init(
        fileURLs: [String],
        sourceAppBundleID: String? = nil,
        sourceAppName: String? = nil,
        timestamp: Date = Date()
    ) {
        self.id = UUID()
        self.stringData = nil
        self.imageFileName = nil
        self.fileURLs = fileURLs
        self.rtfData = nil
        self.sourceAppBundleID = sourceAppBundleID
        self.sourceAppName = sourceAppName
        self.contentHash = nil
        self.type = .file
        self.timestamp = timestamp

        if fileURLs.count == 1, let url = URL(string: fileURLs.first!) {
            self.preview = url.lastPathComponent
        } else {
            self.preview = "\(fileURLs.count) files"
        }
    }

    init(
        rtfData: Data,
        plainText: String,
        sourceAppBundleID: String? = nil,
        sourceAppName: String? = nil,
        timestamp: Date = Date()
    ) {
        // RTF data is typically small, so we can keep it in UserDefaults
        self.id = UUID()
        self.stringData = plainText
        self.imageFileName = nil
        self.fileURLs = nil
        self.rtfData = rtfData.count > ClipboardManager.maxRTFBytes ? nil : rtfData // Skip very large RTF files
        self.sourceAppBundleID = sourceAppBundleID
        self.sourceAppName = sourceAppName
        self.contentHash = nil
        self.type = .rtf
        self.timestamp = timestamp
        self.preview = String(plainText.prefix(50))
    }

    /// True when the image's bytes can still be retrieved from memory or disk.
    var hasRetrievableImageData: Bool {
        if ClipboardItem.inMemoryImage(for: id) != nil { return true }
        guard let fileName = imageFileName else { return false }
        let fileURL = ClipboardManager.clipboardDataDirectory.appendingPathComponent(fileName)
        return FileManager.default.fileExists(atPath: fileURL.path)
    }
    
    // Helper to get image data from memory or file
    func getImageData() -> Data? {
        if let inMemory = ClipboardItem.inMemoryImage(for: id) { return inMemory }
        guard let fileName = imageFileName else { return nil }
        let fileURL = ClipboardManager.clipboardDataDirectory.appendingPathComponent(fileName)
        return try? Data(contentsOf: fileURL)
    }
    
    // Helper to check if this item has the same content as another
    func isSameContent(as other: ClipboardItem) -> Bool {
        return stringData == other.stringData &&
               imageFileName == other.imageFileName &&
               fileURLs == other.fileURLs &&
               type == other.type
    }
    
    static let listDisplayCharacterLimit = 360
    static let fullPreviewCharacterLimit = 20_000

    /// Clean, bounded display text for list rows, cached per item ID so mouse hover
    /// transitions never re-split or re-normalize strings inside SwiftUI `body`.
    var listDisplayText: String {
        let key = id as NSUUID
        if let cached = Self.listDisplayTextCache.object(forKey: key) {
            return cached as String
        }
        let computed: String
        switch type {
        case .text, .rtf, .unknown:
            let raw = stringData ?? preview
            let normalized = Self.normalizeForListDisplay(raw, maxLength: Self.listDisplayCharacterLimit)
            computed = normalized.isEmpty ? preview : normalized
        case .url:
            let raw = (stringData ?? preview).trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty {
                computed = preview
            } else if raw.count > Self.listDisplayCharacterLimit {
                computed = String(raw.prefix(Self.listDisplayCharacterLimit))
            } else {
                computed = raw
            }
        case .image, .file:
            computed = preview
        }
        Self.listDisplayTextCache.setObject(computed as NSString, forKey: key)
        return computed
    }

    struct FullPreviewContent: Equatable {
        let text: String
        let isTruncated: Bool
        let totalCharacterCount: Int
    }

    private final class FullPreviewContentBox: NSObject {
        let value: FullPreviewContent
        init(_ value: FullPreviewContent) {
            self.value = value
        }
    }

    private static let fullPreviewContentCache: NSCache<NSUUID, FullPreviewContentBox> = {
        let cache = NSCache<NSUUID, FullPreviewContentBox>()
        cache.countLimit = 64
        return cache
    }()

    /// Bounded, whitespace-trimmed text and truncation metadata for the side preview panel
    /// so leading blank lines and huge pastes never leave blank voids or stall layout.
    /// Cached per item ID so repeated panel renders reuse the normalized result.
    /// Pasting still uses raw `stringData`.
    var fullPreviewContent: FullPreviewContent {
        let key = id as NSUUID
        if let cached = Self.fullPreviewContentCache.object(forKey: key) {
            return cached.value
        }
        let raw = stringData ?? preview
        let computed = Self.fullPreviewRepresentation(for: raw, maxLength: Self.fullPreviewCharacterLimit)
        Self.fullPreviewContentCache.setObject(FullPreviewContentBox(computed), forKey: key)
        return computed
    }

    var fullPreviewText: String {
        fullPreviewContent.text
    }

    var isFullPreviewTruncated: Bool {
        fullPreviewContent.isTruncated
    }

    var fullCharacterCount: Int {
        fullPreviewContent.totalCharacterCount
    }

    /// Trims leading/trailing whitespace and newlines, trims trailing spaces on each line,
    /// and collapses runs of multiple blank lines into a single blank line while preserving
    /// leading indentation on non-blank lines. Applies the `maxLength` budget before appending
    /// so multi-megabyte single lines never allocate past `maxLength`.
    static func fullPreviewRepresentation(
        for text: String,
        maxLength: Int = fullPreviewCharacterLimit
    ) -> FullPreviewContent {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            let total = text.count
            if total > maxLength {
                return FullPreviewContent(
                    text: String(text.prefix(maxLength)),
                    isTruncated: true,
                    totalCharacterCount: total
                )
            }
            return FullPreviewContent(
                text: text,
                isTruncated: false,
                totalCharacterCount: total
            )
        }

        var result = ""
        result.reserveCapacity(min(trimmed.count, maxLength))
        var remaining = maxLength
        var totalCount = 0
        var isTruncated = false
        var consecutiveBlankLines = 0
        var isFirstLine = true

        trimmed.enumerateLines { line, _ in
            let isBlank = line.trimmingCharacters(in: .whitespaces).isEmpty
            if isBlank {
                consecutiveBlankLines += 1
                if consecutiveBlankLines > 1 { return }
            } else {
                consecutiveBlankLines = 0
            }

            if !isFirstLine {
                totalCount += 1
                if remaining > 0 {
                    result.append("\n")
                    remaining -= 1
                } else {
                    isTruncated = true
                }
            }
            isFirstLine = false

            if !isBlank {
                var end = line.endIndex
                while end > line.startIndex {
                    let prev = line.index(before: end)
                    if line[prev].isWhitespace {
                        end = prev
                    } else {
                        break
                    }
                }
                let segment = line[..<end]
                let segmentCount = segment.count
                totalCount += segmentCount

                if remaining > 0 {
                    if segmentCount <= remaining {
                        result.append(contentsOf: segment)
                        remaining -= segmentCount
                    } else {
                        result.append(contentsOf: segment.prefix(remaining))
                        remaining = 0
                        isTruncated = true
                    }
                } else if segmentCount > 0 {
                    isTruncated = true
                }
            }
        }

        return FullPreviewContent(
            text: result,
            isTruncated: isTruncated,
            totalCharacterCount: totalCount
        )
    }

    static func normalizeForFullPreview(_ text: String, maxLength: Int = fullPreviewCharacterLimit) -> String {
        fullPreviewRepresentation(for: text, maxLength: maxLength).text
    }

    func matchesSearch(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        if preview.localizedCaseInsensitiveContains(query) { return true }
        if let stringData, stringData.localizedCaseInsensitiveContains(query) { return true }
        if type.displayName.localizedCaseInsensitiveContains(query) { return true }
        if let sourceAppName, sourceAppName.localizedCaseInsensitiveContains(query) { return true }
        if let fileURLs, fileURLs.contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return true }
        return false
    }

    /// Trims leading/trailing whitespace and collapses internal whitespace/newlines into
    /// single spaces for crisp single-line list rows, scanning only a bounded prefix of huge strings.
    static func normalizeForListDisplay(_ text: String, maxLength: Int = listDisplayCharacterLimit) -> String {
        let afterLeading = text.drop(while: { $0.isWhitespace || $0.isNewline })
        guard !afterLeading.isEmpty else { return "" }

        // Take a slightly larger bounded window before normalizing so collapsing runs of
        // whitespace still yields up to `maxLength` useful characters without scanning huge strings.
        let sample = String(afterLeading.prefix(maxLength * 2))

        let collapsed = sample
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        if collapsed.count > maxLength {
            return String(collapsed.prefix(maxLength))
        }
        return collapsed
    }

    static func generatePreview(stringData: String, type: ClipboardItemType) -> String {
        switch type {
        case .text:
            return String(stringData.prefix(50))
        case .url:
            if let url = URL(string: stringData) {
                return url.lastPathComponent.isEmpty ? url.host ?? stringData : url.lastPathComponent
            }
            return String(stringData.prefix(50))
        case .file:
            if let url = URL(string: stringData) {
                return url.lastPathComponent
            }
            return "File"
        case .image:
            return "Image"
        case .rtf:
            return String(stringData.prefix(50))
        case .unknown:
            return String(stringData.prefix(50))
        }
    }
}

enum ClipboardItemType: String, CaseIterable, Codable {
    case text = "text"
    case url = "url"
    case file = "file"
    case image = "image"
    case rtf = "rtf"
    case unknown = "unknown"
    
    var icon: String {
        switch self {
        case .text: return "doc.text"
        case .url: return "link"
        case .file: return "doc"
        case .image: return "photo"
        case .rtf: return "doc.richtext"
        case .unknown: return "questionmark.circle"
        }
    }
    
    var displayName: String {
        switch self {
        case .text: return String(localized: "Text")
        case .url: return String(localized: "URL")
        case .file: return String(localized: "File")
        case .image: return String(localized: "Image")
        case .rtf: return String(localized: "Rich Text")
        case .unknown: return String(localized: "Unknown")
        }
    }
}

class ClipboardManager: ObservableObject {
    static let shared = ClipboardManager()
    
    @Published var clipboardHistory: [ClipboardItem] = []
    @Published var pinnedItems: [ClipboardItem] = []
    @Published var isMonitoring: Bool = false
    @Published private(set) var lastCopiedItemDate: Date?
    /// True while a clipboard item is being dragged out; keeps the notch open
    /// (see `shouldPreventAutoClose`). SwiftUI `.onDrag` has no drag-end callback,
    /// so a bounded timeout releases it in case a drop is never observed.
    @Published var isDraggingItem: Bool = false
    private var dragResetWork: DispatchWorkItem?

    private var timer: Timer?
    private var lastChangeCount: Int = 0
    private var persistenceCancellable: AnyCancellable?
    private var activityGateCancellable: AnyCancellable?
    private var workspaceActivateObserver: NSObjectProtocol?
    private var lastExternalRegularApp: (bundleID: String, name: String?)?

    /// 1 s (with tolerance) is ample for clipboard capture and wakes the app
    /// half as often as the previous 0.5 s poll.
    private let pollInterval: TimeInterval = 1.0

    static let maxRTFBytes = 100_000
    static let maxHTMLBytes = 150_000

    /// Serial queue for offloading history JSON encoding off the main thread.
    /// Generation counter ensures an in-flight async save never writes after
    /// persistence is disabled or `removeStoredHistory()` runs.
    private static let persistenceQueue = DispatchQueue(label: "com.atoll.clipboard.persistence", qos: .utility)
    private static let persistenceGenerationLock = NSLock()
    private static var persistenceGeneration: UInt64 = 0

    /// Monotonically incremented whenever monitoring starts or stops so pending
    /// asynchronous HTML conversions from an ended session never commit late.
    private var monitoringSessionID: UInt64 = 0

    /// Coalesces bursts of history mutations into one JSON encode + write.
    private var saveHistoryDebounceTimer: Timer?
    private let saveHistoryDebounceInterval: TimeInterval = 0.75
    private var didRegisterTerminationFlush = false
    
    // Use configurable history size from settings
    private var maxHistoryItems: Int {
        return Defaults[.clipboardHistorySize]
    }
    
    // Computed properties for filtered lists
    var regularHistory: [ClipboardItem] {
        clipboardHistory.filter { !$0.isPinned }
    }
    
    var pinnedHistory: [ClipboardItem] {
        pinnedItems
    }
    
    // Directory for storing clipboard data files
    static var clipboardDataDirectory: URL { directoryOverride ?? defaultDataDirectory }

    /// Where the tests point this instead of the user's own Documents folder.
    ///
    /// The transition tests turn persistence off, which deletes every unpinned
    /// image file in this directory -- so with no override, running the suite
    /// deletes the clipboard images of whoever ran it.
    static var directoryOverride: URL?

    private static let defaultDataDirectory: URL = {
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let clipboardDir = documentsPath.appendingPathComponent("ClipboardData")
        
        // Create directory if it doesn't exist
        try? FileManager.default.createDirectory(at: clipboardDir, withIntermediateDirectories: true)
        
        return clipboardDir
    }()
    
    private init() {
        lastChangeCount = NSPasteboard.general.changeCount
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           let info = Self.externalRegularAppInfo(from: frontmost) {
            lastExternalRegularApp = info
        }
        workspaceActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let info = Self.externalRegularAppInfo(from: app) else { return }
            self.lastExternalRegularApp = info
        }
        loadHistoryFromDefaults()
        cleanupOldFiles()
        observeHistoryPersistence()
    }

    /// Turning persistence off has to erase what is already on disk, otherwise
    /// the setting would only stop *future* writes and leave the existing
    /// history — the very thing the user asked not to keep — sitting in
    /// UserDefaults until something happened to overwrite it.
    private func observeHistoryPersistence() {
        persistenceCancellable = Defaults.publisher(.persistClipboardHistory, options: [])
            .sink { [weak self] change in
                guard let self else { return }
                if change.newValue {
                    // Session-only images have no file yet; give them one so
                    // they survive the restart the user just opted into.
                    self.persistInMemoryImages()
                    self.saveHistoryToDefaults()
                    self.savePinnedItemsToDefaults()
                } else {
                    // A debounced write still pending from before the switch
                    // must not land after the history was erased.
                    self.saveHistoryDebounceTimer?.invalidate()
                    self.saveHistoryDebounceTimer = nil
                    // Take the bytes into memory before the files go, or the
                    // items still on screen lose their images mid-session.
                    self.retainImagesInMemory()
                    ClipboardManager.removeStoredHistory()
                    self.removeUnpinnedImageFiles()
                }
            }
    }

    private static func currentPersistenceGeneration() -> UInt64 {
        persistenceGenerationLock.lock()
        defer { persistenceGenerationLock.unlock() }
        return persistenceGeneration
    }

    private static func bumpPersistenceGeneration() {
        persistenceGenerationLock.lock()
        persistenceGeneration &+= 1
        persistenceGenerationLock.unlock()
    }

    /// Test helper to synchronize with or block `persistenceQueue` deterministically.
    static func enqueueOnPersistenceQueueForTesting(_ work: @escaping () -> Void) {
        persistenceQueue.async(execute: work)
    }

    static func drainPersistenceQueueForTesting() {
        persistenceQueue.sync {}
    }

    /// Test hook to invalidate the generation of any already-queued background save
    /// without toggling `Defaults[.persistClipboardHistory]`.
    static func invalidatePendingPersistenceGenerationForTesting() {
        bumpPersistenceGeneration()
    }

    private static func removeStoredHistory() {
        bumpPersistenceGeneration()
        persistenceQueue.sync {
            UserDefaults.standard.removeObject(forKey: "ClipboardHistory")
        }
    }

    /// Reads every history image into the in-memory store so the entries keep
    /// rendering and re-copying after their files are deleted.
    private func retainImagesInMemory() {
        for item in clipboardHistory {
            guard item.imageFileName != nil, let data = item.getImageData() else { continue }
            ClipboardItem.storeInMemoryImage(data, for: item.id)
        }
    }

    /// Gives session-only images a file on disk, so turning persistence back on
    /// keeps the images the current session captured rather than restoring
    /// entries whose picture is gone.
    private func persistInMemoryImages() {
        for index in clipboardHistory.indices where clipboardHistory[index].imageFileName == nil {
            clipboardHistory[index].imageFileName = persistImageFile(for: clipboardHistory[index].id)
        }

        for index in pinnedItems.indices where pinnedItems[index].imageFileName == nil {
            pinnedItems[index].imageFileName = persistImageFile(for: pinnedItems[index].id)
        }
    }

    /// Deletes image files written while persistence was on, so turning the
    /// setting off does not leave PNGs of past copies behind. Files backing
    /// pinned items are kept: pinning is an explicit request to keep something,
    /// and this setting is about history.
    private func removeUnpinnedImageFiles() {
        ClipboardManager.removeUnpinnedImageFiles(
            keeping: Set(pinnedItems.compactMap { $0.imageFileName })
        )
    }

    /// Erases saved history at launch when persistence is off, without building
    /// the manager. The instance is created lazily — often not until the user
    /// opens the clipboard, sometimes never — so leaving this to `init` would
    /// let history the user asked not to keep sit on disk for the whole
    /// session.
    static func purgeStoredHistoryIfPersistenceDisabled() {
        guard !Defaults[.persistClipboardHistory] else { return }
        removeStoredHistory()
        // The stored list was only half of it. The images it referred to are
        // separate PNGs, and this runs at launch precisely because the manager
        // is lazy -- so nothing else was going to delete them either, and the
        // pictures a user asked not to keep sat in Documents all session.
        removeUnpinnedImageFiles(keeping: storedPinnedImageFileNames())
    }

    /// The image files the *saved* pinned items refer to.
    ///
    /// Read from disk rather than from `pinnedItems`, because the purge above
    /// runs before there is a manager to ask -- which is the whole reason it
    /// is a launch step.
    private static func storedPinnedImageFileNames() -> Set<String> {
        guard let data = UserDefaults.standard.data(forKey: "ClipboardPinnedItems"),
              let pinned = try? JSONDecoder().decode([ClipboardItem].self, from: data) else {
            return []
        }
        return Set(pinned.compactMap { $0.imageFileName })
    }

    /// Deletes every image in the data directory except the ones named.
    ///
    /// Pinning is a request to keep something regardless of the history
    /// setting, so a pinned item's file survives.
    private static func removeUnpinnedImageFiles(keeping keep: Set<String>) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: clipboardDataDirectory,
            includingPropertiesForKeys: nil
        ) else { return }

        for file in files where !keep.contains(file.lastPathComponent) {
            ClipboardItem.removeImageFileIfUnleased(at: file)
        }
    }
    
    deinit {
        if let workspaceActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceActivateObserver)
        }
        stopMonitoring()
    }
    
    // MARK: - Public Methods
    
    @MainActor
    func startMonitoring() {
        guard !isMonitoring else { return }
        
        isMonitoring = true
        monitoringSessionID &+= 1
        registerTerminationFlush()
        // The pasteboard cannot change while the displays sleep, so stop the
        // poll entirely instead of waking the app for nothing, and catch up
        // with one check on wake.
        activityGateCancellable = ActivityGate.shared.$shouldSuspendBackgroundWork
            .removeDuplicates()
            .sink { [weak self] suspended in
                guard let self, self.isMonitoring else { return }
                if suspended {
                    self.stopPollTimer()
                } else {
                    self.startPollTimer()
                    self.checkClipboard()
                }
            }
    }
    
    func stopMonitoring() {
        isMonitoring = false
        monitoringSessionID &+= 1
        activityGateCancellable?.cancel()
        activityGateCancellable = nil
        stopPollTimer()
        flushPendingHistorySave(synchronous: true)
    }

    private func startPollTimer() {
        guard timer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            self?.checkClipboard()
        }
        timer.tolerance = pollInterval * 0.2
        self.timer = timer
    }

    private func stopPollTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func registerTerminationFlush() {
        guard !didRegisterTerminationFlush else { return }
        didRegisterTerminationFlush = true
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.flushPendingHistorySave(synchronous: true)
        }
    }
    
    /// Mark a drag-out as in progress and arm a bounded safety reset. SwiftUI `.onDrag`
    /// exposes no drag-end callback, so the notch is held open until this timeout fires;
    /// a true completion callback would require an AppKit `NSDraggingSource` (intentionally
    /// avoided here — see `ClipboardDragging.swift`).
    ///
    /// The window is a trade-off: too short and the notch closes mid-drag on a slow drag;
    /// too long and it stays pinned open (a leak) if the drop never completes. 8s comfortably
    /// covers a realistic drag-and-drop while keeping the worst-case leak short.
    static let dragSafetyResetTimeout: TimeInterval = 8.0

    func markDragStart() {
        isDraggingItem = true
        dragResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.isDraggingItem = false }
        dragResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.dragSafetyResetTimeout, execute: work)
    }

    private static func pasteboardType(forImageData data: Data) -> NSPasteboard.PasteboardType {
        let bytes = [UInt8](data.prefix(4))
        if bytes.count >= 4 {
            // PNG: 89 50 4E 47
            if bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
                return .png
            }
            // TIFF: II*\0 (little-endian) or MM\0* (big-endian)
            if (bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 0x2A && bytes[3] == 0x00)
                || (bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[2] == 0x00 && bytes[3] == 0x2A) {
                return .tiff
            }
        }
        if bytes.count >= 2 && bytes[0] == 0xFF && bytes[1] == 0xD8 {
            return jpegPasteboardType
        }
        return .png
    }

    @discardableResult
    func copyToClipboard(_ item: ClipboardItem) -> Bool {
        let pasteboard = NSPasteboard.general

        // Prepare payload before clearing the pasteboard so an unavailable item
        // (e.g. an image whose backing file disappeared) preserves the current pasteboard.
        switch item.type {
        case .text, .url, .unknown:
            guard let stringData = item.stringData else { return false }
            pasteboard.clearContents()
            guard pasteboard.setString(stringData, forType: .string) else { return false }
        case .image:
            guard let imageData = item.getImageData(), !imageData.isEmpty else { return false }
            let imageType = Self.pasteboardType(forImageData: imageData)
            pasteboard.clearContents()
            guard pasteboard.setData(imageData, forType: imageType) else { return false }
        case .file:
            let urls = (item.fileURLs ?? []).compactMap { URL(string: $0) }
            guard !urls.isEmpty else { return false }
            pasteboard.clearContents()
            guard pasteboard.writeObjects(urls as [NSPasteboardWriting]) else { return false }
        case .rtf:
            guard item.rtfData != nil || item.stringData != nil else { return false }
            pasteboard.clearContents()
            var wrote = false
            if let rtfData = item.rtfData {
                wrote = pasteboard.setData(rtfData, forType: .rtf) || wrote
            }
            if let stringData = item.stringData {
                wrote = pasteboard.setString(stringData, forType: .string) || wrote
            }
            guard wrote else { return false }
        }

        lastChangeCount = pasteboard.changeCount
        return true
    }

    func deleteItem(_ item: ClipboardItem) {
        // Clean up associated files
        if let fileName = item.imageFileName {
            let fileURL = ClipboardManager.clipboardDataDirectory.appendingPathComponent(fileName)
            ClipboardItem.removeImageFileIfUnleased(at: fileURL)
        }
        
        clipboardHistory.removeAll { $0.id == item.id }
        saveHistoryToDefaults()
    }

    /// Permanently removes a favorite without moving it back into regular history.
    func deletePinnedItem(_ item: ClipboardItem) {
        if let fileName = item.imageFileName {
            let fileURL = ClipboardManager.clipboardDataDirectory.appendingPathComponent(fileName)
            ClipboardItem.removeImageFileIfUnleased(at: fileURL)
        }

        pinnedItems.removeAll { $0.id == item.id }
        savePinnedItemsToDefaults()
        let keepIDs = Set(clipboardHistory.map { $0.id }).union(pinnedItems.map { $0.id })
        ClipboardItem.pruneInMemoryImages(keeping: keepIDs)
        ClipboardImageCache.shared.prune(keeping: keepIDs)
    }
    
    func clearHistory() {
        // Clean up all associated files
        for item in clipboardHistory {
            if let fileName = item.imageFileName {
                let fileURL = ClipboardManager.clipboardDataDirectory.appendingPathComponent(fileName)
                ClipboardItem.removeImageFileIfUnleased(at: fileURL)
            }
        }
        
        clipboardHistory.removeAll()
        saveHistoryToDefaults()
    }
    
    /// Clears favorites, deleting the image files behind them.
    ///
    /// Callers used to empty `pinnedItems` and save directly, which left the
    /// PNG of every pinned image orphaned in `clipboardDataDirectory` forever —
    /// `clearHistory()` deletes files, this path did not.
    func clearPinnedItems() {
        for item in pinnedItems {
            guard let fileName = item.imageFileName else { continue }
            let fileURL = ClipboardManager.clipboardDataDirectory.appendingPathComponent(fileName)
            ClipboardItem.removeImageFileIfUnleased(at: fileURL)
        }

        pinnedItems.removeAll()
        savePinnedItemsToDefaults()
        let keepIDs = Set(clipboardHistory.map { $0.id })
        ClipboardItem.pruneInMemoryImages(keeping: keepIDs)
        ClipboardImageCache.shared.prune(keeping: keepIDs)
    }

    func pinItem(_ item: ClipboardItem) {
        // Update the item to be pinned
        var pinnedItem = item
        pinnedItem.isPinned = true
        
        // Remove from regular history if it exists there
        clipboardHistory.removeAll { $0.id == item.id }
        
        // Add to pinned items if not already there
        if !pinnedItems.contains(where: { $0.id == item.id }) {
            // While history is not being saved an image lives only in memory,
            // with no file behind it -- but the pinned record about to be
            // written names a file, and a restart would restore a pinned
            // entry with no picture in it. Pinning is a request to keep this
            // one thing, so this one image gets a file. The rest of the
            // session-only history stays in memory, since none of it was
            // asked to be kept.
            if pinnedItem.type == .image, pinnedItem.imageFileName == nil {
                pinnedItem.imageFileName = persistImageFile(for: pinnedItem.id)
            }
            pinnedItems.append(pinnedItem)
        }
        
        saveHistoryToDefaults()
        savePinnedItemsToDefaults()
    }

    /// Writes an in-memory image out and returns the file's name, or nil when
    /// there are no bytes held for the item or the write fails.
    private func persistImageFile(for id: UUID) -> String? {
        guard let data = ClipboardItem.inMemoryImage(for: id) else { return nil }
        let name = "clipboard_image_\(UUID().uuidString).png"
        let url = ClipboardManager.clipboardDataDirectory.appendingPathComponent(name)
        do {
            try data.write(to: url)
            return name
        } catch {
            print("Failed to persist clipboard image: \(error)")
            return nil
        }
    }
    
    func unpinItem(_ item: ClipboardItem) {
        // Remove from pinned items
        pinnedItems.removeAll { $0.id == item.id }
        
        // Update the item to be unpinned and add back to regular history
        var unpinnedItem = item
        unpinnedItem.isPinned = false
        
        // Add back to regular history at the top
        clipboardHistory.insert(unpinnedItem, at: 0)
        
        // Maintain history size limit
        if clipboardHistory.count > maxHistoryItems {
            let itemsToDelete = Array(clipboardHistory.dropFirst(maxHistoryItems))
            for oldItem in itemsToDelete {
                if let fileName = oldItem.imageFileName {
                    let fileURL = ClipboardManager.clipboardDataDirectory.appendingPathComponent(fileName)
                    ClipboardItem.removeImageFileIfUnleased(at: fileURL)
                }
            }
            clipboardHistory = Array(clipboardHistory.prefix(maxHistoryItems))
        }
        
        saveHistoryToDefaults()
        savePinnedItemsToDefaults()
    }
    
    func togglePin(for item: ClipboardItem) {
        if item.isPinned || pinnedItems.contains(where: { $0.id == item.id }) {
            unpinItem(item)
        } else {
            pinItem(item)
        }
    }
    
    /// Markers from the nspasteboard.org convention: password managers and
    /// other apps set them on content that should stay out of clipboard history.
    static let excludedPasteboardTypes: Set<NSPasteboard.PasteboardType> = [
        NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
        NSPasteboard.PasteboardType("org.nspasteboard.TransientType"),
        NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"),
    ]

    static func isExcludedFromHistory(_ types: [NSPasteboard.PasteboardType]) -> Bool {
        !excludedPasteboardTypes.isDisjoint(with: types)
    }

    /// Immediately captures any pending pasteboard change (e.g., before Atoll activates
    /// to show the clipboard panel) so `frontmostApplication` still reflects the source app.
    func checkClipboardNow() {
        guard isMonitoring else { return }
        checkClipboard()
    }

    // MARK: - Private Methods
    
    private func checkClipboard() {
        let pasteboard = NSPasteboard.general
        let currentChangeCount = pasteboard.changeCount
        
        guard currentChangeCount != lastChangeCount else { return }
        lastChangeCount = currentChangeCount
        
        let types = pasteboard.types ?? []
        guard !Self.isExcludedFromHistory(types) else { return }

        let availableTypes = Set(types)
        let sourceApp = currentSourceApp(from: pasteboard, availableTypes: availableTypes)
        let capturedAt = Date()
        let sessionID = monitoringSessionID
        guard let captured = captureCurrentClipboardPayload(
            from: pasteboard,
            availableTypes: availableTypes,
            sourceApp: sourceApp,
            capturedAt: capturedAt
        ) else { return }

        // The pasteboard may have changed owner while the item was read, so the
        // marker check above would not cover it. The next poll checks the new content.
        guard pasteboard.changeCount == currentChangeCount else { return }

        switch captured {
        case .item(let clipboardItem):
            if !clipboardHistory.contains(where: { isSameContent($0, clipboardItem) }) {
                addToHistory(clipboardItem)
            }
        case .image(let imageData, let hash):
            // Deduplicate BEFORE constructing ClipboardItem so duplicate images never
            // write an orphaned PNG to disk or trigger redundant disk reads.
            guard !containsDuplicateImage(hash: hash, data: imageData) else { return }
            let item = ClipboardItem(
                imageData: imageData,
                sourceAppBundleID: sourceApp.bundleID,
                sourceAppName: sourceApp.name,
                contentHash: hash,
                timestamp: capturedAt
            )
            addToHistory(item)
        case .deferredHTML(let htmlData, let fallbackPlain):
            captureHTMLAsynchronously(
                htmlData: htmlData,
                fallbackPlain: fallbackPlain,
                sourceApp: sourceApp,
                sessionID: sessionID,
                capturedAt: capturedAt
            )
        }
    }

    private enum CapturedClipboardPayload {
        case item(ClipboardItem)
        case image(data: Data, hash: String)
        case deferredHTML(htmlData: Data, fallbackPlain: String?)
    }

    private static let jpegPasteboardType = NSPasteboard.PasteboardType("public.jpeg")

    private func captureCurrentClipboardPayload(
        from pasteboard: NSPasteboard,
        availableTypes: Set<NSPasteboard.PasteboardType>,
        sourceApp: (bundleID: String?, name: String?),
        capturedAt: Date
    ) -> CapturedClipboardPayload? {
        // Step 1: Check type availability without materializing multi-MB payloads.
        let hasFileURLs = availableTypes.contains(.fileURL)
            || pasteboard.canReadObject(forClasses: [NSURL.self], options: nil)
        let hasImageTypes = availableTypes.contains(.png)
            || availableTypes.contains(.tiff)
            || availableTypes.contains(Self.jpegPasteboardType)

        // Priority 1: Real file URLs (from Finder). Image files are loaded as image data.
        if hasFileURLs {
            if let fileURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
                let realFileURLs = fileURLs.filter { url in
                    url.isFileURL &&
                    !url.path.contains("/.file/id=") &&
                    !url.path.contains("/tmp/") &&
                    !url.path.hasPrefix("/private/var/") &&
                    !url.path.contains("/ClipboardViewer") &&
                    FileManager.default.fileExists(atPath: url.path)
                }

                if !realFileURLs.isEmpty {
                    let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "bmp", "tiff", "tif", "webp", "heic", "heif"]
                    if let firstImageURL = realFileURLs.first(where: { imageExtensions.contains($0.pathExtension.lowercased()) }),
                       let rawData = try? Data(contentsOf: firstImageURL) {
                        let ext = firstImageURL.pathExtension.lowercased()
                        let imageData: Data
                        if ext == "png" {
                            imageData = rawData
                        } else {
                            imageData = Self.encodeAsPNG(rawData) ?? rawData
                        }
                        return .image(data: imageData, hash: ClipboardItem.sha256Hex(imageData))
                    }

                    let urlStrings = realFileURLs.map { $0.absoluteString }
                    return .item(ClipboardItem(
                        fileURLs: urlStrings,
                        sourceAppBundleID: sourceApp.bundleID,
                        sourceAppName: sourceApp.name,
                        timestamp: capturedAt
                    ))
                }
            }
        }

        // Priority 2: Direct image data without file URLs (screenshots, copy image).
        // Materialize each type at most ONCE instead of probing with data(forType:) twice.
        if hasImageTypes && !hasFileURLs {
            if availableTypes.contains(.png), let imageData = pasteboard.data(forType: .png) {
                return .image(data: imageData, hash: ClipboardItem.sha256Hex(imageData))
            }
            if availableTypes.contains(.tiff), let tiffData = pasteboard.data(forType: .tiff) {
                let pngData = Self.encodeAsPNG(tiffData) ?? tiffData
                return .image(data: pngData, hash: ClipboardItem.sha256Hex(pngData))
            }
            if availableTypes.contains(Self.jpegPasteboardType),
               let jpegData = pasteboard.data(forType: Self.jpegPasteboardType) {
                let pngData = Self.encodeAsPNG(jpegData) ?? jpegData
                return .image(data: pngData, hash: ClipboardItem.sha256Hex(pngData))
            }
        }

        let plainString = pasteboard.string(forType: .string)

        // Priority 3/4: Rich text (RTF or bounded HTML).
        // Prefer the pasteboard's plain string to avoid parsing RTF unnecessarily, and keep
        // plain text even when the RTF formatting payload exceeds `maxRTFBytes`.
        if availableTypes.contains(.rtf),
           let rtfData = pasteboard.data(forType: .rtf) {
            let plain: String?
            if let plainString, !plainString.isEmpty {
                plain = plainString
            } else {
                plain = NSAttributedString(rtf: rtfData, documentAttributes: nil)?.string
            }
            if let plain, !plain.isEmpty {
                if rtfData.count <= Self.maxRTFBytes {
                    return .item(ClipboardItem(
                        rtfData: rtfData,
                        plainText: plain,
                        sourceAppBundleID: sourceApp.bundleID,
                        sourceAppName: sourceApp.name,
                        timestamp: capturedAt
                    ))
                } else {
                    let type: ClipboardItemType = (plain.hasPrefix("http://") || plain.hasPrefix("https://")) ? .url : .text
                    return .item(ClipboardItem(
                        stringData: plain,
                        type: type,
                        sourceAppBundleID: sourceApp.bundleID,
                        sourceAppName: sourceApp.name,
                        timestamp: capturedAt
                    ))
                }
            }
        }

        // HTML without RTF (common from browsers/Electron): load asynchronously so WebKit
        // never blocks the main runloop, and skip oversized HTML that would exceed RTF limits anyway.
        if availableTypes.contains(.html),
           let htmlData = pasteboard.data(forType: .html),
           htmlData.count <= Self.maxHTMLBytes {
            return .deferredHTML(htmlData: htmlData, fallbackPlain: plainString)
        }

        // Plain-text URLs stay typed as `.url` when no usable rich representation exists.
        if let string = plainString, !string.isEmpty,
           string.hasPrefix("http://") || string.hasPrefix("https://") {
            return .item(ClipboardItem(
                stringData: string,
                type: .url,
                sourceAppBundleID: sourceApp.bundleID,
                sourceAppName: sourceApp.name,
                timestamp: capturedAt
            ))
        }

        // Priority 5: Plain text
        if let string = plainString, !string.isEmpty {
            return .item(ClipboardItem(
                stringData: string,
                type: .text,
                sourceAppBundleID: sourceApp.bundleID,
                sourceAppName: sourceApp.name,
                timestamp: capturedAt
            ))
        }

        // Priority 6: Document thumbnail paired with file URLs — ignore.
        if hasImageTypes && hasFileURLs {
            return nil
        }

        // Priority 7: URL strings
        if availableTypes.contains(.URL), let url = pasteboard.string(forType: .URL) {
            return .item(ClipboardItem(
                stringData: url,
                type: .url,
                sourceAppBundleID: sourceApp.bundleID,
                sourceAppName: sourceApp.name,
                timestamp: capturedAt
            ))
        }

        return nil
    }

    /// Converts single-frame image payloads (such as TIFF or JPEG) to PNG bytes using ImageIO.
    /// Returns `nil` for multi-image sources (e.g. multi-page TIFFs or animated GIFs) so callers
    /// can retain the original multi-frame bytes intact.
    static func encodeAsPNG(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return mutableData as Data
    }

    private func captureHTMLAsynchronously(
        htmlData: Data,
        fallbackPlain: String?,
        sourceApp: (bundleID: String?, name: String?),
        sessionID: UInt64,
        capturedAt: Date
    ) {
        NSAttributedString.loadFromHTML(
            data: htmlData,
            options: [.characterEncoding: String.Encoding.utf8.rawValue]
        ) { [weak self] attributed, _, _ in
            guard let self else { return }
            // Drop stale completions from a previous or stopped monitoring session,
            // while still preserving earlier copies when a newer copy arrives mid-parse.
            guard self.isMonitoring, self.monitoringSessionID == sessionID else { return }

            if let attributed, !attributed.string.isEmpty {
                if let rtf = try? attributed.data(
                    from: NSRange(location: 0, length: attributed.length),
                    documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
                ), rtf.count <= Self.maxRTFBytes {
                    let item = ClipboardItem(
                        rtfData: rtf,
                        plainText: attributed.string,
                        sourceAppBundleID: sourceApp.bundleID,
                        sourceAppName: sourceApp.name,
                        timestamp: capturedAt
                    )
                    if !self.clipboardHistory.contains(where: { self.isSameContent($0, item) }) {
                        self.addToHistory(item, preserveOrder: true)
                    }
                    return
                }
                let text = attributed.string
                let type: ClipboardItemType = (text.hasPrefix("http://") || text.hasPrefix("https://")) ? .url : .text
                let item = ClipboardItem(
                    stringData: text,
                    type: type,
                    sourceAppBundleID: sourceApp.bundleID,
                    sourceAppName: sourceApp.name,
                    timestamp: capturedAt
                )
                if !self.clipboardHistory.contains(where: { self.isSameContent($0, item) }) {
                    self.addToHistory(item, preserveOrder: true)
                }
                return
            }

            if let fallbackPlain, !fallbackPlain.isEmpty {
                let type: ClipboardItemType = (fallbackPlain.hasPrefix("http://") || fallbackPlain.hasPrefix("https://"))
                    ? .url
                    : .text
                let item = ClipboardItem(
                    stringData: fallbackPlain,
                    type: type,
                    sourceAppBundleID: sourceApp.bundleID,
                    sourceAppName: sourceApp.name,
                    timestamp: capturedAt
                )
                if !self.clipboardHistory.contains(where: { self.isSameContent($0, item) }) {
                    self.addToHistory(item, preserveOrder: true)
                }
            }
        }
    }

    /// O(1) per-item image duplicate check using SHA-256 content hashes (zero disk reads),
    /// falling back to byte equality only for legacy persisted items without a stored hash.
    /// Entries whose image bytes are no longer retrievable never suppress a fresh copy.
    private func containsDuplicateImage(hash: String, data: Data) -> Bool {
        for existing in clipboardHistory where existing.type == .image && existing.hasRetrievableImageData {
            if let existingHash = existing.contentHash {
                if existingHash == hash { return true }
            } else if existing.getImageData() == data {
                return true
            }
        }
        return false
    }

    /// Transient macOS UI/capture processes that should not steal source-app attribution
    /// from the app the user was actually copying or screenshotting.
    static let ignoredSourceBundleIDs: Set<String> = [
        "com.apple.screencaptureui",
        "com.apple.screenshot.launcher",
        "com.apple.systemuiserver",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.dock",
        "com.apple.loginwindow",
    ]

    /// Walks up from an embedded helper `.app` (e.g. Electron's `*.app/Contents/Frameworks/* Helper.app`)
    /// to the enclosing top-level `.app` bundle so its real bundle ID and app icon are resolved.
    static func enclosingAppInfo(for bundleURL: URL) -> (bundleID: String, name: String?)? {
        var topAppURL: URL?
        var current = bundleURL.standardizedFileURL
        while current.path != "/" {
            if current.pathExtension == "app" {
                topAppURL = current
            }
            let parent = current.deletingLastPathComponent()
            if parent == current { break }
            current = parent
        }
        guard let appURL = topAppURL,
              let bundle = Bundle(url: appURL),
              let bundleID = bundle.bundleIdentifier,
              !bundleID.isEmpty else {
            return nil
        }
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? appURL.deletingPathExtension().lastPathComponent
        return (bundleID, name)
    }

    private static func resolvedAppInfo(for app: NSRunningApplication) -> (bundleID: String, name: String?)? {
        if let bundleURL = app.bundleURL, let enclosing = enclosingAppInfo(for: bundleURL) {
            return (enclosing.bundleID, enclosing.name ?? app.localizedName)
        }
        guard let bundleID = app.bundleIdentifier, !bundleID.isEmpty else { return nil }
        return (bundleID, app.localizedName)
    }

    private static func externalRegularAppInfo(from app: NSRunningApplication) -> (bundleID: String, name: String?)? {
        guard app.activationPolicy == .regular,
              let info = resolvedAppInfo(for: app),
              info.bundleID != Bundle.main.bundleIdentifier,
              !ignoredSourceBundleIDs.contains(info.bundleID) else {
            return nil
        }
        return info
    }

    /// Finds the topmost onscreen normal-layer (layer 0) regular app window without requiring
    /// Screen Recording permission. Reliably identifies full-screen apps (including Electron apps)
    /// when `frontmostApplication` transiently reports `screencaptureui`, Atoll, a helper, or `nil`.
    private static func frontmostOnscreenRegularApp() -> (bundleID: String, name: String?)? {
        guard let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }

        for window in windowList {
            let layer = window[kCGWindowLayer as String] as? Int ?? -1
            let alpha = window[kCGWindowAlpha as String] as? Double ?? 1.0
            guard layer == 0,
                  alpha > 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let width = bounds["Width"] as? Double,
                  let height = bounds["Height"] as? Double,
                  width >= 50, height >= 50,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let app = NSRunningApplication(processIdentifier: pid),
                  let info = externalRegularAppInfo(from: app) else {
                continue
            }
            return info
        }
        return nil
    }

    private static func applicationName(forBundleID bundleID: String) -> String? {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        if let bundle = Bundle(url: appURL),
           let displayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String),
           !displayName.isEmpty {
            return displayName
        }
        return appURL.deletingPathExtension().lastPathComponent
    }

    private func currentSourceApp(
        from pasteboard: NSPasteboard,
        availableTypes: Set<NSPasteboard.PasteboardType> = []
    ) -> (bundleID: String?, name: String?) {
        if let sourceBundleID = pasteboard.string(forType: NSPasteboard.PasteboardType("org.nspasteboard.source")),
           !sourceBundleID.isEmpty,
           !Self.ignoredSourceBundleIDs.contains(sourceBundleID) {
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: sourceBundleID).first,
               let resolved = Self.resolvedAppInfo(for: running) {
                return (resolved.bundleID, resolved.name)
            }
            let name = Self.applicationName(forBundleID: sourceBundleID)
            return (sourceBundleID, name)
        }

        let isImageCapture = availableTypes.contains(.png)
            || availableTypes.contains(.tiff)
            || availableTypes.contains(Self.jpegPasteboardType)

        if let frontmost = NSWorkspace.shared.frontmostApplication,
           let info = Self.resolvedAppInfo(for: frontmost),
           !Self.ignoredSourceBundleIDs.contains(info.bundleID) {
            let isOwnApp = info.bundleID == Bundle.main.bundleIdentifier
            if isOwnApp {
                // Screenshots aren't authored by Atoll's own panel; prefer the last active
                // external app first, then fall back to onscreen window order.
                if isImageCapture || ClipboardPanelManager.shared.isPanelVisible {
                    if let last = lastExternalRegularApp {
                        return (last.bundleID, last.name)
                    }
                    if let onscreen = Self.frontmostOnscreenRegularApp() {
                        return (onscreen.bundleID, onscreen.name)
                    }
                    if isImageCapture {
                        return (nil, nil)
                    }
                }
                return (info.bundleID, info.name)
            }

            if frontmost.activationPolicy == .regular {
                return (info.bundleID, info.name)
            }
        }

        // Transient capture UI (`screencaptureui`), non-regular helper, or nil frontmost app
        // during a screenshot: prefer the last active external app first (avoids misattributing
        // to another display's window order), then fall back to onscreen window order.
        if let last = lastExternalRegularApp {
            return (last.bundleID, last.name)
        }
        if let onscreen = Self.frontmostOnscreenRegularApp() {
            return (onscreen.bundleID, onscreen.name)
        }
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           let info = Self.resolvedAppInfo(for: frontmost),
           !Self.ignoredSourceBundleIDs.contains(info.bundleID),
           info.bundleID != Bundle.main.bundleIdentifier {
            return (info.bundleID, info.name)
        }
        return (nil, nil)
    }

    private func addToHistory(_ item: ClipboardItem, preserveOrder: Bool = false) {
        let apply: () -> Void = { [weak self] in
            guard let self else { return }

            // Mutate a local copy and assign once so SwiftUI receives a single
            // `objectWillChange` emission instead of separate array mutations.
            var remaining: [ClipboardItem] = []
            remaining.reserveCapacity(self.clipboardHistory.count)
            var filesToRemove: [String] = []

            for existing in self.clipboardHistory {
                if self.isSameContent(existing, item) {
                    if let fileName = existing.imageFileName {
                        filesToRemove.append(fileName)
                    }
                    continue
                }
                remaining.append(existing)
            }

            if preserveOrder {
                let insertIndex = remaining.firstIndex(where: { $0.timestamp <= item.timestamp }) ?? remaining.endIndex
                remaining.insert(item, at: insertIndex)
            } else {
                remaining.insert(item, at: 0)
            }

            if remaining.count > self.maxHistoryItems {
                for dropped in remaining.dropFirst(self.maxHistoryItems) {
                    if let fileName = dropped.imageFileName {
                        filesToRemove.append(fileName)
                    }
                }
                remaining = Array(remaining.prefix(self.maxHistoryItems))
            }

            self.clipboardHistory = remaining
            if let newest = remaining.first {
                self.lastCopiedItemDate = newest.timestamp
            } else {
                self.lastCopiedItemDate = item.timestamp
            }
            self.saveHistoryToDefaults()

            if !filesToRemove.isEmpty {
                let dataDir = ClipboardManager.clipboardDataDirectory
                Self.persistenceQueue.async {
                    for fileName in filesToRemove {
                        ClipboardItem.removeImageFileIfUnleased(at: dataDir.appendingPathComponent(fileName))
                    }
                }
            }
        }

        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }
    
    // Helper to compare clipboard items for duplicates
    func isSameContent(_ item1: ClipboardItem, _ item2: ClipboardItem) -> Bool {
        if item1.type != item2.type { return false }
        
        switch item1.type {
        case .text, .url, .unknown:
            return item1.stringData == item2.stringData
        case .image:
            // Prefer O(1) SHA-256 hash comparison (zero disk I/O); fall back to full
            // bytes only when comparing legacy persisted items without a stored hash.
            if let hash1 = item1.contentHash, let hash2 = item2.contentHash {
                return hash1 == hash2
            }
            let data1 = item1.getImageData()
            let data2 = item2.getImageData()
            return data1 == data2
        case .file:
            return item1.fileURLs == item2.fileURLs
        case .rtf:
            return item1.stringData == item2.stringData && item1.rtfData == item2.rtfData
        }
    }
    
    // Clean up old image files that are no longer referenced
    private func cleanupOldFiles() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: ClipboardManager.clipboardDataDirectory, includingPropertiesForKeys: nil) else { return }
        
        // Pinned items live in the same directory; leaving them out here
        // deleted the image behind every favorite on the next launch.
        let referencedFiles = Set(clipboardHistory.compactMap { $0.imageFileName })
            .union(pinnedItems.compactMap { $0.imageFileName })
        
        for file in files {
            let fileName = file.lastPathComponent
            if !referencedFiles.contains(fileName) {
                ClipboardItem.removeImageFileIfUnleased(at: file)
            }
        }
    }
    
    // MARK: - Persistence
    
    private func saveHistoryToDefaults() {
        // Runs on every history mutation, so it is the natural place to drop
        // image bytes and decoded thumbnails for items that are no longer around.
        let keepIDs = Set(clipboardHistory.map { $0.id }).union(pinnedItems.map { $0.id })
        ClipboardItem.pruneInMemoryImages(keeping: keepIDs)
        ClipboardImageCache.shared.prune(keeping: keepIDs)

        guard Defaults[.persistClipboardHistory] else {
            // Keep the session's history in memory, but leave nothing behind.
            saveHistoryDebounceTimer?.invalidate()
            saveHistoryDebounceTimer = nil
            ClipboardManager.removeStoredHistory()
            return
        }

        // A single copy can mutate the history several times (dedup, insert,
        // trim); encode and write the whole list once after a short quiet period.
        saveHistoryDebounceTimer?.invalidate()
        saveHistoryDebounceTimer = Timer.scheduledTimer(withTimeInterval: saveHistoryDebounceInterval, repeats: false) { [weak self] _ in
            self?.flushPendingHistorySave()
        }
    }

    /// Writes a pending debounced history save now. Encodes JSON on a background
    /// serial queue unless `synchronous` is requested (termination / stopMonitoring),
    /// and checks both the generation counter and setting so a queued save never
    /// lands after persistence is disabled. When `synchronous` is true and no timer is
    /// pending, drains any already-queued write on `persistenceQueue`.
    func flushPendingHistorySave(synchronous: Bool = false) {
        guard let pending = saveHistoryDebounceTimer else {
            if synchronous {
                Self.persistenceQueue.sync {}
            }
            return
        }
        pending.invalidate()
        saveHistoryDebounceTimer = nil
        guard Defaults[.persistClipboardHistory] else {
            if synchronous {
                Self.persistenceQueue.sync {}
            }
            return
        }

        let snapshot = clipboardHistory
        if synchronous {
            Self.persistenceQueue.sync {
                guard Defaults[.persistClipboardHistory] else { return }
                if let encoded = try? JSONEncoder().encode(snapshot) {
                    UserDefaults.standard.set(encoded, forKey: "ClipboardHistory")
                }
            }
        } else {
            // Read the generation counter under its lightweight lock without joining
            // `persistenceQueue`, so an in-flight job never stalls the main run loop.
            let expectedGeneration = Self.currentPersistenceGeneration()
            Self.persistenceQueue.async {
                guard Self.currentPersistenceGeneration() == expectedGeneration,
                      Defaults[.persistClipboardHistory] else { return }
                if let encoded = try? JSONEncoder().encode(snapshot) {
                    UserDefaults.standard.set(encoded, forKey: "ClipboardHistory")
                }
            }
        }
    }
    
    func savePinnedItemsToDefaults() {
        if let encoded = try? JSONEncoder().encode(pinnedItems) {
            UserDefaults.standard.set(encoded, forKey: "ClipboardPinnedItems")
        }
    }
    
    private func loadHistoryFromDefaults() {
        if Defaults[.persistClipboardHistory] {
            if let data = UserDefaults.standard.data(forKey: "ClipboardHistory"),
               let history = try? JSONDecoder().decode([ClipboardItem].self, from: data) {
                clipboardHistory = history
            }
        } else {
            // Covers history stored before the setting was turned off, and any
            // written by an older build that did not know about it.
            ClipboardManager.removeStoredHistory()
        }
        
        if let data = UserDefaults.standard.data(forKey: "ClipboardPinnedItems"),
           let pinned = try? JSONDecoder().decode([ClipboardItem].self, from: data) {
            pinnedItems = pinned
        }
    }
}
