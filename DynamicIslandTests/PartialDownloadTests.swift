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

/// The download live activity is driven purely by what the Downloads folder
/// looks like from one scan to the next, so the browsers' naming conventions
/// are what the whole feature rests on.
final class PartialDownloadTests: XCTestCase {
    /// Every file on disk is stamped with the same arbitrary date unless a test
    /// cares about the difference, which keeps the cases about the rule.
    private let arbitrary = Date(timeIntervalSince1970: 1_000_000)

    private func stamps(_ names: Set<String>) -> [String: Date] {
        Dictionary(uniqueKeysWithValues: names.map { ($0, arbitrary) })
    }

    /// Each browser marks work in progress with its own extension.
    func testRecognisesEveryBrowsersTemporaryFile() {
        XCTAssertTrue(PartialDownload.isInProgress("archive.zip.crdownload"))
        XCTAssertTrue(PartialDownload.isInProgress("archive.zip.download"))
        XCTAssertTrue(PartialDownload.isInProgress("archive.zip.part"))
        XCTAssertTrue(PartialDownload.isInProgress("archive.zip.opdownload"))
        XCTAssertTrue(PartialDownload.isInProgress("archive.zip.fdmdownload"))
    }

    /// Extensions come off disks in whatever case the browser felt like.
    func testRecognisesTemporaryFilesRegardlessOfCase() {
        XCTAssertTrue(PartialDownload.isInProgress("archive.zip.CRDownload"))
        XCTAssertTrue(PartialDownload.isInProgress("archive.zip.PART"))
        XCTAssertTrue(PartialDownload.isInProgress("archive.zip.OPDownload"))
    }

    /// A finished file is not a download, however much it looks like one.
    func testFinishedFilesAreNotInProgress() {
        XCTAssertFalse(PartialDownload.isInProgress("archive.zip"))
        XCTAssertFalse(PartialDownload.isInProgress("notes.partial"))
        XCTAssertFalse(PartialDownload.isInProgress("no-extension"))
    }

    /// Every browser appends to the destination name, so one rule strips it.
    func testDestinationIsTheNameWithoutTheTemporaryExtension() {
        XCTAssertEqual(PartialDownload.destination(of: "archive.zip.crdownload"), "archive.zip")
        XCTAssertEqual(PartialDownload.destination(of: "archive.zip.download"), "archive.zip")
        XCTAssertEqual(PartialDownload.destination(of: "archive.zip.part"), "archive.zip")
        XCTAssertEqual(PartialDownload.destination(of: "archive.zip.opdownload"), "archive.zip")
        XCTAssertEqual(PartialDownload.destination(of: "archive.zip.fdmdownload"), "archive.zip")
        XCTAssertEqual(PartialDownload.destination(of: "report.2026.01.pdf.part"), "report.2026.01.pdf")
    }

    /// Chromium renames its `.crdownload` onto the destination, which is the
    /// first time that name exists at all.
    func testChromiumDownloadCompletesWhenTheDestinationAppears() {
        XCTAssertEqual(
            PartialDownload.completed(among: ["archive.zip.crdownload"], stamps: stamps(["archive.zip"]), stampsWhenStarted: [:]),
            ["archive.zip.crdownload"]
        )
    }

    /// Firefox writes into `archive.zip.part` next to a placeholder it created
    /// as `archive.zip` before the transfer started, then renames the part file
    /// over it. Only the rename fills the destination with data.
    func testFirefoxDownloadCompletesOnlyOnceTheDestinationHoldsData() {
        // Mid-download: the part file is gone from this set only because the
        // caller passes what disappeared, and the placeholder is still empty.
        XCTAssertTrue(
            PartialDownload.completed(among: ["archive.zip.part"], stamps: stamps([]), stampsWhenStarted: [:]).isEmpty,
            "an empty placeholder must not be mistaken for a finished download"
        )

        XCTAssertEqual(
            PartialDownload.completed(among: ["archive.zip.part"], stamps: stamps(["archive.zip"]), stampsWhenStarted: [:]),
            ["archive.zip.part"]
        )
    }

