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

/// The title and the artist line of the compact player, scrolled together.
///
/// When a line does not fit, the longer of the two scrolls once, with no
/// copy behind it, until its end is in view; the shorter one, if it does not
/// fit either, goes round once -- moving left until a copy of itself,
/// following a gap behind, has taken its place. They start together and
/// move at one speed, easing in and out; the one that finishes first waits
/// for the other. The longer line holds at its end, then fades back to its
/// start, and both rest before going again. The same holds whichever of the
/// two is the longer.
///
/// Beside the artwork, both lines scroll back towards it and fade out across
/// the gap in front of it (sliding under it, where they run that far);
/// without one, the left edge fades while a line is moved off its start. The
/// right edge fades whenever a line is too long for the row, at rest as well
/// as moving, so its end is never cut off square.
///
/// The row is as wide as the whole header, artwork included; the text rests
/// `leadingInset` in from its left edge, beside the artwork.
struct CompactTrackMarquee: View, Animatable {
    struct Line {
        let text: String
        let fontSize: CGFloat
        let weight: Font.Weight
        let color: Color
        var badge: AnyView? = nil
    }

    let title: Line
    let subtitle: Line
    var rowWidth: CGFloat
    var leadingInset: CGFloat
    var lineSpacing: CGFloat = 2
    /// Width of the leading fade: in front of the resting text beside the
    /// artwork, or at the row's own edge without it.
    var leadingFade: CGFloat = CompactTrackMarquee.defaultLeadingFade

