/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import SwiftUI

/// One lyric line in a fixed width, for the classic layout's line under the
/// artist name.
///
/// A line that does not fit scrolls once, easing, until its end is in view,
/// and stays there -- lines change too often for a loop to be worth its
/// repeated copy. Its edges fade rather than being cut: the trailing edge
/// before `trailingReserve`, where something can sit over the line's end,
/// and the leading edge, across `leadingFade`, as the text moves off it.
///
/// The line itself is `content`, laid out on one row at its natural width.
struct FadingLyricLine<Content: View>: View {
    let width: CGFloat
    /// Room kept at the end of the line, which the text fades out before.
    var trailingReserve: CGFloat = 0
    /// Width of the fade at the line's leading edge.
    var leadingFade: CGFloat = 16
    @ViewBuilder let content: () -> Content

    @State private var textWidth: CGFloat = 0
    @State private var offset: CGFloat = 0
    @State private var scrollTask: Task<Void, Never>?

    private static var edgeFade: CGFloat { 16 }
    private static var speed: CGFloat { 40 }
    private static var startDelay: Duration { .milliseconds(600) }

    private var visibleWidth: CGFloat { max(0, width - trailingReserve) }
    private var overflow: CGFloat { max(0, textWidth - visibleWidth) }

    var body: some View {
        content()
            .fixedSize()
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { textWidth = proxy.size.width }
                        .onChange(of: proxy.size.width) { _, newWidth in textWidth = newWidth }
                }
            }
            .modifier(ScrolledLine(
                offset: offset,
                width: width,
                visibleWidth: visibleWidth,
                fadesTrailing: textWidth > visibleWidth - Self.edgeFade,
                leadingFade: leadingFade,
                trailingFade: Self.edgeFade
            ))
            .onChange(of: textWidth) { _, _ in scheduleScroll() }
            // The room changing matters as much as the text: the same line
            // in less space has further to go, or its end stays cut off.
            .onChange(of: visibleWidth) { _, _ in scheduleScroll() }
            .onAppear { scheduleScroll() }
            .onDisappear { scrollTask?.cancel() }
    }

    private func scheduleScroll() {
        scrollTask?.cancel()
        offset = 0
        guard overflow > 0 else { return }
        let distance = overflow + Self.edgeFade
        scrollTask = Task { @MainActor in
            try? await Task.sleep(for: Self.startDelay)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: Double(distance / Self.speed) + 0.3)) {
                offset = distance
            }
        }
    }
}

/// Moves the line by `offset` and masks its edges. The offset animates
/// through here, so the leading fade follows the text as it is drawn, frame
/// by frame: it is fully in once the text has moved a few points -- before
/// anything has reached the edge to be cut -- rather than coming in on a
/// clock of its own, too slowly over the whole scroll or too abruptly at
/// its start.
private struct ScrolledLine: ViewModifier, Animatable {
    var offset: CGFloat
    let width: CGFloat
    let visibleWidth: CGFloat
    let fadesTrailing: Bool
    let leadingFade: CGFloat
    let trailingFade: CGFloat

    var animatableData: CGFloat {
        get { offset }
        set { offset = newValue }
    }

    /// Room above and below the line for what rises or glows past its box,
    /// so the fade mask does not cut it off.
    private static let verticalBleed: CGFloat = 6

    func body(content: Content) -> some View {
        content
            .subpixelOffset(x: -offset)
            .frame(width: width, alignment: .leading)
            .padding(.vertical, Self.verticalBleed)
            .clipped()
            .mask { mask }
            .padding(.vertical, -Self.verticalBleed)
    }

    private var mask: LinearGradient {
        let total = max(width, 1)
        let leadingEnd = leadingFade / total
        let leadingStrength = min(1, max(0, offset / CompactTrackMarquee.fadeInTravel))
        let end = visibleWidth / total
        let trailingStart = max(leadingEnd, end - trailingFade / total)
        return LinearGradient(
            stops: [
                .init(color: .black.opacity(1 - leadingStrength), location: 0),
                .init(color: .black, location: leadingEnd),
                // Towards the reserved end only when the text reaches it.
                .init(color: .black, location: fadesTrailing ? trailingStart : 1),
                .init(color: fadesTrailing ? .clear : .black, location: fadesTrailing ? end : 1),
                .init(color: fadesTrailing ? .clear : .black, location: 1)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}

/// The classic layout's lyric line: the current line drawn the way the large
/// lyrics draw it -- the soft fill through each word, the lift, the glow on a
/// held syllable -- only smaller and on one row, scrolled by `FadingLyricLine`.
struct ClassicLyricLine: View {
    @ObservedObject private var musicManager = MusicManager.shared
    let width: CGFloat
    var trailingReserve: CGFloat = 0
    var leadingFade: CGFloat = 16

    static let fontSize: CGFloat = 12

    var body: some View {
        let index = musicManager.currentLyricIndex
        let lines = musicManager.syncedLyrics
        if lines.indices.contains(index) {
            let line = lines[index]
            let syllables = LyricSyllables.build(
                text: line.text,
                words: line.words,
                window: musicManager.lyricWindow(at: index),
                lineStart: line.timestamp
            )
            FadingLyricLine(width: width, trailingReserve: trailingReserve, leadingFade: leadingFade) {
                TimelineView(.animation(paused: !musicManager.isPlaying)) { timeline in
                    AppleMusicLyricLine(
                        syllables: syllables,
                        hasWordTiming: line.words != nil,
                        fontSize: Self.fontSize,
                        weight: .semibold,
                        time: musicManager.lyricPlaybackPosition(at: timeline.date),
                        sung: .white,
                        unsung: .white.opacity(0.45),
                        idle: .white.opacity(0.45),
                        lineSpacing: 0,
                        rasterizes: true
                    )
                }
            }
        }
    }
}
