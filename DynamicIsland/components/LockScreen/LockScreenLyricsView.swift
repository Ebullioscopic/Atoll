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

import SwiftUI

/// Sizes for the full-screen lyrics, in proportion to the display they are on.
struct LockScreenLyricsLayout: Equatable {
    let size: CGSize

    var artworkSide: CGFloat { min(size.width * 0.21, size.height * 0.36) }
    var spacing: CGFloat { size.width * 0.05 }
    var lyricsWidth: CGFloat { size.width * 0.42 }
    var lyricsHeight: CGFloat { size.height * 0.66 }
    var fontSize: CGFloat { min(max(size.width * 0.0205, 20), 46).rounded() }
    var rowSpacing: CGFloat { fontSize * 0.75 }
    var titleFontSize: CGFloat { (fontSize * 0.66).rounded() }
    var artistFontSize: CGFloat { (fontSize * 0.46).rounded() }
}

/// The song's lyrics across the whole lock screen, over the album's colors and
/// beside the song and its controls.
struct LockScreenLyricsView: View {
    static let fadeDuration: TimeInterval = 0.35

    @ObservedObject var animator: LockScreenPanelAnimator
    let close: () -> Void

    @ObservedObject private var musicManager = MusicManager.shared
    @ObservedObject private var activityGate = ActivityGate.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    @State private var isPointerOnPlayer = false

    /// Nothing moves for a display that is off.
    private var isAsleep: Bool { activityGate.shouldSuspendBackgroundWork }

    var body: some View {
        GeometryReader { geometry in
            let layout = LockScreenLyricsLayout(size: geometry.size)
            ZStack {
                ArtworkAuraView(artwork: musicManager.albumArt, isMoving: musicManager.isPlaying && !reduceMotion && !isAsleep)
                    .accessibilityHidden(true)

                HStack(spacing: layout.spacing) {
                    player(layout)
                    if !musicManager.syncedLyrics.isEmpty {
                        LockScreenLyricsList(musicManager: musicManager, layout: layout, isPaused: isAsleep)
                            .frame(width: layout.lyricsWidth, height: layout.lyricsHeight)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .scaleEffect(animator.isPresented || reduceMotion ? 1 : 0.96)
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.5), value: musicManager.syncedLyrics.isEmpty)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture(perform: close)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Full-screen lyrics"))
        .accessibilityAction(.escape, close)
        .accessibilityAction(named: Text("Close"), close)
        .opacity(animator.isPresented ? 1 : 0)
        .animation(.easeInOut(duration: Self.fadeDuration), value: animator.isPresented)
        .environment(\.colorScheme, .dark)
    }

    // MARK: Player

    private func player(_ layout: LockScreenLyricsLayout) -> some View {
        let side = layout.artworkSide
        // What only shows under the pointer has to be there for VoiceOver.
        let showsControls = isPointerOnPlayer || !musicManager.isPlaying || isVoiceOverOn
        return VStack(spacing: 0) {
            Image(nsImage: musicManager.albumArt)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: side * 0.06, style: .continuous))
                .shadow(color: .black.opacity(0.45), radius: 30, y: 16)
                .scaleEffect(musicManager.isPlaying || reduceMotion ? 1 : 0.93)
                .animation(.smooth(duration: 0.4), value: musicManager.isPlaying)
                .accessibilityHidden(true)

            VStack(spacing: 4) {
                Text(musicManager.songTitle)
                    .font(.system(size: layout.titleFontSize, weight: .semibold))
                    .foregroundStyle(.white)
                Text(musicManager.artistName)
                    .font(.system(size: layout.artistFontSize, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .lineLimit(1)
            .padding(.top, side * 0.09)
            .accessibilityElement(children: .combine)

            if !musicManager.isLiveStream, musicManager.songDuration > 0 {
                progress
                    .padding(.top, side * 0.06)
            }

            controls(spacing: side * 0.12)
                .padding(.top, side * 0.05)
                .opacity(showsControls ? 1 : 0)
                .animation(.easeInOut(duration: 0.2), value: showsControls)
        }
        .frame(width: side)
        .contentShape(Rectangle())
        .onHover { isPointerOnPlayer = $0 }
    }

    private var progress: some View {
        // The bar moves by less than a point a second.
        TimelineView(.animation(minimumInterval: 0.5, paused: !musicManager.isPlaying || isAsleep)) { timeline in
            let duration = musicManager.songDuration
            let position = min(max(musicManager.estimatedPlaybackPosition(at: timeline.date), 0), duration)
            VStack(spacing: 6) {
                GeometryReader { bar in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.2))
                        Capsule().fill(.white.opacity(0.9))
                            .frame(width: bar.size.width * position / duration)
                    }
                }
                .frame(height: 3)

                HStack {
                    Text(Self.time(position))
                    Spacer()
                    Text("-" + Self.time(duration - position))
                }
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.5))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Progress"))
            .accessibilityValue(Text(verbatim: "\(Self.time(position)) / \(Self.time(duration))"))
        }
    }

    private func controls(spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            control("backward.fill", size: 18, label: "Previous Track") { musicManager.previousTrack() }
            control(musicManager.isPlaying ? "pause.fill" : "play.fill", size: 26, label: musicManager.isPlaying ? "Pause" : "Play") {
                musicManager.togglePlay()
            }
            control("forward.fill", size: 18, label: "Next Track") { musicManager.nextTrack() }
        }
    }

    private func control(
        _ symbol: String, size: CGFloat, label: LocalizedStringKey, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }

    static func time(_ seconds: TimeInterval) -> String {
        let whole = Int(max(0, seconds).rounded(.down))
        let (hours, minutes, rest) = (whole / 3600, whole / 60 % 60, whole % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%d:%02d", minutes, rest)
    }
}

