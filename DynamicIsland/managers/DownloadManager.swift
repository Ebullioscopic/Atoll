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

import Foundation
import SwiftUI
import Observation
import Combine
import Defaults

/// The half-finished files browsers leave in the Downloads folder, and the
/// finished file each one is going to turn into.
///
/// Every browser names its temporary file after the destination and adds an
/// extension: Chromium writes `archive.zip.crdownload`, Safari an
/// `archive.zip.download` bundle, Firefox `archive.zip.part`, and Opera --
/// Chromium underneath, but with its own name for this -- `archive.zip.opdownload`.
/// Download managers follow the same pattern: Free Download Manager writes
/// `archive.zip.fdmdownload`.
/// Stripping that extension therefore names the file the download is aiming at,
/// whichever browser produced it.
///
/// Every function here takes either a bare name or a full path: the extension
/// is the last component's either way, so `/a/archive.zip.part` points at
/// `/a/archive.zip`. The manager passes full paths, which keeps a download in
/// one watched folder apart from a same-named one in another.
enum PartialDownload {
    /// Extensions that mark a file as still being written, lowercased.
    static let extensions: Set<String> = ["crdownload", "download", "fdmdownload", "opdownload", "part"]

    /// Whether `name` is a download in progress rather than a finished file.
    static func isInProgress(_ name: String) -> Bool {
        extensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// The name `name` takes once the browser is finished with it.
    static func destination(of name: String) -> String {
        (name as NSString).deletingPathExtension
    }

    /// Of the temporary files that have just vanished, the ones that finished —
    /// the rest were cancelled.
    ///
    /// A download is finished once its destination has been *written*, which is
    /// not the same as the destination being there. Two cases make the
    /// difference matter. Firefox creates the destination up front as an empty
    /// placeholder and writes the bytes to the `.part` file beside it, so mere
    /// existence proves nothing — holding data is the test, and only non-empty
    /// files get a stamp. And a download told to replace a file that is already
    /// there starts with a destination that holds data before a single byte
    /// arrives, so the stamp has to have *changed* since the temporary file
    /// appeared; otherwise cancelling one reads as a completion.
    ///
    /// - Parameters:
    ///   - stamps: modification dates of the non-empty files on disk now.
    ///   - stampsWhenStarted: the same, captured for each destination when its
    ///     temporary file first appeared. A missing entry means there was
    ///     nothing there, or nothing with anything in it.
    static func completed(
        among disappearedFiles: Set<String>,
        stamps: [String: Date],
        stampsWhenStarted: [String: Date]
    ) -> Set<String> {
        disappearedFiles.filter { name in
            let target = destination(of: name)
            guard let now = stamps[target] else { return false }
            guard let before = stampsWhenStarted[target] else { return true }
            // Later, not merely different. A destination that came out older
            // than it was when the download started was not written by it --
            // something restored or copied an earlier file over the name.
            return now > before
        }
    }
}


/// Whether the partial files are still growing, judged from the speed samples.
///
/// A browser that has paused a download leaves its temporary file exactly
/// where it was, so the folder still says "downloading" and the only thing
/// that changes is that no more bytes arrive. The sampler already measures
/// that once a second; this turns a run of readings that show no movement
/// into a state the live activity can display.
///
/// A paused download and a stalled connection look the same on disk, so both
/// are reported the same way -- nothing outside the browser can tell them
/// apart.
struct DownloadStall {
    /// How long the files have to hold still before the activity reads as
    /// paused. Longer than the gap a slow or buffered Chromium transfer
    /// regularly leaves between writes (often over 2 s), short enough that a
    /// pause is noticed while the download is still in front of the person
    /// who paused it.
    static let threshold: TimeInterval = 5

    private(set) var isStalled = false
    private var lastGrowthAt: Date?

