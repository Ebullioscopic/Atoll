/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import CoreText
import Defaults
import os
import SwiftUI

/// The highlight that travels across a lyric line as it is sung.
enum LyricSweep {
    /// Half-width of the soft edge between sung and unsung, as a fraction of the
    /// line. A hard boundary reads as a wipe rather than as singing.
    private static let feather = 0.06

    static func gradient(progress: Double, sung: Color, unsung: Color) -> LinearGradient {
        let clamped = min(max(progress, 0), 1)
        return LinearGradient(
            stops: [
                .init(color: sung, location: 0),
                .init(color: sung, location: max(0, clamped - feather)),
                .init(color: unsung, location: min(1, clamped + feather)),
                .init(color: unsung, location: 1)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}

private struct LyricSweepModifier: ViewModifier {
    let progress: Double
    let isCurrent: Bool
    let sung: Color
    let unsung: Color
    let idle: Color

    func body(content: Content) -> some View {
        if isCurrent {
            // Overlaid and masked rather than handed to foregroundStyle: a gradient
            // used as a foreground style is resolved against each leaf view's own
            // bounds, so a line built from several glyphs gets the whole gradient
            // repeated inside every one of them and none of them appear to sweep.
            content
                .hidden()
                .overlay { LyricSweep.gradient(progress: progress, sung: sung, unsung: unsung) }
                .mask { content }
        } else {
            content.foregroundStyle(idle)
        }
    }
}

extension View {
    /// Paints this view with the sweep when it is the current line, or dims it.
    func lyricSweep(
        progress: Double,
        isCurrent: Bool,
        sung: Color = .white,
        unsung: Color,
        idle: Color
    ) -> some View {
        modifier(
            LyricSweepModifier(
                progress: progress,
                isCurrent: isCurrent,
                sung: sung,
                unsung: unsung,
                idle: idle
            )
        )
    }
}

/// One piece of a swept line -- a word, or a single syllable in scripts that
/// set no spaces -- and the stretch of the line's progress it is sung over.
///
/// Progress here is the line's own 0...1, as `currentLyricSweepProgress`
/// reports it. A piece is lit from left to right by `segments`: runs of its
/// characters, each with its own start and end, so a word sung as several
/// timed syllables lights each syllable on time.
struct LyricSweepPiece: Equatable {
    struct Segment: Equatable {
        let characters: Int
        let start: Double
        let end: Double
    }

    let text: String
    let segments: [Segment]
    /// Whether a space separates this piece from the next one. Never set on
    /// the last piece of a line.
    let spaceAfter: Bool
    let characterCount: Int

    init(text: String, segments: [Segment], spaceAfter: Bool) {
        self.text = text
        self.segments = segments
        self.spaceAfter = spaceAfter
        characterCount = segments.reduce(0) { $0 + $1.characters }
    }

    var start: Double { segments.first?.start ?? 0 }
    var end: Double { segments.last?.end ?? 0 }

    /// How much of this piece is lit, 0...1, when the line is at `lineProgress`.
    /// Between two timed words nothing moves, so a held gap holds.
    func progress(at lineProgress: Double) -> Double {
        guard characterCount > 0 else { return lineProgress >= end ? 1 : 0 }
        var lit = 0.0
        for segment in segments {
            if lineProgress >= segment.end {
                lit += Double(segment.characters)
                continue
            }
            if lineProgress > segment.start {
                lit += Double(segment.characters) * (lineProgress - segment.start) / (segment.end - segment.start)
            }
            break
        }
        return min(max(lit / Double(characterCount), 0), 1)
    }
}

/// Splits a lyric line into the pieces the sweep lights one after another.
enum LyricSweepPieces {
    /// The line's real word timing when it has some, the length-based
    /// estimate otherwise.
    static func pieces(
        text: String,
        words: [LyricWord]?,
        window: (start: TimeInterval, end: TimeInterval)?
    ) -> [LyricSweepPiece] {
        timed(words: words, window: window) ?? estimated(text: text)
    }

    /// The timed pieces for line `index` of `lines`, or nil when that line has
    /// no word timing -- or, given `text`, when the line on screen is not that
    /// line's text, so timings are never laid over other words.
    static func timed(
        lineAt index: Int,
        in lines: [LyricLine],
        duration: TimeInterval,
        showing text: String? = nil
    ) -> [LyricSweepPiece]? {
        guard lines.indices.contains(index) else { return nil }
        let line = lines[index]
        if let text,
           text.trimmingCharacters(in: .whitespacesAndNewlines) != line.text.trimmingCharacters(in: .whitespacesAndNewlines) {
            return nil
        }
        return timed(words: line.words, window: MusicManager.lyricWindow(at: index, in: lines, duration: duration))
    }

    /// Pieces from real word timestamps, as fractions of `window` -- the same
    /// window the sweep's progress is measured against. Nil without words.
    ///
    /// Word texts arrive as served: "Fly ", "me ", "to" for spaced scripts,
    /// "我", "爱", "你" for unspaced ones, and sometimes several words in one
    /// timed run (enhanced LRC's text before its first tag). So the pieces are
    /// cut from the characters, not from the words:
    /// - whitespace ends a piece and puts a space after it, however many
    ///   spaces the source had and whichever word carried them;
    /// - two timed words with no space between them stay one piece in spaced
    ///   scripts ("beau" "ti" "ful " is one word);
    /// - every CJK character starts a piece of its own, with no space before
    ///   it, whether or not it starts a timed word -- a long untagged kana
    ///   run or a several-character yrc word can then still wrap, and sweeps
    ///   character by character on its share of the word's time;
    /// - so does a switch from CJK back to a spaced script ("日本語word" is
    ///   "日", "本", "語", "word");
    /// - punctuation never starts a piece: it stays on whatever it follows;
    /// - each word's time is shared out over its own non-space characters,
    ///   which splits a multi-word run in proportion to its words.
    static func timed(
        words: [LyricWord]?,
        window: (start: TimeInterval, end: TimeInterval)?
    ) -> [LyricSweepPiece]? {
        guard let words, !words.isEmpty, let window, window.end > window.start else { return nil }
        let length = window.end - window.start
        func fraction(_ time: TimeInterval) -> Double {
            min(max((time - window.start) / length, 0), 1)
        }

        var pieces: [LyricSweepPiece] = []
        var text = ""
        var segments: [(word: Int, characters: Int, start: Double, end: Double)] = []
        // The last character that is not punctuation. Punctuation attaches to
        // what it follows and must not hide it: in "你,hello" the switch from
        // CJK to Latin is still a boundary after the comma.
        var previous: Character?

        func finishPiece(spaceAfter: Bool) {
            guard !text.isEmpty else { return }
            pieces.append(LyricSweepPiece(
                text: text,
                segments: segments.map { .init(characters: $0.characters, start: $0.start, end: $0.end) },
                spaceAfter: spaceAfter
            ))
            text = ""
            segments = []
        }

        // Monotonic: a word never starts before the one ahead of it ended,
        // so a sloppy source cannot light a later word first.
        var cursor = 0.0
        for (index, word) in words.enumerated() {
            let start = max(fraction(word.start), cursor)
            let end = max(fraction(word.end), start)
            cursor = end
            let sung = word.text.reduce(0) { $0 + ($1.isWhitespace ? 0 : 1) }
            var position = 0

            for character in word.text {
                if character.isWhitespace {
                    finishPiece(spaceAfter: true)
                    previous = nil
                    continue
                }
                if let previous, startsNewPiece(after: previous, at: character) {
                    finishPiece(spaceAfter: false)
                }

                let charStart = start + (end - start) * Double(position) / Double(sung)
                let charEnd = start + (end - start) * Double(position + 1) / Double(sung)
                position += 1
                text.append(character)
                if let last = segments.last, last.word == index {
                    segments[segments.count - 1] = (index, last.characters + 1, last.start, charEnd)
                } else {
                    segments.append((index, 1, charStart, charEnd))
                }
                if !character.isPunctuation {
                    previous = character
                }
            }
        }
        finishPiece(spaceAfter: false)

        guard !pieces.isEmpty else { return nil }
        // Only a space *between* pieces counts; one trailing the line does not.
        let last = pieces[pieces.count - 1]
        pieces[pieces.count - 1] = LyricSweepPiece(text: last.text, segments: last.segments, spaceAfter: false)
        return pieces
    }

    /// Pieces from each word's length, for lines timed only as a whole --
    /// lrclib is line-level. Still an estimate, just one in reading order.
    static func estimated(text: String) -> [LyricSweepPiece] {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }

        // Longer words take longer to sing, near enough. Counting characters
        // rather than measuring pixels keeps the pace even across a wide glyph.
        let weights = words.map { Double($0.count) + 1 }
        let total = weights.reduce(0, +)

        var cursor: Double = 0
        return zip(words, weights).enumerated().map { index, pair in
            let start = cursor / total
            cursor += pair.1
            return LyricSweepPiece(
                text: pair.0,
                segments: [.init(characters: pair.0.count, start: start, end: cursor / total)],
                spaceAfter: index < words.count - 1
            )
        }
    }

    /// How far along its characters a line drawn as one `Text` should be lit,
    /// counting characters rather than measuring them. `LyricSweepTrack` is
    /// the measured version; this is its fallback for text it cannot match.
    /// Without timed words it is `lineProgress` unchanged.
    static func characterProgress(_ pieces: [LyricSweepPiece]?, at lineProgress: Double) -> Double {
        guard let pieces, !pieces.isEmpty else { return lineProgress }
        var total = 0
        var lit = 0.0
        for piece in pieces {
            let space = piece.spaceAfter ? 1 : 0
            total += piece.characterCount + space
            let local = piece.progress(at: lineProgress)
            lit += local * Double(piece.characterCount) + (local >= 1 ? Double(space) : 0)
        }
        return total > 0 ? min(max(lit / Double(total), 0), 1) : lineProgress
    }

    /// Whether `character`, following `previous` with no space between them,
    /// begins a new piece: any CJK character does, and so does the first
    /// character after a CJK one. Punctuation never does. `previous` is the
    /// last character that is not punctuation, so punctuation in between
    /// doesn't hide a switch of script.
    static func startsNewPiece(after previous: Character, at character: Character) -> Bool {
        guard !character.isPunctuation else { return false }
        return isUnspacedScript(character) || isUnspacedScript(previous)
    }

    /// Scripts written without spaces between words, where a line can break
    /// between any two syllables: CJK ideographs, kana, Hangul, and their
    /// punctuation and full-width forms.
    static func isUnspacedScript(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x1100...0x11FF,   // Hangul Jamo
                 0x2E80...0x2FDF,   // CJK radicals
                 0x3000...0x303F,   // CJK symbols and punctuation
                 0x3040...0x30FF,   // Hiragana, Katakana
                 0x3130...0x318F,   // Hangul compatibility Jamo
                 0x31F0...0x31FF,   // Katakana phonetic extensions
                 0x3400...0x4DBF,   // CJK extension A
                 0x4E00...0x9FFF,   // CJK unified ideographs
                 0xAC00...0xD7AF,   // Hangul syllables
                 0xF900...0xFAFF,   // CJK compatibility ideographs
                 0xFF00...0xFFEF,   // Half-width and full-width forms
                 0x20000...0x3FFFF: // CJK extensions B onwards
                return true
            default:
                return false
            }
        }
    }
}

