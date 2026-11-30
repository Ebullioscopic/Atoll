//
//  SyncedLyricsList.swift
//  DynamicIsland
//
//  The scrolling, swept lyrics list shared by the notch's lyrics tab and the
//  expanded lock screen player, so the two cannot drift apart in how they
//  decide what a row is or which one is current.
//

import SwiftUI

/// A row in the lyrics list: either a sung line or a stretch of music with no
/// words, which is shown as a note rather than as blank space.
enum LyricRow: Identifiable {
    case line(index: Int, text: String)
    case instrumental(index: Int)

    /// The index into `syncedLyrics` this row is driven by, which is also what
    /// the scroll position and the current-line highlight key off.
    var index: Int {
        switch self {
        case let .line(index, _), let .instrumental(index): return index
        }
    }

    var id: Int { index }
}

enum SyncedLyricsRows {
    /// Gaps shorter than this are breaths between lines, not instrumental
    /// breaks, and showing a note for them would flicker.
    ///
    /// Read from `MusicManager` rather than restated here. The manager decides
    /// whether playback is *in* a break and this decides which rows are drawn
    /// as one; two copies of the number would let the notes on screen and the
    /// state behind them disagree about what counts as a break.
    static var instrumentalGapThreshold: TimeInterval { MusicManager.instrumentalBreakThreshold }

    /// Builds the display rows, inserting an instrumental marker wherever the
    /// track goes long enough without words.
    ///
    /// LRC marks where singing stops with a bare timestamp, so a gap is the
    /// stretch between such a marker and the next line. The run-up to the first
    /// line is treated the same way, which is what covers a song's intro.
    static func rows(for lines: [LyricLine], duration: TimeInterval) -> [LyricRow] {
        var rows: [LyricRow] = []

        // An intro long enough to sit through gets a marker of its own, keyed to
        // -1 -- the index the current line holds before the first line starts.
        // Decided from the first timestamp alone: keying it off "nothing added
        // yet" missed the case where the first entry is itself a qualifying gap
        // marker, which claims the first row and leaves the intro without one.
        if let first = lines.first, first.timestamp >= instrumentalGapThreshold {
            rows.append(.instrumental(index: -1))
        }

        for (index, lyric) in lines.enumerated() {
            let isBlank = lyric.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

            if isBlank {
                let end = index + 1 < lines.count ? lines[index + 1].timestamp : duration
                if end - lyric.timestamp >= instrumentalGapThreshold {
                    rows.append(.instrumental(index: index))
                }
                continue
            }

            rows.append(.line(index: index, text: lyric.text))
        }

        return rows
    }
}

/// Fixed slots around the existing synchronization index. Missing neighbors stay
/// blank, and gap markers never consume a sung context slot.
enum PinnedLyricsContextRows {
    struct Slot: Equatable {
        let text: String
        let isCurrent: Bool
    }

    static func slots(lines: [LyricLine], duration: TimeInterval, currentIndex: Int,
                      context: PinnedLyricContext) -> [Slot] {
        let rows = SyncedLyricsRows.rows(for: lines, duration: duration)
        // Parallel text at one timestamp belongs to one context slot. Keep the
        // first sung row in source order without guessing its language or
        // removing translations and romanization from the full lyrics panel.
        var timestamps = Set<TimeInterval>()
        let sung = rows.compactMap { row -> (index: Int, timestamp: TimeInterval, text: String)? in
            guard case let .line(index, text) = row,
                  lines[index].isTimed, LyricTextSemantics.isLyric(text),
                  timestamps.insert(lines[index].timestamp).inserted else { return nil }
            return (index, lines[index].timestamp, text)
        }
        let timestamp = lines.indices.contains(currentIndex) ? lines[currentIndex].timestamp : nil
        let radius = context.rawValue / 2
        let previous = Array(sung.filter { row in
            timestamp.map { row.timestamp < $0 } ?? (row.index < currentIndex)
        }.suffix(radius))
        let next = Array(sung.filter { row in
            timestamp.map { row.timestamp > $0 } ?? (row.index > currentIndex)
        }.prefix(radius))
        let current = sung.first { $0.timestamp == timestamp }?.text
        let inGap = rows.contains {
            if case let .instrumental(index) = $0 { return index == currentIndex }
            return false
        }
        let blank = Slot(text: "", isCurrent: false)
        var slots = Array(repeating: blank, count: radius - previous.count)
        slots += previous.map { Slot(text: $0.text, isCurrent: false) }
        slots.append(Slot(text: current ?? (inGap ? "♪" : ""), isCurrent: true))
        slots += next.map { Slot(text: $0.text, isCurrent: false) }
        slots += Array(repeating: blank, count: radius - next.count)
        return slots
    }
}