    /// Feeds one sample-rate reading in and returns whether the files are now
    /// considered paused.
    ///
    /// A `nil` rate means the pair could not be compared -- a file joined or
    /// left -- which says nothing either way and leaves the state alone.
    mutating func record(rate: Double?, at date: Date) -> Bool {
        guard let rate else { return isStalled }

        if rate > 0 {
            lastGrowthAt = date
            isStalled = false
        } else if let lastGrowthAt {
            isStalled = date.timeIntervalSince(lastGrowthAt) >= Self.threshold
        } else {
            // The first pair that shows no movement starts the clock.
            self.lastGrowthAt = date
        }
        return isStalled
    }

    mutating func reset() {
        isStalled = false
        lastGrowthAt = nil
    }
}

@Observable
@MainActor
class DownloadManager {
    static let shared = DownloadManager()

    private(set) var isDownloading: Bool = false
    private(set) var isDownloadCompleted: Bool = false
    /// No bytes have arrived for a few seconds. The download is still there --
    /// the browser has either paused it or the connection has stalled -- so
    /// the live activity stays up, but it stops pretending to make progress.
    private(set) var isDownloadStalled: Bool = false

    /// Bytes per second across everything currently downloading, or `nil`
    /// before there are two samples to measure between.
    private(set) var downloadSpeed: Double?

    private var speedTimer: Timer?
    private var lastSpeedSample: DownloadsSample?
    private var stall = DownloadStall()
    /// Changes whenever sampling starts or stops.
    ///
    /// Invalidating the timer does not reach work already queued on `queue`,
    /// nor the main-actor hop it ends with. Without this, a reading in flight
    /// when sampling stopped could land after the next download had started
    /// one, and seed that session's baseline with bytes measured before it --
    /// making the first rate it showed a fiction.
    private var speedSession = 0
    /// Smoothed, because a raw sample swings with whatever the browser
    /// happened to flush in the last second.
    private var smoothedSpeed: Double?

    /// Partial files already present at launch may be paused downloads, so
    /// they are checked for growth on a slow timer -- and given up on after a
    /// run of unchanged readings, so a stale leftover does not keep Atoll
    /// polling the watched folders forever.
    private var ignoredWatchTimer: Timer?
    private var lastIgnoredSample: DownloadsSample?
    private var unchangedIgnoredSamples = 0
    private var ignoredWatchSession = 0
    private static let ignoredWatchInterval: TimeInterval = 15
    private static let ignoredWatchLimit = 8

    private let coordinator = DynamicIslandViewCoordinator.shared
    /// One watcher per folder that could be opened. A folder that is missing
    /// or unreadable gets none, and the rest are watched regardless.
    private var sources: [DispatchSourceFileSystemObject] = []
    /// The folders the current run of monitoring covers: Downloads, then the
    /// custom folders. Scans and speed samples read exactly these, so every
    /// file is keyed by the same path whichever of them saw it.
    private var monitoredDirectories: [URL] = []
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()
    /// Which run of monitoring a scan belongs to. A scan reads the folder on
    /// `queue` and delivers on the main actor, so one that was already reading
    /// when monitoring stopped lands *after* the state it describes has been
    /// cleared. If monitoring has restarted by then, that stale listing
    /// overwrites the fresh initial scan and the live activity comes up for a
    /// download that is no longer running -- with nothing to close it until
    /// the next directory event. Each scan carries the session it was started
    /// for and is dropped if that is no longer the current one.
    private var monitorSession = 0
    private let queue = DispatchQueue(label: "com.dynamicisland.downloads.monitor", qos: .utility)
    private var completionTimer: Timer?
    private var hasPerformedInitialScan: Bool = false
    private var previousInProgressFiles: Set<String> = []
    private var ignoredFiles: Set<String> = []
    /// Temporary files that have gone since the live activity appeared, held
    /// until nothing is being written any more. A download that lands while
    /// another is still going cannot be judged at the scan that sees it go —
    /// there is still active work — and dropping it there meant a run whose
    /// last download was cancelled closed the activity outright, with nothing
    /// shown for the ones that had finished.
    private var vanishedSinceActive: Set<String> = []
    /// What each in-flight download's destination looked like when its
    /// temporary file appeared, so a destination that was already on disk is
    /// not mistaken for one this download wrote.
    private var destinationStampsWhenStarted: [String: Date] = [:]
    