    /// Cancelling removes the part file and the placeholder both, and a scan
    /// landing between the two removals still sees an empty placeholder.
    func testCancelledFirefoxDownloadNeverCounts() {
        for remaining in [Set<String>(), ["unrelated.dmg"]] {
            XCTAssertTrue(
                PartialDownload.completed(among: ["archive.zip.part"], stamps: stamps(remaining), stampsWhenStarted: [:]).isEmpty
            )
        }
    }

    /// Two downloads ending at once are judged one at a time.
    func testFinishedAndCancelledDownloadsAreToldApart() {
        XCTAssertEqual(
            PartialDownload.completed(
                among: ["archive.zip.part", "movie.mp4.crdownload"],
                stamps: stamps(["archive.zip"]),
                stampsWhenStarted: [:]
            ),
            ["archive.zip.part"]
        )
    }

    /// The destination of a Firefox download sits in the Downloads folder for
    /// the whole transfer. It must never be picked up as a download of its own,
    /// or a single download would drive two live activities.
    func testTheDestinationIsNeverItselfADownload() {
        XCTAssertFalse(PartialDownload.isInProgress(PartialDownload.destination(of: "archive.zip.part")))
    }

    /// One download landing while another is still writing must survive to the
    /// scan that decides the outcome. The set is accumulated by the manager;
    /// what matters here is that a mixed batch is judged per file, not as a
    /// whole — a later cancellation must not disown an earlier completion.
    func testCompletionSurvivesACancellationInTheSameBatch() {
        let vanished: Set<String> = ["landed.zip.part", "abandoned.dmg.part"]
        let onDisk: Set<String> = ["landed.zip"]

        XCTAssertEqual(
            PartialDownload.completed(among: vanished, stamps: stamps(onDisk), stampsWhenStarted: [:]),
            ["landed.zip.part"]
        )
    }

    /// And the reverse: nothing on disk means nothing finished, however many
    /// files went at once.
    func testABatchWithNothingOnDiskCompletesNothing() {
        let vanished: Set<String> = ["one.zip.part", "two.dmg.crdownload"]

        XCTAssertTrue(
            PartialDownload.completed(among: vanished, stamps: stamps(["unrelated.txt"]), stampsWhenStarted: [:]).isEmpty
        )
    }

    /// A download told to replace a file that is already there starts with a
    /// destination full of the *old* file's bytes. Cancelling it must not read
    /// as a completion just because something is sitting at the target name.
    func testReplacingCancelledLeavesTheOldFileAlone() {
        let existing = stamps(["archive.zip"])

        XCTAssertTrue(
            PartialDownload.completed(
                among: ["archive.zip.crdownload"],
                stamps: existing,
                stampsWhenStarted: existing
            ).isEmpty
        )
    }

    /// The same replace, but finished: the rename gives the destination a new
    /// modification date, which is what separates it from the case above.
    func testReplacingCompletedIsACompletion() {
        let before = stamps(["archive.zip"])
        let after = ["archive.zip": arbitrary.addingTimeInterval(30)]

        XCTAssertEqual(
            PartialDownload.completed(
                among: ["archive.zip.crdownload"],
                stamps: after,
                stampsWhenStarted: before
            ),
            ["archive.zip.crdownload"]
        )
    }

    /// Later, not merely different. A destination that comes out older than it
    /// was when the download started was not written by that download.
    func testAnOlderDestinationIsNotACompletion() {
        let before = ["archive.zip": arbitrary]
        let after = ["archive.zip": arbitrary.addingTimeInterval(-60)]

        XCTAssertTrue(
            PartialDownload.completed(
                among: ["archive.zip.crdownload"],
                stamps: after,
                stampsWhenStarted: before
            ).isEmpty
        )
    }
}

/// The scan-to-scan path, driven through `DownloadManager` itself rather than
/// through `PartialDownload` alone.
///
/// The rules `PartialDownload` states are only half the feature: the other
/// half is which files each scan hands it, and that is where the awkward
/// cases live -- a download already running when Atoll starts, one that lands
/// while another is still writing, and a destination that was on disk before
/// anything was downloaded onto it.
@MainActor
final class DownloadScanSequenceTests: XCTestCase {
    private let started = Date(timeIntervalSince1970: 1_000_000)
    private var written: Date { started.addingTimeInterval(30) }