/// The colours and metrics a host gives the list, so the notch and the lock
/// screen can look like themselves while sharing the behaviour.
struct SyncedLyricsStyle {
    var fontSize: CGFloat = 14
    var currentFontSize: CGFloat?
    var lineSpacing: CGFloat = 8
    var lineLimit: Int = 2
    /// The note glyphs read as decoration rather than as words, so they stay
    /// smaller than the surrounding text.
    var instrumentalFontSize: CGFloat = 12
    var horizontalPadding: CGFloat = 12
    var verticalPadding: CGFloat = 4
    /// Colour a line has already been sung in.
    var sung: Color = .white
    /// Colour the remainder of the current line is drawn in.
    var unsung: Color
    /// Colour every line that is not the current one is drawn in.
    var idle: Color
    /// The host's own accent, at full strength. The gradient highlight runs
    /// from it into `sung` and back, so it needs the colour undimmed rather
    /// than the faded `unsung` the sweep leaves behind it.
    var tint: Color = .white
    /// Shown when the track has no synced lyrics at all.
    var placeholder: String = "Show lyrics here"
    /// Weight of the current line, and of every other line.
    var currentWeight: Font.Weight = .semibold
    var idleWeight: Font.Weight = .regular
    /// Apple Music's motion instead of a plain scrolling list: the current line
    /// sits near the top, the lines spring into place one after another, the
    /// rest are dimmed by distance, and sung words lift and glow.
    var flowing: Bool = false
    /// Where the current line's top sits in a flowing list, as a fraction of
    /// the list's height.
    var currentLineAnchor: CGFloat = 0.18
}

struct SyncedLyricsList: View {
    @ObservedObject var musicManager = MusicManager.shared
    let style: SyncedLyricsStyle

    @State private var lyrics: [LyricRow] = []

    var body: some View {
        if style.flowing {
            FlowingLyricsList(musicManager: musicManager, style: style)
        } else {
            scrollingList
        }
    }