/// Where the sweep's edge belongs on a timed line drawn as one `Text`.
///
/// The pinned strip and the lock screen paint a whole line with one gradient,
/// whose position is a fraction of the line's width. Counting characters puts
/// that edge in the wrong place in a proportional face -- after "iiii" it sits
/// well inside "WWWW". So the line is measured once, glyph by glyph, with the
/// font the view draws it in, and the sung characters are mapped onto those
/// measured positions.
///
/// Measured as a single row. A view that wraps the line onto two rows still
/// sweeps both rows together, as it always has; the edge then follows the
/// line's measured length across the box rather than any one row.
struct LyricSweepTrack {
    /// One non-space character's left and right edge, as fractions of the
    /// line's width.
    struct Glyph: Equatable {
        let start: Double
        let end: Double
    }

    let pieces: [LyricSweepPiece]
    let glyphs: [Glyph]

    /// Pairs timed pieces with measured glyphs; nil unless they describe the
    /// same characters, in the same order.
    init?(pieces: [LyricSweepPiece], glyphs: [Glyph]) {
        guard !pieces.isEmpty,
              pieces.reduce(0, { $0 + $1.characterCount }) == glyphs.count
        else { return nil }
        self.pieces = pieces
        self.glyphs = glyphs
    }

    /// Measures `text` as drawn in the system font at `fontSize` and `weight`.
    /// Nil when the line has no timed pieces or they are not this text's.
    init?(pieces: [LyricSweepPiece]?, text: String, fontSize: CGFloat, weight: Font.Weight) {
        guard let pieces, !pieces.isEmpty,
              pieces.map(\.text).joined() == String(text.filter { !$0.isWhitespace }),
              let glyphs = Self.glyphs(of: text, fontSize: fontSize, weight: weight)
        else { return nil }
        self.init(pieces: pieces, glyphs: glyphs)
    }

