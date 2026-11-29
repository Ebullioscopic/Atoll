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

// MARK: - Timing

/// A piece of a lyric line that lights up on its own: a word or a syllable
/// with its time span. `text` keeps any trailing space, which is also what
/// spaces it from the next piece when laid out.
struct LyricSyllable: Equatable {
    let text: String
    let start: TimeInterval
    let end: TimeInterval
    /// Whether the line may wrap after this piece.
    let breaksAfter: Bool

    var duration: TimeInterval { max(0, end - start) }
}

enum LyricSyllables {
    /// The pieces of a line, timed by the source when it can, otherwise
    /// spread over the line's window by length.
    ///
    /// The estimate is only that -- lrclib and plain LRC time lines, not
    /// words -- but it estimates in reading order, which is what a sweep needs.
    static func build(
        text: String,
        words: [LyricWord]?,
        window: (start: TimeInterval, end: TimeInterval)?,
        lineStart: TimeInterval = 0
    ) -> [LyricSyllable] {
        if let words, !words.isEmpty {
            return timed(words)
        }
        // With no window -- the last line of a stream that reports no
        // duration -- estimate from the line's own start, at an easy reading
        // pace, rather than from the top of the track, which marked the whole
        // line as long since sung the moment it came up.
        let fallback = (lineStart, lineStart + max(2, Double(text.count) * 0.25))
        return estimated(text: text, window: window ?? fallback)
    }

    private static func timed(_ words: [LyricWord]) -> [LyricSyllable] {
        var pieces: [LyricSyllable] = []
        for (position, word) in words.enumerated() {
            var text = word.text
            // A space served at the front of a word belongs to the piece
            // before it, where it separates the two.
            if text.first?.isWhitespace == true, let previous = pieces.popLast() {
                pieces.append(LyricSyllable(text: previous.text + " ", start: previous.start, end: previous.end, breaksAfter: true))
                text = String(text.drop(while: \.isWhitespace))
            }
            guard !text.isEmpty else { continue }

            let next = position + 1 < words.count ? words[position + 1].text : nil
            let endsWithSpace = text.last?.isWhitespace == true
            if endsWithSpace {
                text = String(text.reversed().drop(while: \.isWhitespace).reversed()) + " "
            }
            let breaks = endsWithSpace
                || text.last.map(isCJK) == true
                || next?.first.map(isCJK) == true
                || next?.first?.isWhitespace == true
                || next == nil
            pieces.append(LyricSyllable(text: text, start: word.start, end: max(word.end, word.start), breaksAfter: breaks))
        }
        return pieces
    }

    private static func estimated(text: String, window: (start: TimeInterval, end: TimeInterval)) -> [LyricSyllable] {
        // Words, except that CJK text -- which has no spaces -- lights and
        // wraps one character at a time.
        var tokens: [String] = []
        var current = ""
        for character in text {
            if character.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current + " ")
                    current = ""
                } else if let last = tokens.last, last.last?.isWhitespace == false {
                    // A space after a CJK character ("你 and 我") belongs to
                    // that character's token, or it would be lost.
                    tokens[tokens.count - 1] = last + " "
                }
            } else if isCJK(character) {
                if !current.isEmpty { tokens.append(current); current = "" }
                tokens.append(String(character))
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        guard !tokens.isEmpty else { return [] }

        let weights = tokens.map { Double($0.trimmingCharacters(in: .whitespaces).count) + 1 }
        let total = weights.reduce(0, +)
        let span = max(window.end - window.start, 0.001)
        var cursor = window.start
        return zip(tokens, weights).map { token, weight in
            let start = cursor
            cursor += span * weight / total
            return LyricSyllable(text: token, start: start, end: cursor, breaksAfter: true)
        }
    }

    static func isCJK(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3040...0x30FF, // Hiragana, Katakana
                 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, // CJK ideographs
                 0xAC00...0xD7AF, // Hangul syllables
                 0x3000...0x303F, 0xFF00...0xFFEF: // CJK punctuation, full-width forms
                return true
            default:
                return false
            }
        }
    }
}

// MARK: - Look

/// The numbers behind Apple Music's lyric motion, measured from a screen
/// recording of the Mac app at its lyric size and scaled with the font.
enum AppleMusicLyricMetrics {
    /// Width of the soft edge between sung and unsung, in ems. Roughly a
    /// letter and a half: a gradient, not a line.
    static let featherEm: CGFloat = 0.9
    /// How far a word rises as it is sung, in ems.
    static let liftEm: CGFloat = 0.06
    /// Blur on a word at the fastest point of its rise, in points.
    static let liftBlur: CGFloat = 0.4
    /// A syllable held at least this long is drawn letter by letter, each
    /// letter swelling and glowing in turn.
    static let emphasisMinimumDuration: TimeInterval = 1.0
    /// Longer pieces are not emphasised: the wave reads as noise across a
    /// long word.
    static let emphasisMaximumLetters = 7
    /// Extra size and rise a letter reaches at the top of its swell.
    static let emphasisScale: CGFloat = 0.12
    static let emphasisLiftEm: CGFloat = 0.06
    /// Glow around an emphasised syllable, as a fraction of the font size.
    static let glowRadiusEm: CGFloat = 0.35
    static let glowOpacity: Double = 0.8
}