    private var scrollingList: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                if lyrics.isEmpty {
                    Text(musicManager.currentLyrics.isEmpty ? style.placeholder : musicManager.currentLyrics)
                        .font(.system(size: style.fontSize, weight: .medium))
                        .foregroundStyle(style.idle)
                        .padding(.horizontal, style.horizontalPadding)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    // Redraw at 30fps while playing so the highlight tracks the music
                    // without stepping line by line, matching the lyric sweep rate.
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !musicManager.isPlaying)) { timeline in
                        let current = musicManager.currentLyricIndex
                        let progress = musicManager.currentLyricSweepProgress(at: timeline.date)

                        LazyVStack(alignment: .leading, spacing: style.lineSpacing) {
                            ForEach(lyrics) { row in
                                // Padding inside the width claim, not outside
                                // it: the other order made each row the full
                                // column wide *plus* its own insets, so long
                                // lines ran off the panel instead of wrapping.
                                lyricRow(row, isCurrent: row.index == current, progress: progress)
                                    .padding(.horizontal, style.horizontalPadding)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(row.index)
                            }
                        }
                        .padding(.vertical, style.verticalPadding)
                    }
                }
            }
            .scrollIndicators(.never)
            .onAppear {
                lyrics = SyncedLyricsRows.rows(for: musicManager.syncedLyrics, duration: musicManager.songDuration)
                // Nothing to animate away from: the list has only just appeared.
                DispatchQueue.main.async {
                    scroll(proxy, to: musicManager.currentLyricIndex, animated: false)
                }
            }
            .onChange(of: musicManager.currentLyricIndex) { _, index in
                scroll(proxy, to: index, animated: true)
            }
            // Inside the reader, not outside it. Out there these two had no
            // proxy to scroll with, so a new track rebuilt the rows underneath
            // a list still parked wherever the last one had scrolled it to.
            .onChange(of: musicManager.syncedLyrics) { _, newLyrics in
                lyrics = SyncedLyricsRows.rows(for: newLyrics, duration: musicManager.songDuration)
                // The rows have to exist before anything can be scrolled to
                // them, and they are only built on the line above.
                DispatchQueue.main.async {
                    scroll(proxy, to: musicManager.currentLyricIndex, animated: false)
                }
            }
            .onChange(of: musicManager.songDuration) { _, duration in
                // Duration closes the last line's window, so a trailing outro is only
                // marked once it is known -- and it can arrive after the lyrics do.
                lyrics = SyncedLyricsRows.rows(for: musicManager.syncedLyrics, duration: duration)
            }
        }
    }

    /// Brings the row for `index` into view.
    ///
    /// Not every index has a row of its own. A blank LRC marker too short to
    /// count as an instrumental break has none, and neither does -1 -- the
    /// index a track sits at before its first line -- unless the track opens
    /// with an intro long enough to be marked with notes.
    ///
    /// Mid-track a missing row means staying put, because the words on screen
    /// are still the right ones. Before the first line it means going to the
    /// top, and that is the case that was broken: the guard simply gave up, so
    /// whether a new song rewound the list came down to whether it happened to
    /// open with a long enough intro to have earned a marker.
    private func scroll(_ proxy: ScrollViewProxy, to index: Int, animated: Bool) {
        let target: Int?
        if lyrics.contains(where: { $0.index == index }) {
            target = index
        } else if index < 0 {
            target = lyrics.first?.index
        } else {
            target = nil
        }

        guard let target else { return }

        guard animated else {
            proxy.scrollTo(target, anchor: .center)
            return
        }
        withAnimation(.smooth(duration: 0.3)) {
            proxy.scrollTo(target, anchor: .center)
        }
    }

    @ViewBuilder
    private func lyricRow(_ row: LyricRow, isCurrent: Bool, progress: Double) -> some View {
        let size = isCurrent ? (style.currentFontSize ?? style.fontSize) : style.fontSize

        switch row {
        case let .line(_, text):
            // Word by word rather than one sweep across the whole block: a line
            // that wraps used to light its second row level with its first,
            // since a gradient over a two-line Text runs straight down both.
            SweptLyricText(
                text: text,
                fontSize: size,
                weight: isCurrent ? style.currentWeight : style.idleWeight,
                progress: progress,
                isCurrent: isCurrent,
                sung: style.sung,
                unsung: style.unsung,
                idle: style.idle,
                tint: style.tint
            )

        case .instrumental:
            swept(isCurrent: isCurrent, progress: progress) {
                InstrumentalBreakNotes(
                    fontSize: style.instrumentalFontSize,
                    weight: isCurrent ? .semibold : .regular
                )
            }
        }
    }

    @ViewBuilder
    private func swept<Content: View>(
        isCurrent: Bool,
        progress: Double,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .lyricSweep(
                progress: progress,
                isCurrent: isCurrent,
                sung: style.sung,
                unsung: style.unsung,
                idle: style.idle
            )
    }
}

// MARK: - Flowing (Apple Music style)

/// Heights of the flowing list's rows, keyed by row index.
private struct FlowingRowHeightsKey: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// The lyrics laid out the way Apple Music shows them.
///
/// Not a `ScrollView`: every row is moved by its own offset, each with its own
/// animation delay, so when the current line changes the rows below follow one
/// after another instead of the whole column sliding as a block. The offset is
/// worked out from measured row heights rather than from reported frames,
/// because a frame read inside an offset view moves with the offset and would
/// feed back into it.
private struct FlowingLyricsList: View {
    @ObservedObject var musicManager: MusicManager
    let style: SyncedLyricsStyle