    private var downloadsDirectory: URL? {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    }
    
    init() {
        requestDownloadsPermissionIfNeeded()
        startMonitoringIfNeeded()
        
        // Both subscriptions are stored. A `sink` whose cancellable is dropped
        // is cancelled as soon as the statement ends, which is how switching
        // detection on or off used to wait for the next launch.
        Defaults.publisher(.enableDownloadListener, options: [])
            .sink { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in
                    self.startMonitoringIfNeeded()
                }
            }
            .store(in: &cancellables)

        Defaults.publisher(.customDownloadFolders, options: [])
            .sink { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in
                    self.reloadWatchedFoldersIfNeeded()
                }
            }
            .store(in: &cancellables)
    }

    /// The folders to watch right now, from the settings.
    private var watchedDirectories: [URL] {
        Self.watchedDirectories(downloads: downloadsDirectory, customPaths: Defaults[.customDownloadFolders])
    }

    /// Downloads first, then each custom folder that names somewhere not
    /// already on the list -- a folder added twice, or Downloads added by
    /// hand, would otherwise be scanned twice under two spellings of one path.
    nonisolated static func watchedDirectories(downloads: URL?, customPaths: [String]) -> [URL] {
        var seen: Set<String> = []
        var directories: [URL] = []
        let candidates = [downloads?.path].compactMap { $0 } + customPaths
        for candidate in candidates {
            guard let path = normalizedFolderPath(candidate), seen.insert(path).inserted else { continue }
            directories.append(URL(fileURLWithPath: path, isDirectory: true))
        }
        return directories
    }

    /// One spelling per folder: tilde expanded, `.` and `..` resolved,
    /// symlinks followed, no trailing slash. `nil` for a blank entry.
    nonisolated static func normalizedFolderPath(_ path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path
    }

    /// Picks up a change to the custom folders by starting monitoring over.
    ///
    /// Starting over makes the next scan a fresh baseline, so any download
    /// running at that moment is treated like one found at launch: it goes
    /// quiet and comes back once the slow check on such files sees it grow,
    /// within about fifteen seconds. That gap only follows a change made in
    /// Settings, and buys never having to reconcile one folder list's
    /// bookkeeping with another's.
    private func reloadWatchedFoldersIfNeeded() {
        guard Defaults[.enableDownloadListener] else { return }
        guard watchedDirectories != monitoredDirectories else { return }

        // Read before stopMonitoring clears it. Only a download view that is
        // actually up gets closed: closing hides whatever expanding view is
        // showing, which may well belong to something else.
        let wasShowingDownload = isDownloading
        stopMonitoring()
        if wasShowingDownload {
            closeDownloadViewImmediately()
        }
        startMonitoring()
    }
    
    private func startMonitoringIfNeeded() {
        if Defaults[.enableDownloadListener] {
            startMonitoring()
        } else {
            let wasShowingDownload = isDownloading
            stopMonitoring()
            // Not updateDownloadingState: stopMonitoring has already cleared
            // isDownloading, which is the flag that call checks before doing
            // anything, so switching the listener off mid-download left the
            // live activity on screen with nothing left to close it.
            //
            // And only when one was up: closing hides whichever expanding view
            // is showing, so switching detection off in Settings would
            // otherwise dismiss, say, a battery alert.
            if wasShowingDownload {
                closeDownloadViewImmediately()
            }
        }
    }
    
    private func startMonitoring() {
        startMonitoring(directories: watchedDirectories)
    }

    private func startMonitoring(directories: [URL]) {
        guard sources.isEmpty, !directories.isEmpty else { return }
        
        monitorSession &+= 1
        let session = monitorSession
        hasPerformedInitialScan = false
        previousInProgressFiles.removeAll()
        ignoredFiles.removeAll()
        vanishedSinceActive.removeAll()
        destinationStampsWhenStarted.removeAll()
        isDownloading = false
        resetStall()
        monitoredDirectories = directories

        for directory in directories {
            let fd = open(directory.path, O_EVTONLY)
            guard fd >= 0 else { continue }

            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .attrib],
                queue: queue
            )

            // An event in any one folder rescans them all, so each scan is
            // one consistent picture rather than a folder's worth of news
            // merged into an older picture of the rest.
            src.setEventHandler { [weak self] in
                self?.scanDownloadsDirectories(directories, session: session)
            }

            src.setCancelHandler {
                close(fd)
            }

            sources.append(src)
        }
        guard !sources.isEmpty else { return }

        // Queued before the source is resumed, and onto the same serial queue
        // the event handler runs on, so the baseline is always the first scan
        // to be delivered. Resuming first let a download that appeared during
        // the baseline's own directory read be processed as a watcher event
        // while `hasPerformedInitialScan` was still false -- which files it as
        // pre-existing and ignored, after which the late baseline could drop
        // it with nothing to notice it again until the next directory event.
        // It also keeps the directory read off the main actor.
        queue.async { [weak self] in
            self?.scanDownloadsDirectories(directories, session: session)
        }
        sources.forEach { $0.resume() }
    }
    
    private func stopMonitoring() {
        sources.forEach { $0.cancel() }
        sources.removeAll()
        monitoredDirectories.removeAll()
        
        monitorSession &+= 1
        hasPerformedInitialScan = false
        previousInProgressFiles.removeAll()
        ignoredFiles.removeAll()
        vanishedSinceActive.removeAll()
        destinationStampsWhenStarted.removeAll()
        isDownloading = false
        stopSpeedSampling()
        stopWatchingIgnoredFiles()
    }

    /// Sampling is the only thing that can see a download stop moving: the
    /// temporary file stays on disk, so no directory event arrives.
    private func resetStall() {
        stall.reset()
        isDownloadStalled = false
    }

    // MARK: - Download speed

    /// Sampled on a timer rather than off the directory's change events: those
    /// fire when the folder's listing changes, and a file merely growing does
    /// not always produce one. Two evenly spaced samples are also what makes
    /// the figure a rate rather than whatever arrived between two arbitrary
    /// moments.
    private func startSpeedSampling() {
        guard speedTimer == nil else { return }

        speedSession &+= 1
        lastSpeedSample = nil
        smoothedSpeed = nil
        downloadSpeed = nil
        resetStall()

        let timer = Timer(timeInterval: Self.speedSampleInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sampleSpeed() }
        }
        RunLoop.main.add(timer, forMode: .common)
        speedTimer = timer
        sampleSpeed()
    }

    private func stopSpeedSampling() {
        speedSession &+= 1
        speedTimer?.invalidate()
        speedTimer = nil
        lastSpeedSample = nil
        smoothedSpeed = nil
        downloadSpeed = nil
        resetStall()
    }

    private func sampleSpeed() {
        let directories = monitoredDirectories
        guard !directories.isEmpty else { return }

        let session = speedSession
        queue.async { [weak self] in
            guard let self else { return }
            let reading = Self.sample(in: directories, at: Date())
            Task { @MainActor in
                self.recordSpeedSample(reading, session: session)
            }
        }
    }

    @MainActor
    private func recordSpeedSample(_ reading: DownloadsSample, session: Int) {
        // A reading measured before the current sampling session began says
        // nothing about it.
        guard session == speedSession else { return }

        defer { lastSpeedSample = reading }

        guard let previous = lastSpeedSample else { return }

        promoteResumedIgnoredFiles(from: previous, to: reading)
        guard isDownloading else { return }
        guard let sample = reading.rate(since: previous) else {
            // Nothing measurable across this pair. Drop the displayed rate
            // rather than carrying a stale one over the gap. The files that
            // were compared changed, so this is no evidence either way about
            // whether the ones still there are growing -- leave the stall
            // state where it is.
            smoothedSpeed = nil
            downloadSpeed = nil
            return
        }
        isDownloadStalled = stall.record(rate: sample, at: reading.takenAt)
        let smoothed = smoothedSpeed.map { $0 + (sample - $0) * Self.speedSmoothing } ?? sample
        smoothedSpeed = smoothed
        // Below a byte a second there is nothing worth showing, and a paused or
        // stalled download should not read as a very slow one.
        downloadSpeed = smoothed >= 1 ? smoothed : nil
    }

    /// Files present at launch may be paused downloads. Promote only the
    /// files that have subsequently grown, including when they resume.
    @discardableResult
    private func promoteResumedIgnoredFiles(from previous: DownloadsSample, to reading: DownloadsSample) -> Bool {
        let resumed = ignoredFiles.filter { name in
            guard let before = previous.sizes[name], let now = reading.sizes[name] else { return false }
            return now > before
        }
        guard !resumed.isEmpty else { return false }
        ignoredFiles.subtract(resumed)
        updateDownloadingState(isActive: true)
        return true
    }

    private func startWatchingIgnoredFiles() {
        guard ignoredWatchTimer == nil, !ignoredFiles.isEmpty else { return }

        ignoredWatchSession &+= 1
        lastIgnoredSample = nil
        unchangedIgnoredSamples = 0

        let timer = Timer(timeInterval: Self.ignoredWatchInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sampleIgnoredFiles() }
        }
        timer.tolerance = Self.ignoredWatchInterval / 3
        RunLoop.main.add(timer, forMode: .common)
        ignoredWatchTimer = timer
        sampleIgnoredFiles()
    }

    private func stopWatchingIgnoredFiles() {
        ignoredWatchSession &+= 1
        ignoredWatchTimer?.invalidate()
        ignoredWatchTimer = nil
        lastIgnoredSample = nil
    }

    private func sampleIgnoredFiles() {
        let directories = monitoredDirectories
        guard !directories.isEmpty else { return }

        let session = ignoredWatchSession
        queue.async { [weak self] in
            guard let self else { return }
            let reading = Self.sample(in: directories, at: Date())
            Task { @MainActor in
                self.recordIgnoredSample(reading, session: session)
            }
        }
    }

    private func recordIgnoredSample(_ reading: DownloadsSample, session: Int) {
        guard session == ignoredWatchSession else { return }

        let previous = lastIgnoredSample
        lastIgnoredSample = reading
        guard let previous else { return }

        if promoteResumedIgnoredFiles(from: previous, to: reading) {
            unchangedIgnoredSamples = 0
        } else {
            unchangedIgnoredSamples += 1
        }
        if ignoredFiles.isEmpty || unchangedIgnoredSamples >= Self.ignoredWatchLimit {
            stopWatchingIgnoredFiles()
        }
    }

    /// One reading of what the watched folders are holding.
    struct DownloadsSample: Equatable, Sendable {
        let bytes: Int64
        /// The in-progress files the total was taken across, by full path.
        let files: Set<String>
        let takenAt: Date
        var sizes: [String: Int64] = [:]

        /// The rate since an earlier reading, or nil when the pair cannot carry
        /// one.
        ///
        /// A download that ended between two readings took its bytes out of the
        /// total with it, so the difference across that pair is not a rate. A
        /// vanished file dragging the total down is the obvious case, but a
        /// completion alongside a faster download still nets positive: a 2 MB
        /// file finishing while another gains 5 MB reads as +3 MB, and would
        /// quietly understate the rate rather than being caught. So the test is
        /// whether any file left, not whether the total fell.
        func rate(since earlier: DownloadsSample) -> Double? {
            guard earlier.files.isSubset(of: files) else { return nil }

            let elapsed = takenAt.timeIntervalSince(earlier.takenAt)
            guard elapsed > 0 else { return nil }

            // Nothing removes bytes from a file that is still being written, so
            // a fall here is a truncation rather than a rate.
            let delta = bytes - earlier.bytes
            guard delta >= 0 else { return nil }

            return Double(delta) / elapsed
        }
    }

    /// What the in-progress files hold right now.
    ///
    /// Allocated size rather than logical size: a browser that reserves the
    /// whole file up front reports its final size from the first moment, which
    /// would read as a download that finished instantly and then never moved.
    /// Blocks on disk grow as the bytes actually arrive.
    nonisolated static func bytesInProgress(in directory: URL) -> Int64 {
        sample(in: directory, at: Date()).bytes
    }

    nonisolated static func sample(in directory: URL, at now: Date) -> DownloadsSample {
        sample(in: [directory], at: now)
    }

    /// One reading across several folders, with each file keyed by its full
    /// path -- the same key the directory scans use, so a sample's sizes line
    /// up with the scan's names. A folder that cannot be read contributes
    /// nothing.
    nonisolated static func sample(in directories: [URL], at now: Date) -> DownloadsSample {
        var bytes: Int64 = 0
        var files: Set<String> = []
        var sizes: [String: Int64] = [:]
        for directory in directories {
            guard let contents = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.fileAllocatedSizeKey, .fileSizeKey]
            ) else { continue }

            for url in contents {
                let path = url.path
                guard PartialDownload.isInProgress(path), files.insert(path).inserted else { continue }
                let size = allocatedBytes(of: url)
                sizes[path] = size
                bytes += size
            }
        }
        return DownloadsSample(bytes: bytes, files: files, takenAt: now, sizes: sizes)
    }

    /// The bytes one in-progress download is holding.
    ///
    /// Safari's `.download` is a bundle rather than a file: the bytes land in a
    /// child file and the directory entry itself never grows, so measuring only
    /// the top level reports every Safari download as permanently stalled.
    /// Chromium, Firefox and Opera all write a plain partial file, which the
    /// first branch handles.
    nonisolated private static func allocatedBytes(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileAllocatedSizeKey, .fileSizeKey]

        func size(of item: URL) -> Int64 {
            let values = try? item.resourceValues(forKeys: keys)
            guard values?.isDirectory != true,
                  let bytes = values?.fileAllocatedSize ?? values?.fileSize
            else { return 0 }
            return Int64(bytes)
        }

        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else {
            return size(of: url)
        }

        guard let children = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys)
        ) else { return 0 }

        return children.reduce(into: Int64(0)) { total, child in
            guard let child = child as? URL else { return }
            total += size(of: child)
        }
    }

    private static let speedSampleInterval: TimeInterval = 1
    private static let speedSmoothing: Double = 0.4
    
    /// Explicitly outside the main actor, because the directory source calls
    /// this from its own queue. Left isolated, the hop back was written as an
    /// unstructured `Task`, and one created from that queue never ran -- the
    /// listing was read and then silently dropped, so a download that appeared
    /// after launch was never noticed at all.
    ///
    /// Files are keyed by full path, so the same name in two watched folders
    /// is two downloads. A folder that cannot be listed -- deleted, or not
    /// readable -- is left out rather than failing the scan, which would
    /// otherwise stop one missing custom folder from ever letting the others
    /// report anything. Only a scan in which no folder could be read is
    /// dropped, as a single unreadable Downloads folder always was.
    nonisolated private func scanDownloadsDirectories(_ directories: [URL], session: Int) {
        var inProgressFiles: Set<String> = []
        var stamps: [String: Date] = [:]
        var listedAny = false

        for directory in directories {
            guard let contents = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
            ) else { continue }
            listedAny = true

            for url in contents {
                let path = url.path
                if PartialDownload.isInProgress(path) {
                    inProgressFiles.insert(path)
                }
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                guard (values?.fileSize ?? 0) > 0, let modified = values?.contentModificationDate else { continue }
                stamps[path] = modified
            }
        }
        guard listedAny else { return }

        let resolvedInProgressFiles = inProgressFiles
        let resolvedStamps = stamps
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard session == self.monitorSession else { return }
                self.processDownloadFiles(resolvedInProgressFiles, stamps: resolvedStamps)
            }
        }
    }
    
    private func processDownloadFiles(_ inProgressFiles: Set<String>, stamps: [String: Date]) {

        if !hasPerformedInitialScan {
            hasPerformedInitialScan = true
            previousInProgressFiles = inProgressFiles
            ignoredFiles = inProgressFiles
            for name in inProgressFiles {
                let target = PartialDownload.destination(of: name)
                destinationStampsWhenStarted[target] = stamps[target]
            }
            isDownloading = false
            startWatchingIgnoredFiles()
            return
        }

        let disappearedFiles = previousInProgressFiles.subtracting(inProgressFiles)
        let appearedFiles = inProgressFiles.subtracting(previousInProgressFiles)
        previousInProgressFiles = inProgressFiles

        // Captured the moment a download starts writing, and only then: taking
        // it later would record what this download had already put there.
        for name in appearedFiles {
            let target = PartialDownload.destination(of: name)
            destinationStampsWhenStarted[target] = stamps[target]
        }

        // Judged against the ignore list as it stands, before the expiry below.
        vanishedSinceActive.formUnion(disappearedFiles.subtracting(ignoredFiles))

        // A partial file present at launch is ignored by name, so a download
        // already running when the app starts does not claim an activity of its
        // own. Once that file is gone the name is free again — a later download
        // that happens to reuse it is a new download, and was otherwise ignored
        // for the life of the process.
        ignoredFiles.subtract(disappearedFiles)
        if ignoredFiles.isEmpty { stopWatchingIgnoredFiles() }

        let activeFiles = inProgressFiles.subtracting(ignoredFiles)

        if !activeFiles.isEmpty {
            // Covers both a download appearing and one still writing: the state
            // update is a no-op once the live activity is already showing.
            updateDownloadingState(isActive: true)
            return
        }

        // completion logic
        guard isDownloading else {
            vanishedSinceActive.removeAll()
            retainIgnoredDestinationStamps()
            return
        }

        // The completion animation owns the next couple of seconds, and a
        // directory event during them is likely rather than hypothetical --
        // the rename that finishes a download is itself one. Such a scan finds
        // nothing left to have completed, and would close the view mid-animation.
        guard !isDownloadCompleted else {
            vanishedSinceActive.removeAll()
            retainIgnoredDestinationStamps()
            return
        }

        // Nothing is being written any more, so the downloads that were running
        // have either landed on their destination or been abandoned. Only a
        // finished one earns the completion animation; the destination never
        // appears as a download of its own, because a file that is not still
        // being written is not a partial download.
        let completedFiles = PartialDownload.completed(
            among: vanishedSinceActive,
            stamps: stamps,
            stampsWhenStarted: destinationStampsWhenStarted
        )
        vanishedSinceActive.removeAll()
        retainIgnoredDestinationStamps()

        if completedFiles.isEmpty {
            closeDownloadViewImmediately()
        } else {
            updateDownloadingState(isActive: false)
        }
    }
    
    private func retainIgnoredDestinationStamps() {
        let targets = Set(ignoredFiles.map { PartialDownload.destination(of: $0) })
        destinationStampsWhenStarted = destinationStampsWhenStarted.filter { targets.contains($0.key) }
    }