    private func makeManager() -> DownloadManager {
        DownloadManager(monitoringDisabledForTesting: true)
    }

    /// Firefox: an empty destination appears first and the bytes go to the
    /// `.part` file beside it, so the destination existing proves nothing and
    /// only its being written does. An empty file has no stamp entry.
    func testFirefoxPlaceholderThenCompletionReportsCompleted() {
        let manager = makeManager()
        manager.processScanForTesting([])                       // first scan: nothing running
        manager.processScanForTesting(["a.zip.part"])           // placeholder + part file
        XCTAssertTrue(manager.isDownloading)
        XCTAssertFalse(manager.isDownloadCompleted)

        // The part file is renamed onto a destination that now holds data.
        manager.processScanForTesting([], stamps: ["a.zip": written])
        XCTAssertTrue(manager.isDownloadCompleted)
    }

    /// A download told to replace a file that is already there starts with a
    /// destination holding data. Cancelling it must not read as a completion.
    func testCancellationOverPreExistingDestinationIsNotCompletion() {
        let manager = makeManager()
        manager.processScanForTesting([], stamps: ["a.zip": started])
        manager.processScanForTesting(["a.zip.crdownload"], stamps: ["a.zip": started])
        XCTAssertTrue(manager.isDownloading)

        // Cancelled: the temporary file is gone and the destination is exactly
        // as old as it was when the download started.
        manager.processScanForTesting([], stamps: ["a.zip": started])
        XCTAssertFalse(manager.isDownloadCompleted)
        XCTAssertFalse(manager.isDownloading)
    }

    /// A download already running when Atoll starts belongs to whoever started
    /// it, and does not get an activity of its own.
    func testDownloadRunningAtLaunchIsIgnored() {
        let manager = makeManager()
        manager.processScanForTesting(["old.zip.crdownload"])   // first scan
        XCTAssertFalse(manager.isDownloading)

        manager.processScanForTesting(["old.zip.crdownload"])   // still writing
        XCTAssertFalse(manager.isDownloading)
    }

    func testExistingPartialBecomesActiveWhenItStartsGrowing() {
        let manager = makeManager()
        manager.processScanForTesting(["old.zip.crdownload"])
        let start = Date(timeIntervalSince1970: 1_000_000)
        manager.recordSpeedSampleForTesting(.init(bytes: 1_000, files: ["old.zip.crdownload"], takenAt: start, sizes: ["old.zip.crdownload": 1_000]))
        manager.recordSpeedSampleForTesting(.init(bytes: 2_000, files: ["old.zip.crdownload"], takenAt: start.addingTimeInterval(1), sizes: ["old.zip.crdownload": 2_000]))
        XCTAssertTrue(manager.isDownloading)
    }

    func testResumedExistingDownloadCancelledOverUnchangedDestinationIsNotCompleted() {
        let manager = makeManager()
        manager.processScanForTesting(["old.zip.crdownload"], stamps: ["old.zip": started])
        manager.processScanForTesting(["old.zip.crdownload"], stamps: ["old.zip": started])
        let start = Date(timeIntervalSince1970: 1_000_000)
        manager.recordSpeedSampleForTesting(.init(bytes: 1_000, files: ["old.zip.crdownload"], takenAt: start, sizes: ["old.zip.crdownload": 1_000]))
        manager.recordSpeedSampleForTesting(.init(bytes: 2_000, files: ["old.zip.crdownload"], takenAt: start.addingTimeInterval(1), sizes: ["old.zip.crdownload": 2_000]))
        XCTAssertTrue(manager.isDownloading)
        manager.processScanForTesting([], stamps: ["old.zip": started])
        XCTAssertFalse(manager.isDownloadCompleted)
        XCTAssertFalse(manager.isDownloading)
    }