    @State private var rows: [LyricRow] = []
    @State private var rowHeights: [Int: CGFloat] = [:]
    /// Each line's timed pieces, worked out once per set of rows rather than
    /// on every frame.
    @State private var syllables: [Int: [LyricSyllable]] = [:]
    @State private var hoveredRow: Int?
    /// While the reader is browsing, the point in the column (from its top)
    /// held at the current line's place -- an absolute position, so the
    /// passage being read stays put when playback moves on to another line.
    /// Nil when the column follows the current line.
    @State private var browseTop: CGFloat?
    @State private var viewportHeight: CGFloat = 0
    @State private var scrollReturnTask: Task<Void, Never>?
    @State private var scrollMonitor: Any?
    @State private var clock = LyricClock()

    var body: some View {
        GeometryReader { geo in
            // Worked out once for the column and its bottom fade, which both
            // need them; each is a pass over every row.
            let focus = rows.isEmpty ? 0 : focusPosition(for: musicManager.currentLyricIndex)
            let shift = rows.isEmpty ? 0 : columnShift(height: geo.size.height, focus: focus)
            Group {
                if rows.isEmpty {
                    Text(musicManager.currentLyrics.isEmpty ? style.placeholder : musicManager.currentLyrics)
                        .font(.system(size: style.fontSize, weight: style.idleWeight))
                        .foregroundStyle(style.idle)
                        .padding(.horizontal, style.horizontalPadding)
                        .padding(.top, geo.size.height * style.currentLineAnchor)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    column(focus: focus, shift: shift)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .mask(edgeFade(bottom: rows.isEmpty ? 1 : bottomFade(height: geo.size.height, shift: shift)))
            .onAppear { viewportHeight = geo.size.height }
            .onChange(of: geo.size.height) { _, height in viewportHeight = height }
        }
        .clipped()
        .contentShape(Rectangle())
        .onHover { hovering in
            hovering ? startScrollMonitor() : stopScrollMonitor()
        }
        .onDisappear {
            stopScrollMonitor()
            scrollReturnTask?.cancel()
        }
        .onAppear {
            rebuildRows()
        }
        .onChange(of: musicManager.syncedLyrics) { _, _ in
            rowHeights = [:]
            browseTop = nil
            clock.reset()
            rebuildRows()
        }
        .onChange(of: musicManager.songDuration) { _, _ in
            rebuildRows()
        }
    }

    private func rebuildRows() {
        let lines = musicManager.syncedLyrics
        rows = SyncedLyricsRows.rows(for: lines, duration: musicManager.songDuration)
        var built: [Int: [LyricSyllable]] = [:]
        for row in rows {
            guard case let .line(index, text) = row, lines.indices.contains(index) else { continue }
            built[index] = LyricSyllables.build(
                text: text,
                words: lines[index].words,
                window: musicManager.lyricWindow(at: index),
                lineStart: lines[index].timestamp
            )
        }
        syllables = built
    }

    private func column(focus: Int, shift: CGFloat) -> some View {
        let current = musicManager.currentLyricIndex

        return VStack(alignment: .leading, spacing: style.lineSpacing) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { position, row in
                let distance = position - focus
                let isCurrent = row.index == current

                rowContent(row, isCurrent: isCurrent, isNearCurrent: abs(distance) <= 8)
                    // Its own layer, so what the current line does from frame
                    // to frame never makes its neighbours redraw.
                    .compositingGroup()
                    .padding(.horizontal, style.horizontalPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: FlowingRowHeightsKey.self,
                                value: [row.index: proxy.size.height]
                            )
                        }
                    }
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        if hovering {
                            hoveredRow = row.index
                        } else if hoveredRow == row.index {
                            hoveredRow = nil
                        }
                    }
                    .onTapGesture {
                        seek(to: row)
                    }
                    .opacity(opacity(forDistance: distance))
                    .subpixelOffset(y: shift)
                    .animation(
                        .spring(response: 0.62, dampingFraction: 0.84)
                            .delay(delay(forDistance: distance)),
                        value: focus
                    )
            }
        }
        .onPreferenceChange(FlowingRowHeightsKey.self) { rowHeights = $0 }
    }

    /// Every row sits in its own timeline, paused unless it is the current
    /// line, so a row keeps its identity -- and can animate -- as it becomes
    /// current and as it stops being current.
    private func rowContent(_ row: LyricRow, isCurrent: Bool, isNearCurrent: Bool) -> some View {
        // Apple Music marks the line under the pointer, one that can be
        // clicked to jump to, by drawing it white -- no background.
        let isHovered = hoveredRow == row.index && !isCurrent && canSeek(to: row)

        // Paced by the display: a 60 fps sweep judders on a 120 Hz screen.
        return TimelineView(.animation(paused: !isCurrent || !musicManager.isPlaying)) { timeline in
            let time: TimeInterval? = isCurrent
                ? clock.time(musicManager.lyricPlaybackPosition(at: timeline.date), isPlaying: musicManager.isPlaying)
                : nil
            switch row {
            case let .line(index, _):
                AppleMusicLyricLine(
                    syllables: syllables[index] ?? [],
                    hasWordTiming: musicManager.syncedLyrics.indices.contains(index)
                        && musicManager.syncedLyrics[index].words != nil,
                    fontSize: style.fontSize,
                    weight: style.currentWeight,
                    time: time,
                    sung: style.sung,
                    unsung: style.unsung,
                    idle: isHovered ? style.sung : style.idle,
                    lineSpacing: style.fontSize * 0.18,
                    rasterizes: isNearCurrent
                )
                .animation(.easeOut(duration: 0.18), value: isHovered)
            case .instrumental:
                notes(
                    isCurrent: isCurrent,
                    progress: isCurrent ? musicManager.currentLyricSweepProgress(at: timeline.date) : 0
                )
            }
        }
    }

    private func notes(isCurrent: Bool, progress: Double) -> some View {
        InstrumentalBreakNotes(fontSize: style.instrumentalFontSize, weight: .bold)
            .lyricSweep(
                progress: progress,
                isCurrent: isCurrent,
                sung: style.sung,
                unsung: style.unsung,
                idle: style.idle
            )
    }

    // MARK: Scrolling

    /// Kept within the lyrics: from the first line's top to the last line's
    /// -- or further, when the last line wraps taller than the room below the
    /// current line's place, so its end can still be scrolled into view.
    private func clampedBrowseTop(_ value: CGFloat) -> CGFloat {
        guard !rows.isEmpty else { return 0 }
        let lastTop = top(ofRowAt: rows.count - 1)
        let bottom = top(ofRowAt: rows.count) - style.lineSpacing
        let roomBelowAnchor = viewportHeight * (1 - style.currentLineAnchor)
        let maximum = max(lastTop, bottom - roomBelowAnchor)
        return min(max(value, 0), maximum)
    }

    /// The wheel moves the column while the pointer is over it. A local
    /// monitor rather than a `ScrollView`, because the rows are placed by
    /// their own offsets to stagger as the current line changes.
    private func startScrollMonitor() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12
            guard delta != 0 else { return nil }
            // Start from where the column actually is, so overscrolling past
            // an end and coming back does not first have to undo the excess.
            let start = browseTop.map(clampedBrowseTop)
                ?? top(ofRowAt: focusPosition(for: musicManager.currentLyricIndex))
            browseTop = clampedBrowseTop(start - delta)
            scheduleReturnToCurrentLine()
            return nil
        }
    }

    private func stopScrollMonitor() {
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
        }
        scrollMonitor = nil
    }

    /// Like Apple Music, the column settles back on the line being sung a
    /// few seconds after the reader stops scrolling.
    private func scheduleReturnToCurrentLine() {
        scrollReturnTask?.cancel()
        scrollReturnTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.7, dampingFraction: 0.86)) {
                browseTop = nil
            }
        }
    }

    private func canSeek(to row: LyricRow) -> Bool {
        let lines = musicManager.syncedLyrics
        guard row.index >= 0 else { return true }
        return lines.indices.contains(row.index) && lines[row.index].isTimed
    }

    /// Jumps playback to the start of the clicked line. A hair past it, so
    /// the line that becomes current is this one rather than the one before.
    private func seek(to row: LyricRow) {
        guard canSeek(to: row) else { return }
        let start = row.index >= 0 ? musicManager.syncedLyrics[row.index].timestamp : 0
        musicManager.seek(to: max(0, start + 0.01))
        clock.reset()
        scrollReturnTask?.cancel()
        withAnimation(.spring(response: 0.6, dampingFraction: 0.86)) {
            browseTop = nil
        }
    }

    /// Position in `rows` of the row the column is anchored to. A blank marker
    /// too short to be drawn has no row, so the last row at or before the
    /// current index stands in; before the first line, the first row does.
    private func focusPosition(for index: Int) -> Int {
        rows.lastIndex(where: { $0.index <= index }) ?? 0
    }

    private func top(ofRowAt position: Int) -> CGFloat {
        guard position > 0 else { return 0 }
        return rows[..<position].reduce(0) { sum, row in
            sum + (rowHeights[row.index] ?? 0) + style.lineSpacing
        }
    }

    /// Rows below the current one follow it in turn; rows above leave at once.
    private func delay(forDistance distance: Int) -> Double {
        guard distance > 0 else { return 0 }
        return min(Double(distance) * 0.045, 0.27)
    }

    /// Apple Music keeps every other line at one grey and lets the edge fade
    /// do the rest; only lines already sung dim a little further.
    private func opacity(forDistance distance: Int) -> Double {
        distance < 0 ? 0.7 : 1
    }

    /// Where the top of the column sits: the line being followed (the
    /// current one, or the reader's place while browsing) at its anchor --
    /// except near the end, where the column stops once the last line has
    /// reached the bottom, and the lines left move down into the space rather
    /// than the lyrics running out above an empty panel.
    private func columnShift(height: CGFloat, focus: Int) -> CGFloat {
        let anchor = height * style.currentLineAnchor
        let followed = browseTop.map(clampedBrowseTop) ?? top(ofRowAt: focus)
        let bottommost = height - contentBottom
        // Never past the anchor at the top, so a song shorter than the panel
        // still starts at the current line's place.
        return min(max(anchor - followed, bottommost), anchor)
    }

    /// Bottom of the last line, from the top of the column.
    private var contentBottom: CGFloat {
        guard !rows.isEmpty else { return 0 }
        return top(ofRowAt: rows.count) - style.lineSpacing
    }

    /// How strongly the bottom edge fades, 0...1: fully while more lyrics
    /// run on below it, easing off as the last line comes up to the bottom,
    /// so the end of the song is not left half faded.
    private func bottomFade(height: CGFloat, shift: CGFloat) -> CGFloat {
        guard height > 0 else { return 1 }
        let below = contentBottom + shift - height
        return min(max(below / (height * 0.3), 0), 1)
    }

    private func edgeFade(bottom: CGFloat) -> some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: style.currentLineAnchor * 0.75),
                .init(color: .black, location: 0.7),
                .init(color: .black.opacity(Double(1 - bottom)), location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .animation(.easeInOut(duration: 0.5), value: bottom)
    }
}

/// Playback time for the sweep, without the small steps back a refreshed
/// position report makes.
///
/// The position is an estimate between reports from the player, and each new
/// report corrects it -- often by a few tens of milliseconds backwards, which
/// pulled the fill back across a letter it had already lit. Small backward
/// corrections are held until playback catches up; a real jump (a seek, or a
/// correction over a quarter of a second) goes through at once.
final class LyricClock {
    private var last: TimeInterval?

    func time(_ raw: TimeInterval, isPlaying: Bool) -> TimeInterval {
        guard isPlaying, let previous = last, raw < previous else {
            last = raw
            return raw
        }
        // A small step back is held; a real jump back becomes the new
        // baseline, so the corrections that follow it are held in turn.
        if previous - raw < Self.heldCorrection { return previous }
        last = raw
        return raw
    }

    /// Backward corrections smaller than this are held rather than shown.
    static let heldCorrection: TimeInterval = 0.25

    func reset() {
        last = nil
    }
}
