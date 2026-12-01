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

import XCTest
@testable import Atoll

/// Lyrics kept on disk: read back as stored, kept apart per word-timing
/// setting, trimmed least recently used first, and off at a limit of 0.
/// Every test uses its own temporary directory, never the app's cache.
final class LyricsDiskCacheTests: XCTestCase {
    /// The limit the cache reads each time, changed by a test as it goes.
    private final class Limit: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int64
        init(_ value: Int64) { self.value = value }
        var bytes: Int64 {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    private var directory: URL!
    private var limit: Limit!
    private var cache: LyricsDiskCache!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LyricsDiskCacheTests-\(UUID().uuidString)", isDirectory: true)
        limit = Limit(1 << 30)
        let limit = limit!
        cache = LyricsDiskCache(directory: directory, limitBytes: { limit.bytes })
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        cache = nil
        limit = nil
        directory = nil
        super.tearDown()
    }

    private func key(_ title: String) -> LyricsLookupKey {
        LyricsLookupKey(title: title, artist: "Artist", album: "Album", source: "test.player",
                        contentIdentifier: nil, duration: 200)
    }

    /// The same number of lines of the same length for every title, so every
    /// entry takes the same room on disk.
    private func lyrics(_ text: String) -> LyricsResolution {
        LyricsResolution(lines: (0..<200).map {
            LyricLine(timestamp: TimeInterval($0), text: "\(text) line \(String(format: "%03d", $0))")
        })
    }

    func testStoredLyricsReadBack() async {
        await cache.store(lyrics("Hello"), for: key("Song"), prefersWordTiming: false)

        let read = await cache.lyrics(for: key("Song"), prefersWordTiming: false)
        XCTAssertEqual(read?.availability, .timed)
        XCTAssertEqual(read?.lines.first?.text, "Hello line 000")
        XCTAssertEqual(read?.lines.count, 200)
        let other = await cache.lyrics(for: key("Other song"), prefersWordTiming: false)
        XCTAssertNil(other)
    }

    func testInstrumentalIsKept() async {
        await cache.store(LyricsResolution(instrumental: true), for: key("Song"), prefersWordTiming: false)

        let read = await cache.lyrics(for: key("Song"), prefersWordTiming: false)
        XCTAssertEqual(read?.availability, .instrumental)
    }

    func testNothingFoundIsNotKept() async {
        await cache.store(LyricsResolution(), for: key("Song"), prefersWordTiming: false)

        let read = await cache.lyrics(for: key("Song"), prefersWordTiming: false)
        XCTAssertNil(read)
        let size = await cache.size()
        XCTAssertEqual(size, 0)
    }

    /// A refresh that finds nothing may be a failed request, which looks
    /// the same, so it must not throw away lyrics already kept.
    func testNothingFoundLeavesKeptLyricsInPlace() async {
        await cache.store(lyrics("Kept"), for: key("Song"), prefersWordTiming: false)
        await cache.store(LyricsResolution(), for: key("Song"), prefersWordTiming: false)

        let read = await cache.lyrics(for: key("Song"), prefersWordTiming: false)
        XCTAssertEqual(read?.lines.first?.text, "Kept line 000")
    }

    func testWordTimingSettingKeepsSeparateEntries() async {
        await cache.store(lyrics("Words"), for: key("Song"), prefersWordTiming: true)

        let other = await cache.lyrics(for: key("Song"), prefersWordTiming: false)
        XCTAssertNil(other, "lyrics chosen with word timing must not answer without it")

        await cache.store(lyrics("Lines"), for: key("Song"), prefersWordTiming: false)

        let withWords = await cache.lyrics(for: key("Song"), prefersWordTiming: true)
        let withoutWords = await cache.lyrics(for: key("Song"), prefersWordTiming: false)
        XCTAssertEqual(withWords?.lines.first?.text, "Words line 000")
        XCTAssertEqual(withoutWords?.lines.first?.text, "Lines line 000")
    }