#if DEBUG
    /// A manager that watches nothing, for tests.
    ///
    /// The scan-to-scan bookkeeping is the part worth testing and the part
    /// hardest to reach: it is driven by directory watchers on the real
    /// watched folders, so exercising it any other way means creating files
    /// on the machine running the tests and racing the file system for them.
    /// This builds the same object with no watcher attached, so scans can be
    /// handed to it directly.
    init(monitoringDisabledForTesting: Bool) {
        precondition(monitoringDisabledForTesting)
    }

    /// One scan, in the shape the directory watcher delivers them.
    ///
    /// - Parameters:
    ///   - inProgressFiles: the partial-download files in the folder now.
    ///   - stamps: modification dates of the **non-empty** files in the folder
    ///     now. An empty file has no entry, which is how Firefox's placeholder
    ///     destination is told apart from one that has been written.
    func processScanForTesting(_ inProgressFiles: Set<String>, stamps: [String: Date] = [:]) {
        processDownloadFiles(inProgressFiles, stamps: stamps)
    }

    /// Watches exactly `directories`, with real directory watchers, so the
    /// several-folder plumbing can be exercised on throwaway folders instead
    /// of the real Downloads folder and the saved settings.
    func startMonitoringForTesting(_ directories: [URL]) {
        startMonitoring(directories: directories)
    }

    func stopMonitoringForTesting() {
        stopMonitoring()
    }

    var hasPerformedInitialScanForTesting: Bool { hasPerformedInitialScan }
    var isSpeedSamplingForTesting: Bool { speedTimer != nil }
    var isWatchingIgnoredFilesForTesting: Bool { ignoredWatchTimer != nil }

    func recordIgnoredSampleForTesting(_ reading: DownloadsSample) {
        recordIgnoredSample(reading, session: ignoredWatchSession)
    }

    /// One speed reading, in the shape the sampler delivers them.
    ///
    /// The timer that normally drives this is started by the live activity, so
    /// the stalled state it feeds would otherwise only be reachable by pausing
    /// a real download in a real browser.
    func recordSpeedSampleForTesting(_ reading: DownloadsSample, session: Int? = nil) {
        recordSpeedSample(reading, session: session ?? speedSession)
    }