    func testWatchStopsWhenLastIgnoredFileDisappearsDuringCompletion() {
        let manager = makeManager()
        manager.processScanForTesting(["old.zip.crdownload"])
        XCTAssertTrue(manager.isWatchingIgnoredFilesForTesting)
        XCTAssertFalse(manager.isSpeedSamplingForTesting)
        manager.processScanForTesting(["old.zip.crdownload", "new.zip.crdownload"])
        manager.processScanForTesting(["old.zip.crdownload"], stamps: ["new.zip": written])
        XCTAssertTrue(manager.isDownloadCompleted)
        XCTAssertFalse(manager.isSpeedSamplingForTesting)
        XCTAssertTrue(manager.isWatchingIgnoredFilesForTesting)
        manager.processScanForTesting([], stamps: ["new.zip": written])
        XCTAssertTrue(manager.isDownloadCompleted)
        XCTAssertFalse(manager.isWatchingIgnoredFilesForTesting)
    }

    /// A stale partial file that never grows must not keep the folder polled forever.
    func testWatchGivesUpOnAnIgnoredFileThatNeverGrows() {
        let manager = makeManager()
        manager.processScanForTesting(["old.zip.crdownload"])
        let start = Date(timeIntervalSince1970: 1_000_000)
        for step in 0...8 {
            XCTAssertTrue(manager.isWatchingIgnoredFilesForTesting)
            manager.recordIgnoredSampleForTesting(.init(bytes: 1_000, files: ["old.zip.crdownload"], takenAt: start.addingTimeInterval(Double(step) * 15), sizes: ["old.zip.crdownload": 1_000]))
        }
        XCTAssertFalse(manager.isWatchingIgnoredFilesForTesting)
        XCTAssertFalse(manager.isDownloading)
    }

    func testWatchPromotesAnIgnoredFileThatResumes() {
        let manager = makeManager()
        manager.processScanForTesting(["old.zip.crdownload"])
        let start = Date(timeIntervalSince1970: 1_000_000)
        manager.recordIgnoredSampleForTesting(.init(bytes: 1_000, files: ["old.zip.crdownload"], takenAt: start, sizes: ["old.zip.crdownload": 1_000]))
        manager.recordIgnoredSampleForTesting(.init(bytes: 5_000, files: ["old.zip.crdownload"], takenAt: start.addingTimeInterval(15), sizes: ["old.zip.crdownload": 5_000]))
        XCTAssertTrue(manager.isDownloading)
        XCTAssertFalse(manager.isWatchingIgnoredFilesForTesting)
    }

    /// ...but once that file is gone the name is free again, so a later
    /// download reusing it is a new download rather than one ignored forever.
    func testNameIsFreeAgainAfterTheIgnoredFileGoes() {
        let manager = makeManager()
        manager.processScanForTesting(["old.zip.crdownload"])
        manager.processScanForTesting([])                       // the old one ends
        XCTAssertFalse(manager.isDownloading)

        manager.processScanForTesting(["old.zip.crdownload"])   // a new download, same name
        XCTAssertTrue(manager.isDownloading)
    }

    /// One download landing while another is still writing cannot be judged at
    /// the scan that sees it go, because there is still active work. It has to
    /// be remembered until the writing stops, or a run whose last download was
    /// cancelled closes the activity with nothing shown for the ones that
    /// finished.
    func testCompletionIsRememberedWhileAnotherDownloadIsStillWriting() {
        let manager = makeManager()
        manager.processScanForTesting([])
        manager.processScanForTesting(["a.zip.crdownload", "b.zip.crdownload"])
        XCTAssertTrue(manager.isDownloading)

        // a finishes; b is still going, so nothing is decided yet.
        manager.processScanForTesting(["b.zip.crdownload"], stamps: ["a.zip": written])
        XCTAssertFalse(manager.isDownloadCompleted)

        // b is cancelled. a still counts.
        manager.processScanForTesting([], stamps: ["a.zip": written])
        XCTAssertTrue(manager.isDownloadCompleted)
    }