    func testLeastRecentlyUsedGoesFirst() async {
        await cache.store(lyrics("A"), for: key("A"), prefersWordTiming: false)
        await cache.store(lyrics("B"), for: key("B"), prefersWordTiming: false)
        let two = await cache.size()
        XCTAssertGreaterThan(two, 0)
        // Room for two entries, not three.
        limit.bytes = two

        // A is read, so B is now the one used longest ago.
        _ = await cache.lyrics(for: key("A"), prefersWordTiming: false)
        await cache.store(lyrics("C"), for: key("C"), prefersWordTiming: false)

        let a = await cache.lyrics(for: key("A"), prefersWordTiming: false)
        let b = await cache.lyrics(for: key("B"), prefersWordTiming: false)
        let c = await cache.lyrics(for: key("C"), prefersWordTiming: false)
        XCTAssertNotNil(a)
        XCTAssertNil(b)
        XCTAssertNotNil(c)
        let size = await cache.size()
        XCTAssertLessThanOrEqual(size, two)
    }

    func testLimitOfZeroKeepsNothing() async {
        limit.bytes = 0
        await cache.store(lyrics("A"), for: key("A"), prefersWordTiming: false)

        let read = await cache.lyrics(for: key("A"), prefersWordTiming: false)
        XCTAssertNil(read)
        let size = await cache.size()
        XCTAssertEqual(size, 0)
    }

    func testLimitOfZeroServesAndKeepsNothingAlreadyStored() async {
        await cache.store(lyrics("A"), for: key("A"), prefersWordTiming: false)
        limit.bytes = 0

        let read = await cache.lyrics(for: key("A"), prefersWordTiming: false)
        XCTAssertNil(read)
        await cache.trim()
        let size = await cache.size()
        XCTAssertEqual(size, 0)
    }

    func testRemoveAll() async {
        await cache.store(lyrics("A"), for: key("A"), prefersWordTiming: false)
        await cache.store(lyrics("B"), for: key("B"), prefersWordTiming: true)

        await cache.removeAll()

        let a = await cache.lyrics(for: key("A"), prefersWordTiming: false)
        let b = await cache.lyrics(for: key("B"), prefersWordTiming: true)
        XCTAssertNil(a)
        XCTAssertNil(b)
        let size = await cache.size()
        XCTAssertEqual(size, 0)

        // Still usable afterwards.
        await cache.store(lyrics("C"), for: key("C"), prefersWordTiming: false)
        let c = await cache.lyrics(for: key("C"), prefersWordTiming: false)
        XCTAssertNotNil(c)
    }

    // MARK: Change notification (Settings measures the space in use again)

    private func changeExpectation(inverted: Bool = false) -> XCTestExpectation {
        let changed = expectation(forNotification: LyricsDiskCache.didChangeNotification, object: cache)
        changed.isInverted = inverted
        return changed
    }

    func testStoringPostsAChange() async {
        let changed = changeExpectation()
        await cache.store(lyrics("A"), for: key("A"), prefersWordTiming: false)
        await fulfillment(of: [changed], timeout: 1)
    }

    func testNothingFoundPostsNoChange() async {
        let changed = changeExpectation(inverted: true)
        await cache.store(LyricsResolution(), for: key("A"), prefersWordTiming: false)
        await fulfillment(of: [changed], timeout: 0.2)
    }

    func testRemoveAllPostsAChange() async {
        await cache.store(lyrics("A"), for: key("A"), prefersWordTiming: false)
        let changed = changeExpectation()
        await cache.removeAll()
        await fulfillment(of: [changed], timeout: 1)
    }

    func testTrimPostsAChangeOnlyWhenItRemovesLyrics() async {
        await cache.store(lyrics("A"), for: key("A"), prefersWordTiming: false)

        let unchanged = changeExpectation(inverted: true)
        await cache.trim()
        await fulfillment(of: [unchanged], timeout: 0.2)

        limit.bytes = 0
        let changed = changeExpectation()
        await cache.trim()
        await fulfillment(of: [changed], timeout: 1)
    }
}
