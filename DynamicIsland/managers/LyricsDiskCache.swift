/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import CryptoKit
import Defaults
import Foundation

/// Lyrics kept on disk, so a track played before is shown from the Mac
/// rather than looked up again -- across launches, not only while Atoll runs.
///
/// One small file per track and word-timing setting, named by a hash of the
/// track's lookup key: lyrics chosen with NetEase's word timing and without
/// it are kept apart, so turning the setting back finds the earlier ones.
/// Reading a file marks it as used; when the files together pass the size
/// set in Settings (`lyricsCacheLimitMB`), the ones used longest ago go
/// first. A limit of 0 keeps nothing.
actor LyricsDiskCache {
    static let shared = LyricsDiskCache()

    /// Posted, with the cache as the object, after lyrics are stored or
    /// removed, so a view showing the space in use can measure it again.
    static let didChangeNotification = Notification.Name("LyricsDiskCache.didChange")

    /// Bumped when what decides a track's lyrics changes, so lyrics chosen
    /// the old way are not served as if chosen the new way.
    private static let formatVersion = 1

    private struct Stored: Codable {
        let version: Int
        /// Whether NetEase was asked for word timing when these were chosen
        /// (`preferWordTimedLyrics`). Part of the file name as well; checked
        /// again so lyrics are never served under the other setting.
        let prefersWordTiming: Bool
        let instrumental: Bool
        let lines: [LyricLine]
    }

    private let directory: URL
    private let fileManager = FileManager.default
    private let limit: @Sendable () -> Int64

    private init() {
        let fileManager = FileManager.default
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        self.init(
            directory: base
                .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.Ebullioscopic.Atoll", isDirectory: true)
                .appendingPathComponent("Lyrics", isDirectory: true),
            limitBytes: { Int64(max(0, Defaults[.lyricsCacheLimitMB])) * 1_024 * 1_024 }
        )
    }

    /// A cache in `directory` that may take `limitBytes()` bytes, read each
    /// time it is needed. The app uses `shared`; tests use a temporary
    /// directory.
    init(directory: URL, limitBytes: @escaping @Sendable () -> Int64) {
        self.directory = directory
        self.limit = limitBytes
    }

    private var limitBytes: Int64 {
        max(0, limit())
    }

    // MARK: Reading and writing

    /// The lyrics kept for `key`, if they were chosen the way the track
    /// would be looked up now.
    func lyrics(for key: LyricsLookupKey, prefersWordTiming: Bool) -> LyricsResolution? {
        guard limitBytes > 0 else { return nil }
        let url = fileURL(for: key, prefersWordTiming: prefersWordTiming)
        guard let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              stored.version == Self.formatVersion,
              stored.prefersWordTiming == prefersWordTiming
        else { return nil }
        // Used now: last to go when room is needed.
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        let resolution = LyricsResolution(lines: stored.lines, instrumental: stored.instrumental)
        return resolution.availability == .unavailable ? nil : resolution
    }

    /// Keeps `lyrics` for `key`, then makes room within the limit.
    ///
    /// A result with no lyrics is not stored and never evicts what is kept
    /// for `key`, even after a forced refresh: a failed request ends up as
    /// that same empty result (LRCLIB answers errors without throwing, and
    /// `LyricsProviderFallback` turns thrown errors into it), so nothing
    /// found cannot be told from a lookup that failed, and a blip must not
    /// throw away good lyrics.
    func store(_ lyrics: LyricsResolution, for key: LyricsLookupKey, prefersWordTiming: Bool) {
        guard limitBytes > 0, lyrics.availability != .unavailable, lyrics.availability != .loading else { return }
        let stored = Stored(
            version: Self.formatVersion,
            prefersWordTiming: prefersWordTiming,
            instrumental: lyrics.availability == .instrumental,
            lines: lyrics.lines
        )
        guard let data = try? JSONEncoder().encode(stored) else { return }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL(for: key, prefersWordTiming: prefersWordTiming), options: .atomic)
        } catch {
            return
        }
        removeLeastRecentlyUsed()
        postChange()
    }

    /// Removes everything kept.
    func removeAll() {
        try? fileManager.removeItem(at: directory)
        postChange()
    }

    /// What the kept lyrics take up on disk, in bytes.
    func size() -> Int64 {
        entries().reduce(0) { $0 + $1.size }
    }

    /// Brings the files within the limit, dropping the ones used longest ago.
    func trim() {
        if removeLeastRecentlyUsed() {
            postChange()
        }
    }

    /// Whether any file was removed.
    @discardableResult
    private func removeLeastRecentlyUsed() -> Bool {
        let limit = limitBytes
        var files = entries()
        var total = files.reduce(0) { $0 + $1.size }
        guard total > limit else { return false }
        files.sort { $0.used < $1.used }
        var removed = false
        for file in files {
            guard total > limit else { break }
            if (try? fileManager.removeItem(at: file.url)) != nil {
                total -= file.size
                removed = true
            }
        }
        return removed
    }

    private func postChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    // MARK: Files

    private func entries() -> [(url: URL, size: Int64, used: Date)] {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileSizeKey, .contentModificationDateKey]
        guard let urls = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return [] }
        return urls.compactMap { url in
            guard url.pathExtension == "json", let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            let size = Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
            return (url, size, values.contentModificationDate ?? .distantPast)
        }
    }

    private func fileURL(for key: LyricsLookupKey, prefersWordTiming: Bool) -> URL {
        let recording: String
        switch key.recording {
        case let .identifier(source, value): recording = "id\u{1F}\(source)\u{1F}\(value)"
        case let .duration(source, value): recording = "len\u{1F}\(source)\u{1F}\(value.map { String(Int($0)) } ?? "-")"
        }
        let identity = [key.title, key.artist, key.album, recording, prefersWordTiming ? "word" : "line"]
            .joined(separator: "\u{1E}")
        let digest = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest).appendingPathExtension("json")
    }
}