    /// The gradient position for a single-`Text` line: measured when there
    /// is a track, counted by characters when there are timed pieces that
    /// could not be measured, and plain line progress for lines without
    /// word timing.
    static func progress(_ track: LyricSweepTrack?, pieces: [LyricSweepPiece]?, at lineProgress: Double) -> Double {
        track?.edge(at: lineProgress) ?? LyricSweepPieces.characterProgress(pieces, at: lineProgress)
    }

    /// The gradient position for `lineProgress`: the measured x of the
    /// character being sung, as a fraction of the line's width.
    func edge(at lineProgress: Double) -> Double {
        var lit = 0.0
        for piece in pieces {
            let local = piece.progress(at: lineProgress)
            lit += local * Double(piece.characterCount)
            // Pieces are sung in order, so nothing after an unfinished one
            // has started.
            if local < 1 { break }
        }
        guard lit > 0 else { return 0 }
        let index = Int(lit)
        guard index < glyphs.count else { return 1 }
        let fraction = lit - Double(index)
        // Between two words the edge rests where the last one ended, not
        // past the space after it.
        if fraction == 0 { return glyphs[index - 1].end }
        let glyph = glyphs[index]
        return glyph.start + (glyph.end - glyph.start) * fraction
    }

    private static let glyphCache = OSAllocatedUnfairLock(initialState: [String: [Glyph]]())

