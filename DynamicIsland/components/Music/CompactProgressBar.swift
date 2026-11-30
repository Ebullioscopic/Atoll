/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import Defaults
import SwiftUI

/// The player's progress bar in the notch's home view, as Apple Music's mini
/// player draws it, and one view in both lyrics layouts -- so a layout change
/// carries the bar to its new place and length rather than swapping bars.
///
/// A thin line at rest. When the pointer comes onto it, it thickens and the
/// elapsed and remaining times blur in just above its ends over a soft dark
/// backdrop, while the host blurs its track info (`isEngaged`). Dragging
/// scrubs, and the track is sought on release. The bar lays itself out in
/// whatever frame it is given; the host animates that frame.
struct CompactProgressBar: View {
    @ObservedObject private var musicManager = MusicManager.shared
    @Default(.sliderColor) private var sliderColor
    @Default(.enableRealTimeWaveform) private var enableRealTimeWaveform
    @Default(.enableWaveformScrubber) private var enableWaveformScrubber
    @Default(.coloredSpectrogram) private var coloredSpectrogram

    /// True while the bar is hovered or dragged, for the host to blur what
    /// the times are drawn over.
    @Binding var isEngaged: Bool

    @State private var isHovering = false
    /// Where the pointer has the playhead while scrubbing; nil otherwise.
    @State private var scrubPosition: Double?

    /// Height of the bar's slot; the bar grows upward from near its bottom,
    /// the way Apple Music's does.
    static let height: CGFloat = 12
    /// How long the hover change takes.
    static let transitionDuration: TimeInterval = 0.35

    private static let restingThickness: CGFloat = 2
    private static let engagedThickness: CGFloat = 7
    private static let bottomInset: CGFloat = 2
    private static let timesGap: CGFloat = 5
    private static let backdropHeight: CGFloat = 46
    /// The waveform rises out of the bar's baseline into the gap below the
    /// times, without reaching them.
    private static let waveformHeight: CGFloat = engagedThickness + timesGap

    private var isScrubbing: Bool { scrubPosition != nil }
    private var engaged: Bool { isHovering || isScrubbing }

    /// While the bar is in use, the scrubbable real-time waveform takes its
    /// place when both waveform settings are on, as in the standard slider.
    private var showsWaveform: Bool {
        engaged && enableRealTimeWaveform && enableWaveformScrubber && !musicManager.isLiveStream
    }

    private var duration: Double {
        let duration = musicManager.songDuration
        return MusicSliderView.isUsableDuration(duration) ? duration : 0
    }

    private var thickness: CGFloat {
        engaged ? Self.engagedThickness : Self.restingThickness
    }

    /// Centre of the bar, from the top of the frame.
    private func barCenterY(in height: CGFloat) -> CGFloat {
        height - Self.bottomInset - thickness / 2
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            // Read once rather than in every frame the timeline draws.
            let tint = self.tint
            // Paused whenever the position cannot move or is not shown: a live
            // stream draws no position, and at a rate of 0 it stands still.
            TimelineView(.animation(paused: !musicManager.isPlaying || isScrubbing
                || musicManager.isLiveStream || musicManager.playbackRate == 0)) { timeline in
                let position = scrubPosition ?? musicManager.estimatedPlaybackPosition(at: timeline.date)
                ZStack(alignment: .topLeading) {
                    // The backdrop behind the bar and its times.
                    LinearGradient(
                        colors: [.black.opacity(0), .black.opacity(0.55), .black.opacity(0.8)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(width: size.width + 20, height: Self.backdropHeight)
                    .position(x: size.width / 2, y: size.height - Self.backdropHeight / 2)
                    .opacity(engaged ? 1 : 0)
                    .allowsHitTesting(false)

                    bar(position: position, width: size.width, tint: tint)
                        .position(
                            x: size.width / 2,
                            // The waveform stands on the bar's baseline.
                            y: showsWaveform
                                ? size.height - Self.bottomInset - Self.waveformHeight / 2
                                : barCenterY(in: size.height)
                        )

                    // Times above the bar while it is in use.
                    times(position: position)
                        .frame(width: size.width)
                        .position(
                            x: size.width / 2,
                            y: size.height - Self.bottomInset - Self.engagedThickness - Self.timesGap - 8
                        )
                        .opacity(engaged && !musicManager.isLiveStream ? 1 : 0)
                        .blur(radius: engaged ? 0 : 4)
                }
                .frame(width: size.width, height: size.height, alignment: .topLeading)
            }
            .contentShape(Rectangle())
            .gesture(scrubGesture(width: size.width))
        }
        .onHover { hovering in
            isHovering = hovering
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: isScrubbing)
        .animation(.easeInOut(duration: Self.transitionDuration), value: engaged)
        .onChange(of: engaged) { _, value in
            isEngaged = value
        }
        .onDisappear {
            isEngaged = false
        }
    }

    @ViewBuilder
    private func bar(position: Double, width: CGFloat, tint: Color) -> some View {
        if musicManager.isLiveStream {
            LiveStreamProgressIndicator(tint: tint)
                .frame(width: width, height: thickness)
        } else if showsWaveform {
            RealTimeWaveformScrubberView(
                color: tint,
                secondaryColor: coloredSpectrogram ? Color(nsColor: musicManager.secondaryColor) : nil,
                progress: duration > 0 ? min(max(position / duration, 0), 1) : 0,
                minHeight: thickness
            )
            .frame(width: width, height: Self.waveformHeight)
        } else {
            let progress = duration > 0 ? min(max(position / duration, 0), 1) : 0
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.22))
                Capsule()
                    .fill(tint)
                    .frame(width: max(thickness, max(width, 1) * progress))
                    .opacity(progress > 0 ? 1 : 0)
            }
            .frame(width: width, height: thickness)
        }
    }

    private func scrubGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { gesture in
                guard duration > 0, !musicManager.isLiveStream else { return }
                scrubPosition = min(max(gesture.location.x / max(width, 1), 0), 1) * duration
            }
            .onEnded { _ in
                if let target = scrubPosition {
                    musicManager.seek(to: target)
                }
                scrubPosition = nil
            }
    }

    private func times(position: Double) -> some View {
        HStack {
            Text(MusicSliderView.timeString(from: position))
            Spacer()
            // A true minus sign, as Apple Music writes the time remaining.
            Text(duration > 0
                 ? "\u{2212}" + MusicSliderView.timeString(from: max(duration - position, 0))
                 : MusicSliderView.unknownTime)
        }
        .font(.system(size: 13, weight: .semibold).monospacedDigit())
        .foregroundStyle(Color.white)
        .allowsHitTesting(false)
    }

    private var tint: Color {
        switch sliderColor {
        case .albumArt:
            return musicManager.albumTint
        case .accent:
            return .accentColor
        case .white:
            return .white
        }
    }
}
