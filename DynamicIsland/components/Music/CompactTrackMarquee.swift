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

/// The title and the artist line of the compact player, scrolled together the
/// way Apple Music scrolls them.
///
/// Each line that does not fit loops: it moves left until a copy of itself,
/// following a gap behind, has taken its place. The lines start together and
/// move at one speed, easing in and out. A line that finishes its lap while
/// the other is still moving carries straight on into another lap; a line
/// that finishes when the other is mid-lap waits for that lap to end. So a
/// long title `a` and a short artist `b` go: both start, `b` ends its lap and
/// keeps going with its copy `b2` behind it, `a` ends and waits for `b2` to
/// finish, and then both rest and start again together -- and the other way
/// round when the artist is the longer one.
///
/// Both lines slide in under the artwork, which sits on top with its glow, so
/// the left edge disappears into the album's light rather than a mask. The
/// right edge fades only while a line is moving, coming in as it speeds up
/// and melting away as it slows to a stop.
///
/// The row is as wide as the whole header, artwork included; the text rests
/// `leadingInset` in from its left edge, beside the artwork.
struct CompactTrackMarquee: View {
    struct Line {
        let text: String
        let font: Font
        let color: Color
        var badge: AnyView? = nil
    }

    let title: Line
    let subtitle: Line
    let rowWidth: CGFloat
    let leadingInset: CGFloat

    /// Cruising speed, in points per second.
    private static let speed: CGFloat = 30
    /// Time taken to reach cruising speed, and to come back to rest.
    private static let ramp: TimeInterval = 0.8
    /// Rest between cycles, with every line at its start.
    private static let rest: TimeInterval = 2.5
    /// Space between a line and the copy that follows it round.
    private static let gap: CGFloat = 40
    private static let edgeFade: CGFloat = 16
    /// Width of the fade in front of the artwork, ending at the resting text.
    private static let leadingFade: CGFloat = 14

    @State private var titleWidth: CGFloat = 0
    @State private var subtitleWidth: CGFloat = 0
    @State private var cycleStart = Date()

    private var visibleWidth: CGFloat { max(0, rowWidth - leadingInset) }

    /// One lap: the line plus the gap, when the line does not fit; 0 when it does.
    private func lap(_ width: CGFloat) -> CGFloat {
        width > visibleWidth ? width + Self.gap : 0
    }

    /// How far each line travels in one cycle. The line with the longest lap
    /// goes round once; the others go round as many times as it takes to
    /// cover at least that much, ending on a lap boundary.
    private var distances: (title: CGFloat, subtitle: CGFloat) {
        let titleLap = lap(titleWidth)
        let subtitleLap = lap(subtitleWidth)
        let longest = max(titleLap, subtitleLap)
        func laps(_ lap: CGFloat) -> CGFloat {
            guard lap > 0 else { return 0 }
            return (longest / lap).rounded(.up) * lap
        }
        return (laps(titleLap), laps(subtitleLap))
    }

    var body: some View {
        let distances = self.distances
        let moves = max(distances.title, distances.subtitle) > 0

        // Paced by the display rather than a fixed rate: on a 120 Hz screen a
        // 60 fps marquee visibly judders.
        TimelineView(.animation(paused: !moves)) { timeline in
            let elapsed = cycleTime(at: timeline.date, distances: distances)
            VStack(alignment: .leading, spacing: 2) {
                row(title, distance: distances.title, elapsed: elapsed, width: $titleWidth)
                row(subtitle, distance: distances.subtitle, elapsed: elapsed, width: $subtitleWidth)
            }
        }
        .onChange(of: title.text) { _, _ in cycleStart = Date() }
        .onChange(of: subtitle.text) { _, _ in cycleStart = Date() }
    }