#endif

    private func requestDownloadsPermissionIfNeeded() {
        guard let downloadsDirectory else { return }
        _ = try? FileManager.default.contentsOfDirectory(at: downloadsDirectory, includingPropertiesForKeys: nil)
    }
    
    private func updateDownloadingState(isActive: Bool) {
        completionTimer?.invalidate()
        completionTimer = nil
        
        if isActive {
            isDownloadCompleted = false
            
            // Outside the `!isDownloading` branch below: completion stops the
            // speed timer but holds `isDownloading` true for the two-second
            // completion animation, so a download starting inside that window
            // would never begin sampling and would show no speed for its whole
            // life. `startSpeedSampling` no-ops while a timer is already live,
            // so asking every time is safe.
            startSpeedSampling()

            if !isDownloading {
                withAnimation(.smooth) {
                    isDownloading = true
                }
                coordinator.toggleExpandingView(
                    status: true,
                    type: .download,
                    value: 0
                )
            }
            
        } else {
            if isDownloading {
                stopSpeedSampling()
                withAnimation(.smooth) {
                    isDownloadCompleted = true
                }
                
                completionTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: false) { [weak self] _ in
                    Task { @MainActor in
                        self?.closeDownloadView()
                    }
                }
            }
        }
    }
    
    private func closeDownloadView() {
        withAnimation(.smooth) {
            isDownloading = false
            isDownloadCompleted = false
        }
        
        coordinator.toggleExpandingView(
            status: false,
            type: .download,
            value: 0
        )
    }
    
    private func closeDownloadViewImmediately() {
        completionTimer?.invalidate()
        completionTimer = nil
        // Without this a cancelled download leaves the sampler scanning the
        // Downloads folder every second, and the next download inherits its
        // stale samples because `startSpeedSampling` sees a live timer and
        // skips the reset.
        stopSpeedSampling()
        
        withAnimation(.smooth) {
            isDownloading = false
            isDownloadCompleted = false
        }
        
        coordinator.toggleExpandingView(
            status: false,
            type: .download,
            value: 0
        )
    }
}