    /// Each non-space character's span, measured once per text and face.
    static func glyphs(of text: String, fontSize: CGFloat, weight: Font.Weight) -> [Glyph]? {
        let key = "\(text)|\(fontSize)|\(weight)"
        if let cached = glyphCache.withLock({ $0[key] }) { return cached }

        let font = NSFont.systemFont(ofSize: fontSize, weight: weight.nsWeight)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        guard width > 0 else { return nil }

        var measured: [Glyph] = []
        var offset = 0
        for character in text {
            let length = character.utf16.count
            if !character.isWhitespace {
                let start = CTLineGetOffsetForStringIndex(line, offset, nil)
                let end = CTLineGetOffsetForStringIndex(line, offset + length, nil)
                measured.append(Glyph(start: min(max(start / width, 0), 1), end: min(max(end / width, 0), 1)))
            }
            offset += length
        }

        let glyphs = measured
        glyphCache.withLock { cache in
            if cache.count > 200 { cache.removeAll() }
            cache[key] = glyphs
        }
        return glyphs
    }
}

/// A lyric line drawn one piece at a time, so the highlight travels in reading
/// order instead of wiping straight across the block.
///
/// A single `Text` sweeps as one rectangle: on a line that wraps, the second
/// row lights up level with the first rather than after it, which is nothing
/// like being sung. Laying the words out individually and giving each its own
/// slice of the line's progress fixes that, and reads as word by word.
///
/// With `timedPieces` -- a line that carries its own word timing -- each
/// piece is lit when it is actually sung. Without them the slices come from
/// each word's length, which is an estimate, just one in reading order.
struct SweptLyricText: View {
    let text: String
    let fontSize: CGFloat
    let weight: Font.Weight
    let progress: Double
    let isCurrent: Bool
    let sung: Color
    let unsung: Color
    let idle: Color
    /// The accent the gradient style runs from and back into.
    var tint: Color = .white
    /// The line's own word timing, as pieces worked out once by the caller
    /// when the lyrics arrive. Nil for lines timed only as a whole.
    var timedPieces: [LyricSweepPiece]? = nil

    /// The estimated pieces and the space width for one line, worked out once.
    ///
    /// `SweptLyricText` is rebuilt on every frame of the timeline that drives
    /// the sweep, and none of this depends on `progress` -- only on the text
    /// and the face it is set in. Recomputing it per frame meant splitting the
    /// string, allocating the weights and measuring a glyph through `NSFont`
    /// sixty times a second, for every visible line.
    ///
    /// Keyed by text and face alone, which is all it depends on. Timed
    /// pieces never go in here: they come from the line itself, so a line
    /// with the same words but other timings -- or none -- can never be
    /// handed this one's.
    private struct Layout {
        let estimatedPieces: [LyricSweepPiece]
        let spaceWidth: CGFloat
    }

    private static let layoutCache = OSAllocatedUnfairLock(initialState: [String: Layout]())

    private var layout: Layout {
        let key = "\(text)|\(fontSize)|\(weight)"
        if let cached = Self.layoutCache.withLock({ $0[key] }) { return cached }

        let built = Layout(
            estimatedPieces: LyricSweepPieces.estimated(text: text),
            spaceWidth: Self.spaceWidth(fontSize: fontSize, weight: weight)
        )
        Self.layoutCache.withLock { cache in
            // A song is a few dozen lines; anything past that is old tracks,
            // and dropping the lot is cheaper than tracking which.
            if cache.count > 400 { cache.removeAll() }
            cache[key] = built
        }
        return built
    }

    @Default(.lyricHighlightStyle) private var highlightStyle