/// The lyrics, placed so that the line being sung stays at the same height.
struct LockScreenLyricsList: View {
    @ObservedObject var musicManager: MusicManager
    let layout: LockScreenLyricsLayout
    var isPaused = false

    @State private var rows: [LyricRow] = []
    @State private var timedPieces: [Int: [LyricSweepPiece]] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn

    /// A little above the middle: what comes next matters more than what was.
    static let anchor: CGFloat = 0.42

    var body: some View {
        Group {
            if musicManager.hasTimedLyrics {
                followed
            } else {
                scrolled
            }
        }
        .mask(edgeFade)
        .onAppear(perform: rebuild)
        .onChange(of: musicManager.syncedLyrics) { rebuild() }
        // Closes the last line's window, and can arrive after the lyrics.
        .onChange(of: musicManager.songDuration) { rebuild() }
    }

    /// Timed lyrics: the lines around the one being sung, and no others.
    ///
    /// What an update of this screen costs grows with every view it holds, in
    /// sight or not, and a line is a view per word. A whole song kept here made
    /// each frame of the sweep several times dearer than the lines that show.
    /// VoiceOver reads the views, though, so with it on they are all there.
    private var followed: some View {
        let focus = Self.focus(in: rows, currentIndex: musicManager.currentLyricIndex)
        let shown = isVoiceOverOn ? rows.indices : Self.shown(focus: focus, count: rows.count, layout: layout)
        return LyricsFocusLayout(focus: focus - shown.lowerBound, anchor: Self.anchor, spacing: layout.rowSpacing) {
            ForEach(shown, id: \.self) { place in
                row(rows[place], distance: place - focus)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Rows come and go beyond the faded edges.
                    .transition(.identity)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.6), value: focus)
        .clipped()
    }