    /// The completion animation owns the next couple of seconds, and the
    /// rename that finishes a download is itself a directory event -- so a
    /// scan arrives mid-animation, finds nothing left to have completed, and
    /// must not close the view out from under it.
    func testFollowUpScanDoesNotInterruptTheCompletionAnimation() {
        let manager = makeManager()
        manager.processScanForTesting([])
        manager.processScanForTesting(["a.zip.crdownload"])
        manager.processScanForTesting([], stamps: ["a.zip": written])
        XCTAssertTrue(manager.isDownloadCompleted)

        manager.processScanForTesting([], stamps: ["a.zip": written])
        XCTAssertTrue(manager.isDownloadCompleted, "the animation was cut short")
        XCTAssertTrue(manager.isDownloading, "the activity was closed mid-animation")
    }

    /// Scans key files by full path once more than one folder is watched. A
    /// download is judged by the destination beside it, not by a same-named
    /// file that happens to have been written in another watched folder.
    func testSameNameInAnotherFolderIsNotTheDestination() {
        let manager = makeManager()
        manager.processScanForTesting([])
        manager.processScanForTesting(["/Volumes/Data/Incoming/a.zip.crdownload"])
        XCTAssertTrue(manager.isDownloading)

        // Cancelled, while a file of the same name was written in Downloads.
        manager.processScanForTesting([], stamps: ["/Users/test/Downloads/a.zip": written])
        XCTAssertFalse(manager.isDownloadCompleted)
        XCTAssertFalse(manager.isDownloading)
    }

    func testCompletionInACustomFolderIsReported() {
        let manager = makeManager()
        manager.processScanForTesting([], stamps: ["/Users/test/Downloads/a.zip": started])
        manager.processScanForTesting(
            ["/Volumes/Data/Incoming/a.zip.crdownload"],
            stamps: ["/Users/test/Downloads/a.zip": started]
        )
        XCTAssertTrue(manager.isDownloading)

        manager.processScanForTesting([], stamps: [
            "/Users/test/Downloads/a.zip": started,
            "/Volumes/Data/Incoming/a.zip": written
        ])
        XCTAssertTrue(manager.isDownloadCompleted)
    }
}

/// Speed is read from how much the in-progress files are holding, and the
/// browsers do not agree on what an in-progress download even is on disk.
final class DownloadBytesInProgressTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        directory = nil
        try super.tearDownWithError()
    }

    private func write(_ byteCount: Int, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(repeating: 0xAB, count: byteCount).write(to: url)
    }

    /// The plain-file case every browser but Safari uses.
    func testAPartialFileIsMeasured() throws {
        try write(4_096, to: directory.appendingPathComponent("archive.zip.crdownload"))

        XCTAssertGreaterThanOrEqual(DownloadManager.bytesInProgress(in: directory), 4_096)
    }

    /// Safari's `.download` is a bundle. Measuring only the directory entry
    /// reports nothing, which reads as a download that never moves.
    func testASafariBundleIsMeasuredThroughItsContents() throws {
        let bundle = directory.appendingPathComponent("archive.zip.download", isDirectory: true)
        try write(8_192, to: bundle.appendingPathComponent("Data"))

        XCTAssertGreaterThanOrEqual(DownloadManager.bytesInProgress(in: directory), 8_192)
    }

    /// Safari nests the data file under a subdirectory in some versions.
    func testASafariBundleIsMeasuredThroughNestedContents() throws {
        let bundle = directory.appendingPathComponent("archive.zip.download", isDirectory: true)
        try write(8_192, to: bundle.appendingPathComponent("Contents/Data"))

        XCTAssertGreaterThanOrEqual(DownloadManager.bytesInProgress(in: directory), 8_192)
    }

    /// Only in-progress names count -- a finished file sitting in Downloads is
    /// not part of the rate.
    func testFinishedFilesAreNotMeasured() throws {
        try write(16_384, to: directory.appendingPathComponent("archive.zip"))

        XCTAssertEqual(DownloadManager.bytesInProgress(in: directory), 0)
    }

    func testAnEmptyFolderMeasuresNothing() {
        XCTAssertEqual(DownloadManager.bytesInProgress(in: directory), 0)
    }

    /// The same name in two watched folders is two downloads, and both count
    /// towards the rate.
    func testSeveralFoldersAreMeasuredWithFilesKeyedByPath() throws {
        let other = directory.appendingPathComponent("Other", isDirectory: true)
        try write(4_096, to: directory.appendingPathComponent("archive.zip.crdownload"))
        try write(4_096, to: other.appendingPathComponent("archive.zip.crdownload"))

        let reading = DownloadManager.sample(in: [directory, other], at: Date())

        XCTAssertEqual(reading.files.count, 2)
        XCTAssertEqual(Set(reading.sizes.keys), reading.files)
        XCTAssertGreaterThanOrEqual(reading.bytes, 8_192)
    }

    /// A custom folder that has gone away contributes nothing, and does not
    /// stop the others being read.
    func testAMissingFolderDoesNotHideTheOthers() throws {
        try write(4_096, to: directory.appendingPathComponent("archive.zip.part"))
        let missing = directory.appendingPathComponent("gone", isDirectory: true)

        XCTAssertGreaterThanOrEqual(DownloadManager.sample(in: [missing, directory], at: Date()).bytes, 4_096)
    }
}