// MARK: - Line

/// One lyric line drawn the way Apple Music draws it.
struct AppleMusicLyricLine: View {
    let syllables: [LyricSyllable]
    /// Whether the syllables were timed by the source rather than estimated.
    /// Only real timing drives the letter-by-letter emphasis.
    let hasWordTiming: Bool
    let fontSize: CGFloat
    let weight: Font.Weight
    /// Playback position, while this is the current line; nil otherwise.
    let time: TimeInterval?
    let sung: Color
    let unsung: Color
    let idle: Color
    let lineSpacing: CGFloat
    /// Draw each piece once and move it as a picture. Text redrawn at a new
    /// fractional position every frame -- the lift, the swell -- shimmers as
    /// its glyphs snap to the pixel grid; a picture glides. Only worth it
    /// for lines near the current one, which are the only ones that move.
    var rasterizes: Bool = false

    private var isCurrent: Bool { time != nil }

    var body: some View {
        LyricFlowLayout(lineSpacing: lineSpacing) {
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    ForEach(Array(group.enumerated()), id: \.offset) { _, syllable in
                        LyricSyllableView(
                            syllable: syllable,
                            emphasizes: emphasizes(syllable),
                            fontSize: fontSize,
                            weight: weight,
                            time: time,
                            sung: sung,
                            unsung: unsung,
                            idle: idle,
                            rasterizes: rasterizes
                        )
                    }
                }
            }
        }
        // Leaving, the whole line fades from white to grey at once and its
        // words settle back down together. Arriving is immediate: the first
        // word's fill should not also fade in.
        .animation(isCurrent ? nil : .easeInOut(duration: 0.5), value: isCurrent)
    }

    /// Pieces that must stay together on one row: the syllables of one word.
    private var groups: [[LyricSyllable]] {
        var groups: [[LyricSyllable]] = []
        var current: [LyricSyllable] = []
        for syllable in syllables {
            current.append(syllable)
            if syllable.breaksAfter {
                groups.append(current)
                current = []
            }
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    private func emphasizes(_ syllable: LyricSyllable) -> Bool {
        guard hasWordTiming, syllable.duration >= AppleMusicLyricMetrics.emphasisMinimumDuration else { return false }
        let letters = syllable.text.trimmingCharacters(in: .whitespaces).count
        return (1...AppleMusicLyricMetrics.emphasisMaximumLetters).contains(letters)
    }
}

// MARK: - Syllable

private struct LyricSyllableView: View {
    let syllable: LyricSyllable
    let emphasizes: Bool
    let fontSize: CGFloat
    let weight: Font.Weight
    let time: TimeInterval?
    let sung: Color
    let unsung: Color
    let idle: Color
    let rasterizes: Bool

    private var isCurrent: Bool { time != nil }

    /// 0 before the syllable, 1 once it has been sung. Off the current line
    /// it reads as fully sung: the white layer is hidden by its opacity
    /// there, and leaving it filled is what lets a finished line fade out
    /// whole instead of having its fill run back.
    private var progress: Double {
        guard let time else { return 1 }
        guard syllable.duration > 0 else { return time >= syllable.start ? 1 : 0 }
        return min(max((time - syllable.start) / syllable.duration, 0), 1)
    }

    var body: some View {
        let progress = self.progress
        let glow = isCurrent ? peakSwell : 0

        ZStack(alignment: .topLeading) {
            glyphs(color: isCurrent ? unsung : idle)

            glowing(
                glyphs(color: sung)
                    .mask {
                        GeometryReader { proxy in
                            fill(width: proxy.size.width, progress: progress)
                        }
                        // The fill follows playback directly and is never
                        // animated: when the line changes, only the fade runs.
                        .transaction { $0.animation = nil }
                    },
                amount: glow
            )
            .opacity(isCurrent ? 1 : 0)
        }
        // A touch of blur while the word is rising, gone once it has
        // settled, so a rise of a couple of pixels reads as movement rather
        // than as the word stepping up.
        .blur(radius: isCurrent ? liftBlur(progress) : 0)
        .subpixelOffset(y: isCurrent ? -lift(progress) : 0)
    }

    /// Strongest where the rise is fastest, halfway through the syllable.
    private func liftBlur(_ progress: Double) -> CGFloat {
        guard progress > 0, progress < 1 else { return 0 }
        return AppleMusicLyricMetrics.liftBlur * CGFloat(sin(.pi * progress))
    }

    /// Only an emphasised syllable carries a shadow, and it carries one for
    /// as long as it exists. A shadow that came and went with the glow
    /// changed how the line was composited each time, and the words around
    /// it were redrawn a fraction of a pixel over -- the jitter in the
    /// unsung words.
    @ViewBuilder
    private func glowing<Content: View>(_ content: Content, amount: CGFloat) -> some View {
        if emphasizes {
            content.shadow(
                color: sung.opacity(max(0.001, AppleMusicLyricMetrics.glowOpacity * amount)),
                radius: fontSize * AppleMusicLyricMetrics.glowRadiusEm
            )
        } else {
            content
        }
    }

    /// The sung colour up to the edge, clear after it, with a soft edge
    /// `featherEm` wide that travels from just before the syllable to just
    /// past it -- so the syllable starts fully unsung and ends fully sung.
    private func fill(width: CGFloat, progress: Double) -> some View {
        let feather = fontSize * AppleMusicLyricMetrics.featherEm
        let safeWidth = max(width, 1)
        let center = -feather / 2 + CGFloat(progress) * (safeWidth + feather)
        return LinearGradient(
            colors: [.black, .clear],
            startPoint: UnitPoint(x: (center - feather / 2) / safeWidth, y: 0.5),
            endPoint: UnitPoint(x: (center + feather / 2) / safeWidth, y: 0.5)
        )
    }

    /// Rises with the fill, easing in and out, and stays up once sung.
    private func lift(_ progress: Double) -> CGFloat {
        let eased = progress * progress * (3 - 2 * progress)
        return fontSize * AppleMusicLyricMetrics.liftEm * CGFloat(eased)
    }

    @ViewBuilder
    private func glyphs(color: Color) -> some View {
        if emphasizes {
            let letters = Array(syllable.text)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                ForEach(Array(letters.enumerated()), id: \.offset) { index, letter in
                    let swell = isCurrent ? swell(ofLetter: index, of: letters.count) : 0
                    rasterized(
                        Text(String(letter))
                            .font(.system(size: fontSize, weight: weight))
                            .foregroundStyle(color)
                    )
                    .scaleEffect(1 + AppleMusicLyricMetrics.emphasisScale * swell, anchor: .bottom)
                    .subpixelOffset(y: -fontSize * AppleMusicLyricMetrics.emphasisLiftEm * swell)
                }
            }
        } else {
            rasterized(
                Text(syllable.text)
                    .font(.system(size: fontSize, weight: weight))
                    .foregroundStyle(color)
            )
        }
    }

    @ViewBuilder
    private func rasterized<Content: View>(_ content: Content) -> some View {
        if rasterizes {
            content.drawingGroup()
        } else {
            content
        }
    }

    /// How swollen a letter is, 0...1. Each letter swells and settles over
    /// most of the syllable, starting a little after the one before it, so
    /// the swell rolls through the word as it is held -- and has settled by
    /// the time the next word starts, as in Apple Music.
    private func swell(ofLetter index: Int, of count: Int) -> CGFloat {
        guard let time, count > 0, syllable.duration > 0 else { return 0 }
        let stagger = syllable.duration * 0.4 * Double(index) / Double(count)
        let span = syllable.duration * 0.62
        let local = (time - syllable.start - stagger) / span
        guard local > 0, local < 1 else { return 0 }
        return CGFloat(sin(.pi * local))
    }

    /// The glow follows the strongest swell in the syllable.
    private var peakSwell: CGFloat {
        guard emphasizes else { return 0 }
        let count = syllable.text.count
        return (0..<count).map { swell(ofLetter: $0, of: count) }.max() ?? 0
    }
}