    var body: some View {
        switch highlightStyle {
        case .sweep: sweptLine
        case .gradient: gradientLine
        case .solid: solidLine
        }
    }

    /// The current line lit by one fixed gradient, which is how lyrics were
    /// marked before any of this swept: tint into white and back, painted the
    /// same way for the whole time the line is current. Nothing here follows
    /// the singing -- that is the point of choosing it.
    private var gradientLine: some View {
        Text(text)
            .font(.system(size: fontSize, weight: weight))
            .foregroundStyle(
                isCurrent
                    ? AnyShapeStyle(
                        LinearGradient(
                            colors: [tint, sung, tint.opacity(0.82)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    : AnyShapeStyle(idle)
            )
    }

    /// The current line in one flat colour. One `Text` rather than the word
    /// layout, so it wraps the way the text engine wraps and costs nothing to
    /// animate.
    private var solidLine: some View {
        Text(text)
            .font(.system(size: fontSize, weight: weight))
            .foregroundStyle(isCurrent ? sung : idle)
    }

    private var sweptLine: some View {
        let layout = self.layout
        let pieces = timedPieces ?? layout.estimatedPieces
        // A space only where the line has one: CJK syllables sit flush.
        let gaps = pieces.map { $0.spaceAfter ? layout.spaceWidth : 0 }
        return WordFlowLayout(spacings: gaps, defaultSpacing: layout.spaceWidth, lineSpacing: fontSize * 0.28) {
            ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                let wordProgress = piece.progress(at: progress)
                Text(piece.text)
                    .font(.system(size: fontSize, weight: weight))
                    .lyricSweep(
                        progress: wordProgress,
                        isCurrent: isCurrent && wordProgress > 0,
                        sung: sung,
                        unsung: unsung,
                        idle: isCurrent ? unsung : idle
                    )
            }
        }
    }

    /// The real width of a space in this face, so the words sit where the text
    /// engine would have put them.
    private static func spaceWidth(fontSize: CGFloat, weight: Font.Weight) -> CGFloat {
        let font = NSFont.systemFont(ofSize: fontSize, weight: weight.nsWeight)
        return (" " as NSString).size(withAttributes: [.font: font]).width
    }
}

private extension Font.Weight {
    var nsWeight: NSFont.Weight {
        switch self {
        case .ultraLight: return .ultraLight
        case .thin: return .thin
        case .light: return .light
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        case .black: return .black
        default: return .regular
        }
    }
}

/// Wraps its subviews the way text wraps, which is all a line of words needs.
private struct WordFlowLayout: Layout {
    /// The gap after each subview, in order: a space after a word, nothing
    /// between two CJK syllables. Subviews past the end get `defaultSpacing`.
    let spacings: [CGFloat]
    let defaultSpacing: CGFloat
    let lineSpacing: CGFloat

    private func spacing(after index: Int) -> CGFloat {
        index < spacings.count ? spacings[index] : defaultSpacing
    }

    /// The width both passes wrap at.
    ///
    /// `sizeThatFits` used to fall back to infinity when the proposal carried
    /// no width, reporting a single row, while `placeSubviews` wrapped at the
    /// bounds it was actually given. When those disagreed the layout wrapped
    /// to several rows inside a box measured for one, and the rest was
    /// clipped.
    private func wrapWidth(_ proposal: ProposedViewSize) -> CGFloat {
        proposal.replacingUnspecifiedDimensions(
            by: CGSize(width: CGFloat.greatestFiniteMagnitude, height: 0)
        ).width
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = wrapWidth(proposal)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        // The gap added after the last subview placed, which a row does not
        // keep at its end.
        var trailingGap: CGFloat = 0

        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                widest = max(widest, x - trailingGap)
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            trailingGap = spacing(after: index)
            x += size.width + trailingGap
            lineHeight = max(lineHeight, size.height)
        }

        widest = max(widest, x - trailingGap)
        return CGSize(width: min(widest, maxWidth), height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // The same width the size was measured against, not whatever bounds
        // arrived: measuring at one width and wrapping at another is how rows
        // end up outside the box that was reserved for them.
        let maxWidth = min(wrapWidth(proposal), bounds.width)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0

        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            subview.place(
                at: CGPoint(x: bounds.minX + x, y: bounds.minY + y),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            x += size.width + spacing(after: index)
            lineHeight = max(lineHeight, size.height)
        }
    }
}

/// The three notes shown where a track carries on without words.
struct InstrumentalBreakNotes: View {
    var fontSize: CGFloat = 12
    var weight: Font.Weight = .semibold

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { _ in
                Image(systemName: "music.note")
                    .font(.system(size: fontSize, weight: weight))
            }
        }
    }
}