/// The directory watchers themselves, on throwaway folders: a download that
/// starts and finishes in the second of two watched folders is seen.
@MainActor
final class WatchedFolderMonitoringTests: XCTestCase {
    private var root: URL!
    private var manager: DownloadManager!

    override func setUp() async throws {
        try await super.setUp()
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        manager = DownloadManager(monitoringDisabledForTesting: true)
    }

    override func tearDown() async throws {
        manager.stopMonitoringForTesting()
        manager = nil
        try? FileManager.default.removeItem(at: root)
        root = nil
        try await super.tearDown()
    }

    private func waitUntil(
        _ description: String,
        timeout: TimeInterval = 5,
        _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("Timed out waiting until \(description)")
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    func testADownloadInASecondFolderIsSeenToStartAndFinish() async throws {
        let first = root.appendingPathComponent("Downloads", isDirectory: true)
        let second = root.appendingPathComponent("Incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)

        manager.startMonitoringForTesting([first, second])
        try await waitUntil("the baseline scan ran") { manager.hasPerformedInitialScanForTesting }
        XCTAssertFalse(manager.isDownloading)

        let partial = second.appendingPathComponent("archive.zip.crdownload")
        try Data(repeating: 0xAB, count: 4_096).write(to: partial)
        try await waitUntil("the download was noticed") { manager.isDownloading }

        try Data(repeating: 0xAB, count: 8_192).write(to: second.appendingPathComponent("archive.zip"))
        try FileManager.default.removeItem(at: partial)
        try await waitUntil("the download was seen to finish") { manager.isDownloadCompleted }
    }

    /// A folder that does not exist gets no watcher, and the rest still work.
    func testAMissingFolderDoesNotStopTheOthers() async throws {
        let missing = root.appendingPathComponent("Gone", isDirectory: true)
        let present = root.appendingPathComponent("Incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: present, withIntermediateDirectories: true)

        manager.startMonitoringForTesting([missing, present])
        try await waitUntil("the baseline scan ran") { manager.hasPerformedInitialScanForTesting }

        try Data(repeating: 0xAB, count: 4_096).write(to: present.appendingPathComponent("archive.zip.part"))
        try await waitUntil("the download was noticed") { manager.isDownloading }
    }
}

/// Which folders a run of monitoring covers, from the Downloads folder and
/// the paths saved in Settings.
final class WatchedDownloadFoldersTests: XCTestCase {
    private let downloads = URL(fileURLWithPath: "/Users/test/Downloads", isDirectory: true)

    func testDownloadsComesFirstThenTheCustomFolders() {
        let directories = DownloadManager.watchedDirectories(
            downloads: downloads,
            customPaths: ["/Volumes/Data/Incoming", "/Volumes/Data/Torrents"]
        )

        XCTAssertEqual(directories.map(\.path), [
            "/Users/test/Downloads",
            "/Volumes/Data/Incoming",
            "/Volumes/Data/Torrents"
        ])
    }

    /// Downloads added by hand, a folder added twice under another spelling,
    /// and blank entries are all dropped.
    func testDuplicatesAndBlankEntriesAreDropped() {
        let directories = DownloadManager.watchedDirectories(
            downloads: downloads,
            customPaths: [
                "/Users/test/Downloads/",
                "/Volumes/Data/Incoming",
                "/Volumes/Data/./Incoming",
                "/Volumes/Data/Other/../Incoming/",
                "   ",
                ""
            ]
        )

        XCTAssertEqual(directories.map(\.path), ["/Users/test/Downloads", "/Volumes/Data/Incoming"])
    }

    func testWithoutADownloadsFolderOnlyCustomFoldersAreWatched() {
        let directories = DownloadManager.watchedDirectories(downloads: nil, customPaths: ["/Volumes/Data/Incoming"])

        XCTAssertEqual(directories.map(\.path), ["/Volumes/Data/Incoming"])
    }

    func testATildeIsExpanded() {
        XCTAssertEqual(
            DownloadManager.normalizedFolderPath("~/Incoming"),
            URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Incoming").resolvingSymlinksInPath().path
        )
    }

    /// A folder reached through a symlink is the folder it points at.
    func testASymlinkedFolderIsTheSameFolder() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appendingPathComponent("Real", isDirectory: true)
        let link = root.appendingPathComponent("Link")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

        let directories = DownloadManager.watchedDirectories(downloads: nil, customPaths: [real.path, link.path])

        XCTAssertEqual(directories.count, 1)
    }
}

/// A paused download keeps its temporary file, so the folder still says a
/// download is running; only the absence of new bytes tells the two apart.
final class DownloadStallTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func at(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    /// A run of readings with no movement long enough to rule out buffered
    /// writes is reported as paused.
    func testHoldingStillForTheThresholdReportsPaused() {
        var stall = DownloadStall()

        XCTAssertFalse(stall.record(rate: 0, at: at(1)), "the first idle reading starts the clock")
        XCTAssertFalse(stall.record(rate: 0, at: at(4)))
        XCTAssertTrue(stall.record(rate: 0, at: at(6)))
    }

    /// The gap a slow transfer leaves between flushes is not a pause.
    func testAShortGapIsNotPaused() {
        var stall = DownloadStall()

        XCTAssertFalse(stall.record(rate: 0, at: at(1)))
        XCTAssertFalse(stall.record(rate: 0, at: at(5.9)))
    }

    /// Bytes arriving again -- the browser was resumed -- clear the state
    /// immediately rather than after another threshold.
    func testMovementClearsThePausedState() {
        var stall = DownloadStall()

        _ = stall.record(rate: 0, at: at(1))
        XCTAssertTrue(stall.record(rate: 0, at: at(6)))
        XCTAssertFalse(stall.record(rate: 1_000, at: at(7)))
        XCTAssertFalse(stall.record(rate: 1_000, at: at(8)))
    }

    /// A pair that could not be compared -- a file joined or left -- says
    /// nothing about whether the remaining ones are growing.
    func testAnIncomparablePairLeavesTheStateAlone() {
        var stall = DownloadStall()

        _ = stall.record(rate: 0, at: at(1))
        XCTAssertTrue(stall.record(rate: 0, at: at(6)))
        XCTAssertTrue(stall.record(rate: nil, at: at(7)))
    }

    func testResetForgetsThePreviousRun() {
        var stall = DownloadStall()

        _ = stall.record(rate: 0, at: at(1))
        _ = stall.record(rate: 0, at: at(6))
        stall.reset()

        XCTAssertFalse(stall.isStalled)
        XCTAssertFalse(stall.record(rate: 0, at: at(7)), "the clock starts over")
    }
}

/// The manager's own state, fed in the shape the speed sampler delivers.
@MainActor
final class DownloadStallStateTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func sample(_ bytes: Int64, _ files: Set<String>, after seconds: TimeInterval) -> DownloadManager.DownloadsSample {
        DownloadManager.DownloadsSample(bytes: bytes, files: files, takenAt: start.addingTimeInterval(seconds))
    }

    func testFlatSamplesReportStalledAndGrowthClearsIt() {
        let manager = DownloadManager(monitoringDisabledForTesting: true)
        manager.processScanForTesting([])
        manager.processScanForTesting(["a.crdownload"])

        manager.recordSpeedSampleForTesting(sample(1_000, ["a.crdownload"], after: 0))
        manager.recordSpeedSampleForTesting(sample(1_000, ["a.crdownload"], after: 1))
        XCTAssertFalse(manager.isDownloadStalled)

        manager.recordSpeedSampleForTesting(sample(1_000, ["a.crdownload"], after: 6))
        XCTAssertTrue(manager.isDownloadStalled)

        manager.recordSpeedSampleForTesting(sample(2_000, ["a.crdownload"], after: 7))
        XCTAssertFalse(manager.isDownloadStalled)
    }

    /// The files changing between readings cannot be a pause signal: the one
    /// that left may have finished, and the one that stayed may still be
    /// writing.
    func testAnIncomparableSampleDoesNotChangeTheState() {
        let manager = DownloadManager(monitoringDisabledForTesting: true)
        manager.processScanForTesting([])
        manager.processScanForTesting(["a.crdownload"])

        manager.recordSpeedSampleForTesting(sample(1_000, ["a.crdownload"], after: 0))
        manager.recordSpeedSampleForTesting(sample(1_000, ["a.crdownload"], after: 1))
        manager.recordSpeedSampleForTesting(sample(1_000, ["a.crdownload"], after: 6))
        XCTAssertTrue(manager.isDownloadStalled)

        manager.recordSpeedSampleForTesting(sample(1_000, ["b.crdownload"], after: 7))
        XCTAssertTrue(manager.isDownloadStalled)
    }
}

/// The rate is read from how much the in-progress files grew between two
/// readings, which only means anything while the same files are still there.
final class DownloadSampleRateTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func sample(_ bytes: Int64, _ files: Set<String>, after seconds: TimeInterval) -> DownloadManager.DownloadsSample {
        DownloadManager.DownloadsSample(bytes: bytes, files: files, takenAt: start.addingTimeInterval(seconds))
    }

