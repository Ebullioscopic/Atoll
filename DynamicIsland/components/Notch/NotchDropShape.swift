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

/// A notch-shaped panel hanging from the top edge that can grow like a drop
/// of liquid. At `progress == 1` the outline is exactly `NotchShape` (concave
/// top ears, straight sides, small bottom corners). Lower values give a
/// narrow neck under the top edge with a rounder, wider body below it, so a
/// single spring on `progress` reads as a drop stretching out and settling.
struct NotchDropShape: Shape {
    /// The physical notch's bottom corners are roughly 8–10 pt. This value
    /// drives the same quadratic corner `NotchShape` uses, which renders at
    /// about 8.5 pt of circular radius.
    static let notchBottomCornerRadius: CGFloat = 10

    var progress: CGFloat
    var topCornerRadius: CGFloat = cornerRadiusInsets.closed.top
    var bottomCornerRadius: CGFloat = NotchDropShape.notchBottomCornerRadius

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    struct Profile: Equatable {
        let height: CGFloat
        let earRadius: CGFloat
        let neckHalfWidth: CGFloat
        let bodyHalfWidth: CGFloat
        /// Horizontal and vertical reach of the bottom corners. While the
        /// drop is forming they are wide and deep so the body reads as round.
        let bottomRadiusX: CGFloat
        let bottomRadiusY: CGFloat
    }

    static func profile(
        progress: CGFloat,
        size: CGSize,
        topCornerRadius: CGFloat,
        bottomCornerRadius: CGFloat
    ) -> Profile {
        let raw = progress.isFinite ? progress : 0
        let fill = min(max(raw, 0), 1)
        let fullHalfWidth = max(0, size.width / 2 - topCornerRadius)

        // Length leads, then the round drop spreads into the panel and the
        // neck under the top edge widens last.
        let length = 1 - pow(1 - min(fill / 0.7, 1), 2)
        let height = size.height * length
        let spread = smoothstep(0.25, 0.95, fill)
        let settle = smoothstep(0.55, 1, fill)

        let dropHalfWidth = min(height * 0.6, fullHalfWidth)
        // A small spring overshoot swells the body slightly into the ear
        // margin instead of being clipped at the bottom of the window.
        let overshoot = max(0, raw - 1) * fullHalfWidth * 0.5
        let bodyHalfWidth = min(
            lerp(dropHalfWidth, fullHalfWidth, spread) + overshoot,
            fullHalfWidth + topCornerRadius * 0.6
        )
        let neckHalfWidth = min(
            lerp(bodyHalfWidth * 0.5, fullHalfWidth, settle),
            bodyHalfWidth
        )
        let earRadius = min(topCornerRadius, height * 0.3)
        let bottomRadiusX = max(0, min(
            lerp(bodyHalfWidth * 0.9, bottomCornerRadius, settle),
            bodyHalfWidth
        ))
        let bottomRadiusY = max(0, min(
            lerp((height - earRadius) * 0.7, bottomCornerRadius, settle),
            height - earRadius
        ))

        return Profile(
            height: height,
            earRadius: earRadius,
            neckHalfWidth: neckHalfWidth,
            bodyHalfWidth: bodyHalfWidth,
            bottomRadiusX: bottomRadiusX,
            bottomRadiusY: bottomRadiusY
        )
    }

    func path(in rect: CGRect) -> Path {
        let profile = Self.profile(
            progress: progress,
            size: rect.size,
            topCornerRadius: topCornerRadius,
            bottomCornerRadius: bottomCornerRadius
        )
        guard profile.height > 0.5, profile.bodyHalfWidth > 0 else { return Path() }

        let midX = rect.midX
        let top = rect.minY
        let bottom = top + profile.height
        let ear = topCornerRadius
        let neck = profile.neckHalfWidth
        let body = profile.bodyHalfWidth
        let radiusX = profile.bottomRadiusX
        let sideTop = top + profile.earRadius
        let sideBottom = bottom - profile.bottomRadiusY
        let sideSpan = sideBottom - sideTop

        var path = Path()
        path.move(to: CGPoint(x: midX - neck - ear, y: top))
        path.addQuadCurve(
            to: CGPoint(x: midX - neck, y: sideTop),
            control: CGPoint(x: midX - neck, y: top)
        )
        path.addCurve(
            to: CGPoint(x: midX - body, y: sideBottom),
            control1: CGPoint(x: midX - neck, y: sideTop + sideSpan * 0.5),
            control2: CGPoint(x: midX - body, y: sideTop + sideSpan * 0.25)
        )
        path.addQuadCurve(
            to: CGPoint(x: midX - body + radiusX, y: bottom),
            control: CGPoint(x: midX - body, y: bottom)
        )
        path.addLine(to: CGPoint(x: midX + body - radiusX, y: bottom))
        path.addQuadCurve(
            to: CGPoint(x: midX + body, y: sideBottom),
            control: CGPoint(x: midX + body, y: bottom)
        )
        path.addCurve(
            to: CGPoint(x: midX + neck, y: sideTop),
            control1: CGPoint(x: midX + body, y: sideTop + sideSpan * 0.25),
            control2: CGPoint(x: midX + neck, y: sideTop + sideSpan * 0.5)
        )
        path.addQuadCurve(
            to: CGPoint(x: midX + neck + ear, y: top),
            control: CGPoint(x: midX + neck, y: top)
        )
        path.closeSubpath()
        return path
    }

    private static func lerp(_ from: CGFloat, _ to: CGFloat, _ t: CGFloat) -> CGFloat {
        from + (to - from) * t
    }

    private static func smoothstep(_ edge0: CGFloat, _ edge1: CGFloat, _ x: CGFloat) -> CGFloat {
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }
}

/// Paints a black `NotchDropShape` behind the content and reveals the content
/// as the drop fills. Only `progress` animates, so one spring drives the whole
/// effect and a reversed spring retracts it from wherever it currently is.
struct NotchDropReveal: ViewModifier, Animatable {
    var progress: CGFloat
    var topCornerRadius: CGFloat = cornerRadiusInsets.closed.top
    var bottomCornerRadius: CGFloat = NotchDropShape.notchBottomCornerRadius

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let shape = NotchDropShape(
            progress: progress,
            topCornerRadius: topCornerRadius,
            bottomCornerRadius: bottomCornerRadius
        )
        let fill = min(max(progress, 0), 1)
        let contentOpacity = min(max((fill - 0.5) / 0.45, 0), 1)

        content
            .opacity(contentOpacity)
            .offset(y: -(1 - fill) * 10)
            .background(shape.fill(Color.black))
            .clipShape(shape)
    }
}