    /// Lyrics without timings have no line to follow, so they are scrolled by
    /// hand, and nothing in them moves.
    private var scrolled: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: layout.rowSpacing) {
                ForEach(rows) { row in
                    self.row(row, distance: 0)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.vertical, layout.lyricsHeight * 0.12)
        }
        .scrollIndicators(.never)
    }

    private var edgeFade: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.2),
                .init(color: .black, location: 0.72),
                .init(color: .clear, location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    @ViewBuilder
    private func row(_ row: LyricRow, distance: Int) -> some View {
        let isCurrent = row.index == musicManager.currentLyricIndex
        // Only the line being sung is redrawn as it goes.
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isCurrent || !musicManager.isPlaying || isPaused)) { timeline in
            let progress = isCurrent ? musicManager.currentLyricSweepProgress(at: timeline.date) : 0
            switch row {
            case let .line(index, text):
                SweptLyricText(
                    text: text,
                    fontSize: layout.fontSize,
                    weight: .bold,
                    progress: progress,
                    isCurrent: isCurrent,
                    sung: .white,
                    unsung: .white.opacity(0.4),
                    idle: .white,
                    tint: .white.opacity(0.7),
                    timedPieces: timedPieces[index]
                )
            case .instrumental:
                InstrumentalBreakNotes(fontSize: layout.fontSize * 0.7, weight: .bold)
                    .lyricSweep(
                        progress: progress,
                        isCurrent: isCurrent,
                        sung: .white,
                        unsung: .white.opacity(0.4),
                        idle: .white
                    )
            }
        }
        .opacity(Self.opacity(isCurrent: isCurrent, distance: distance, isTimed: musicManager.hasTimedLyrics))
        .blur(radius: Self.blur(distance: isCurrent ? 0 : distance))
        .scaleEffect(isCurrent || reduceMotion ? 1 : 0.97, anchor: .leading)
        .animation(reduceMotion ? nil : .smooth(duration: 0.45), value: distance)
        .animation(reduceMotion ? nil : .smooth(duration: 0.45), value: isCurrent)
        // Word-timed lines are a view per word, which would be read one by one.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: row.spokenText))
        .accessibilityAddTraits(isCurrent ? [.isStaticText, .isSelected] : .isStaticText)
        .accessibilityHidden(row.spokenText.isEmpty)
    }

    /// The place of the row playback has got to. Not every line has a row: a
    /// short break has none, and the row before it is then where things stand.
    static func focus(in rows: [LyricRow], currentIndex: Int) -> Int {
        rows.lastIndex { $0.index <= currentIndex } ?? 0
    }

    static func opacity(isCurrent: Bool, distance: Int, isTimed: Bool) -> Double {
        guard isTimed else { return 0.85 }
        if isCurrent { return 1 }
        return distance <= 0 ? 0.28 : 0.4
    }

    /// Lines still to come go out of focus the further off they are.
    static func blur(distance: Int) -> CGFloat {
        guard distance > 0 else { return 0 }
        return min(CGFloat(distance) * 0.45, 2.2)
    }

    /// The places of the rows that are built for a given focus: as many as the
    /// column has room for either side of it, and one more, so that rows arrive
    /// and leave out of sight. A line is taken to be as high as its font size.
    /// It is a little higher, which makes up for the lower rows of the breaks.
    static func shown(focus: Int, count: Int, layout: LockScreenLyricsLayout) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let focus = min(max(focus, 0), count - 1)
        let step = layout.fontSize + layout.rowSpacing
        let before = Int((layout.lyricsHeight * anchor / step).rounded(.up)) + 1
        let after = Int((layout.lyricsHeight * (1 - anchor) / step).rounded(.up)) + 1
        return max(focus - before, 0)..<min(focus + after + 1, count)
    }

    private func rebuild() {
        rows = SyncedLyricsRows.rows(for: musicManager.syncedLyrics, duration: musicManager.songDuration)
        timedPieces = SyncedLyricsRows.timedPieces(for: musicManager.syncedLyrics, duration: musicManager.songDuration)
    }
}

/// A column of rows in which one keeps its place, whatever the heights of
/// those above it: the row in focus sits at `anchor` of the height, and the
/// others follow on from it upwards and downwards.
struct LyricsFocusLayout: Layout {
    /// Which of the subviews is in focus.
    var focus: Int
    /// Where it sits, as a fraction of the height, measured to the same
    /// fraction of its own height.
    var anchor: CGFloat
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let width = ProposedViewSize(width: bounds.width, height: nil)
        let heights = subviews.map { $0.sizeThatFits(width).height }
        let tops = Self.tops(heights: heights, focus: focus, anchor: anchor, height: bounds.height, spacing: spacing)
        for (subview, top) in zip(subviews, tops) {
            subview.place(at: CGPoint(x: bounds.minX, y: bounds.minY + top), anchor: .topLeading, proposal: width)
        }
    }

    /// The top of each row, from the top of the column.
    static func tops(heights: [CGFloat], focus: Int, anchor: CGFloat, height: CGFloat, spacing: CGFloat) -> [CGFloat] {
        guard !heights.isEmpty else { return [] }
        let focus = min(max(focus, 0), heights.count - 1)
        var tops = [CGFloat](repeating: 0, count: heights.count)
        tops[focus] = (height - heights[focus]) * anchor
        for place in stride(from: focus - 1, through: 0, by: -1) {
            tops[place] = tops[place + 1] - spacing - heights[place]
        }
        for place in (focus + 1)..<max(heights.count, focus + 1) {
            tops[place] = tops[place - 1] + heights[place - 1] + spacing
        }
        return tops
    }
}

private extension LyricRow {
    var spokenText: String {
        if case let .line(_, text) = self { return text }
        return ""
    }
}