    func testASteadyDownloadReportsItsRate() {
        let first = sample(1_000_000, ["a.crdownload"], after: 0)
        let second = sample(6_000_000, ["a.crdownload"], after: 1)

        XCTAssertEqual(second.rate(since: first), 5_000_000)
    }

    /// The case that motivated this: a small download finishing beside a faster
    /// one still nets positive, so a "did the total fall" test lets it through
    /// and understates the rate.
    func testACompletionBesideAFasterDownloadCarriesNoRate() {
        let first = sample(2_000_000, ["done.crdownload", "b.crdownload"], after: 0)
        // `done` finished and left; `b` gained 5 MB. The total rose by 3 MB.
        let second = sample(5_000_000, ["b.crdownload"], after: 1)

        XCTAssertGreaterThan(second.bytes, first.bytes, "precondition: the total rose")
        XCTAssertNil(second.rate(since: first))
    }

    func testAFileDisappearingCarriesNoRate() {
        let first = sample(9_000_000, ["a.crdownload"], after: 0)
        let second = sample(0, [], after: 1)

        XCTAssertNil(second.rate(since: first))
    }

    /// A new download appearing is fine -- nothing left, so the bytes that
    /// arrived in the window are still bytes that arrived.
    func testANewDownloadJoiningStillCarriesARate() {
        let first = sample(1_000_000, ["a.crdownload"], after: 0)
        let second = sample(3_000_000, ["a.crdownload", "new.part"], after: 1)

        XCTAssertEqual(second.rate(since: first), 2_000_000)
    }

    func testATruncationCarriesNoRate() {
        let first = sample(5_000_000, ["a.crdownload"], after: 0)
        let second = sample(1_000_000, ["a.crdownload"], after: 1)

        XCTAssertNil(second.rate(since: first))
    }

    func testTwoReadingsAtTheSameInstantCarryNoRate() {
        let first = sample(1_000_000, ["a.crdownload"], after: 0)
        let second = sample(2_000_000, ["a.crdownload"], after: 0)

        XCTAssertNil(second.rate(since: first))
    }
}