// MARK: - Sub-pixel motion

/// Moves a view by a fraction of a pixel.
///
/// `.offset` moves the view's frame, and frames are rounded to the pixel
/// grid, so a line drifting up 30 points over half a second climbed in
/// one-pixel steps. This applies the move as a render transform instead,
/// which the compositor draws at fractional positions -- and, being
/// animatable, follows the spring frame by frame.
struct SubpixelOffset: GeometryEffect {
    var x: CGFloat = 0
    var y: CGFloat = 0

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(x, y) }
        set { x = newValue.first; y = newValue.second }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: x, y: y))
    }
}

extension View {
    func subpixelOffset(x: CGFloat = 0, y: CGFloat = 0) -> some View {
        modifier(SubpixelOffset(x: x, y: y))
    }
}

// MARK: - Layout

/// Wraps its subviews the way text wraps. Spacing between pieces comes from
/// the pieces themselves (a word keeps its trailing space), so CJK text,
/// which has none, packs tight.
private struct LyricFlowLayout: Layout {
    let lineSpacing: CGFloat

    private func wrapWidth(_ proposal: ProposedViewSize) -> CGFloat {
        proposal.replacingUnspecifiedDimensions(
            by: CGSize(width: CGFloat.greatestFiniteMagnitude, height: 0)
        ).width
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = wrapWidth(proposal)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                widest = max(widest, x)
                y += rowHeight + lineSpacing
                x = 0
                rowHeight = 0
            }
            x += size.width
            rowHeight = max(rowHeight, size.height)
        }
        widest = max(widest, x)
        return CGSize(width: min(widest, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = min(wrapWidth(proposal), bounds.width)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                y += rowHeight + lineSpacing
                x = 0
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: bounds.minX + x, y: bounds.minY + y),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            x += size.width
            rowHeight = max(rowHeight, size.height)
        }
    }
}