    /// Time into the current cycle's movement; negative while resting.
    private func cycleTime(at date: Date, distances: (title: CGFloat, subtitle: CGFloat)) -> TimeInterval {
        let moving = max(Self.duration(of: distances.title), Self.duration(of: distances.subtitle))
        guard moving > 0 else { return -1 }
        let cycle = Self.rest + moving
        let elapsed = date.timeIntervalSince(cycleStart).truncatingRemainder(dividingBy: cycle)
        return elapsed - Self.rest
    }

    /// How long a line takes to travel `distance`, easing in and out.
    private static func duration(of distance: CGFloat) -> TimeInterval {
        guard distance > 0 else { return 0 }
        let rampDistance = speed * CGFloat(ramp) / 2
        if distance >= rampDistance * 2 {
            return TimeInterval((distance - rampDistance * 2) / speed) + ramp * 2
        }
        // Too short to reach cruising speed: accelerate and brake halfway.
        let acceleration = speed / CGFloat(ramp)
        return 2 * TimeInterval(sqrt(distance / acceleration))
    }

    /// Distance covered and the speed as a fraction of cruising, `time` into
    /// a movement of `distance`.
    private static func motion(distance: CGFloat, at time: TimeInterval) -> (travelled: CGFloat, pace: CGFloat) {
        let total = duration(of: distance)
        guard distance > 0, time > 0 else { return (0, 0) }
        guard time < total else { return (distance, 0) }

        let acceleration = speed / CGFloat(ramp)
        let peakTime = min(ramp, total / 2)
        let peakSpeed = acceleration * CGFloat(peakTime)
        let rampDistance = peakSpeed * CGFloat(peakTime) / 2

        if time < peakTime {
            let t = CGFloat(time)
            return (acceleration * t * t / 2, acceleration * t / speed)
        }
        if time < total - peakTime {
            return (rampDistance + peakSpeed * CGFloat(time - peakTime), peakSpeed / speed)
        }
        let remaining = CGFloat(total - time)
        return (distance - acceleration * remaining * remaining / 2, acceleration * remaining / speed)
    }

    private func row(_ line: Line, distance: CGFloat, elapsed: TimeInterval, width: Binding<CGFloat>) -> some View {
        let motion = Self.motion(distance: distance, at: elapsed)
        let lapLength = lap(width.wrappedValue)
        // Where in its lap the line is; whole laps look the same as none.
        let offset = lapLength > 0 ? motion.travelled.truncatingRemainder(dividingBy: lapLength) : 0
        let rightFade = min(1, max(0, motion.pace))

        return HStack(spacing: Self.gap) {
            label(line)
                .background {
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { width.wrappedValue = proxy.size.width }
                            .onChange(of: proxy.size.width) { _, newWidth in width.wrappedValue = newWidth }
                    }
                }
            if lapLength > 0 {
                label(line)
            }
        }
        .fixedSize()
        // Drawn once and moved as a picture: text redrawn at a new fractional
        // position every frame shimmers as its glyphs snap to the pixel grid.
        .drawingGroup()
        .subpixelOffset(x: leadingInset - offset)
        .frame(width: rowWidth, alignment: .leading)
        .clipped()
        .mask {
            // Left: a line scrolling towards the artwork fades out across the
            // gap in front of it, and is gone by the artwork's edge. The fade
            // ends just short of where the text rests, so a line at rest is
            // never touched. Right: the edge fade while the line moves.
            let width = max(rowWidth, 1)
            let fadeEnd = max(0, leadingInset - 2) / width
            let fadeStart = max(0, leadingInset - Self.leadingFade) / width
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .clear, location: fadeStart),
                    .init(color: .black, location: fadeEnd),
                    .init(color: .black, location: max(fadeEnd, 1 - Self.edgeFade / width)),
                    .init(color: .black.opacity(1 - rightFade), location: 1)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
    }

    private func label(_ line: Line) -> some View {
        HStack(spacing: 6) {
            Text(line.text)
                .font(line.font)
                .foregroundStyle(line.color)
                .lineLimit(1)
            if let badge = line.badge {
                badge
            }
        }
        .fixedSize()
    }
}