    /// The row's width and where its text rests animate, so the marquee can
    /// grow into or out of running under the artwork as the layout changes.
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(rowWidth, leadingInset) }
        set {
            rowWidth = newValue.first
            leadingInset = newValue.second
        }
    }

    /// Cruising speed, in points per second.
    private static let speed: CGFloat = 30
    /// Time taken to reach cruising speed, and to come back to rest.
    private static let ramp: TimeInterval = 0.8
    /// Rest between cycles, with every line at its start.
    private static let rest: TimeInterval = 2.5
    /// How long the longer line holds at its end before going back.
    private static let endHold: TimeInterval = 1.5
    /// How long the longer line takes to fade out at its end, and again to
    /// fade in at its start.
    private static let returnFade: TimeInterval = 0.25
    /// Space between a line and the copy that follows it round.
    private static let gap: CGFloat = 40
    private static let edgeFade: CGFloat = 16
    /// Default width of the fade in front of the resting text.
    static let defaultLeadingFade: CGFloat = 14
    /// Travel over which a moving line's leading edge fade comes fully in;
    /// shared with the classic lyric line (`FadingLyricLine`).
    static let fadeInTravel: CGFloat = 4

    @State private var titleWidth: CGFloat = 0
    @State private var subtitleWidth: CGFloat = 0
    @State private var cycleStart = Date()

    private var visibleWidth: CGFloat { max(0, rowWidth - leadingInset) }

    /// How a line moves in a cycle.
    private struct Travel {
        /// How far it goes; 0 for a line that fits.
        var distance: CGFloat = 0
        /// Whether it goes round with a copy behind it (and so ends where it
        /// started), rather than scrolling once to its end.
        var loops = false
    }

    /// The longer line that does not fit scrolls once to its end; the other,
    /// if it does not fit either, goes round once.
    private var travels: (title: Travel, subtitle: Travel) {
        let titleIsLonger = titleWidth >= subtitleWidth
        func travel(_ width: CGFloat, isLonger: Bool) -> Travel {
            guard width > visibleWidth else { return Travel() }
            return isLonger
                // Past the right edge's fade, so its end reads clearly.
                ? Travel(distance: width - visibleWidth + Self.edgeFade, loops: false)
                : Travel(distance: width + Self.gap, loops: true)
        }
        return (travel(titleWidth, isLonger: titleIsLonger), travel(subtitleWidth, isLonger: !titleIsLonger))
    }

    /// Where a cycle has got to.
    private struct Moment {
        /// Time into the movement; negative while resting at the start.
        var time: TimeInterval
        /// 0...1 while the longer line goes back to its start: fading out at
        /// its end for the first half, in at its start for the second.
        var returning: Double?
    }

    var body: some View {
        let travels = self.travels
        let moving = max(Self.duration(of: travels.title.distance), Self.duration(of: travels.subtitle.distance))

        // Paced by the display rather than a fixed rate: on a 120 Hz screen a
        // 60 fps marquee visibly judders.
        TimelineView(.animation(paused: moving == 0)) { timeline in
            let moment = moment(at: timeline.date, moving: moving)
            VStack(alignment: .leading, spacing: lineSpacing) {
                row(title, travel: travels.title, at: moment, width: $titleWidth)
                row(subtitle, travel: travels.subtitle, at: moment, width: $subtitleWidth)
            }
        }
        .onChange(of: title.text) { _, _ in cycleStart = Date() }
        .onChange(of: subtitle.text) { _, _ in cycleStart = Date() }
    }

    /// A cycle: rest at the start, move, hold at the end, go back.
    private func moment(at date: Date, moving: TimeInterval) -> Moment {
        guard moving > 0 else { return Moment(time: -1) }
        let returnStart = Self.rest + moving + Self.endHold
        let cycle = returnStart + Self.returnFade * 2
        let elapsed = date.timeIntervalSince(cycleStart).truncatingRemainder(dividingBy: cycle)
        guard elapsed >= returnStart else { return Moment(time: elapsed - Self.rest) }
        return Moment(time: moving, returning: (elapsed - returnStart) / (Self.returnFade * 2))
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

    private func row(_ line: Line, travel: Travel, at moment: Moment, width: Binding<CGFloat>) -> some View {
        let motion = Self.motion(distance: travel.distance, at: moment.time)
        let overflows = travel.distance > 0
        let offset: CGFloat
        let opacity: Double
        // How far the line is from where it rests, for the near edge's fade.
        let fromRest: CGFloat
        if travel.loops {
            // Where in its lap the line is; a whole lap looks the same as none.
            offset = motion.travelled.truncatingRemainder(dividingBy: travel.distance)
            opacity = 1
            fromRest = min(motion.travelled, travel.distance - motion.travelled)
        } else if let returning = moment.returning, overflows {
            // Fading out at its end, then in again at its start.
            offset = returning < 0.5 ? travel.distance : 0
            opacity = abs(1 - returning * 2)
            fromRest = offset
        } else {
            offset = motion.travelled
            opacity = 1
            fromRest = offset
        }
        // The far edge fades whenever the line runs past it -- resting too,
        // when its end is cut there. The near edge fades as the line moves
        // off it: by how far it has gone rather than how fast, so the fade
        // is fully in within the first few points, before anything reaches
        // the edge to be cut, and clears over the last few as it settles.
        let leftFade = overflows ? min(1, max(0, fromRest / Self.fadeInTravel)) : 0

        return HStack(spacing: Self.gap) {
            label(line)
                .background {
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { width.wrappedValue = proxy.size.width }
                            .onChange(of: proxy.size.width) { _, newWidth in width.wrappedValue = newWidth }
                    }
                }
            if travel.loops {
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
        .mask { edgeMask(overflows: overflows, leftFade: leftFade) }
        .opacity(opacity)
    }

    private func edgeMask(overflows: Bool, leftFade: CGFloat) -> LinearGradient {
        let width = max(rowWidth, 1)
        let leading: [Gradient.Stop]
        let leadingEnd: CGFloat
        if leadingInset > 0 {
            // Beside the artwork: a line scrolling towards it fades out
            // across the gap in front of it, and is gone by the artwork's
            // edge. The fade ends just short of where the text rests, so
            // a line at rest is never touched.
            let fadeStart = max(0, leadingInset - leadingFade) / width
            leadingEnd = max(0, leadingInset - 2) / width
            leading = [
                .init(color: .clear, location: 0),
                .init(color: .clear, location: fadeStart),
                .init(color: .black, location: leadingEnd)
            ]
        } else {
            // At the row's own edge: an edge fade while the line moves.
            leadingEnd = leadingFade / width
            leading = [
                .init(color: .black.opacity(1 - leftFade), location: 0),
                .init(color: .black, location: leadingEnd)
            ]
        }
        return LinearGradient(
            stops: leading + [
                .init(color: .black, location: max(leadingEnd, 1 - Self.edgeFade / width)),
                .init(color: .black.opacity(overflows ? 0 : 1), location: 1)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private func label(_ line: Line) -> some View {
        HStack(spacing: 6) {
            Text(line.text)
                .modifier(AnimatableSystemFont(size: line.fontSize, weight: line.weight))
                .foregroundStyle(line.color)
                .lineLimit(1)
            if let badge = line.badge {
                badge
            }
        }
        .fixedSize()
    }
}
