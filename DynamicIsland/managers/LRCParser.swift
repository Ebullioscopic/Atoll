/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import Foundation

/// Parser for the LRC lyrics format.
enum LRCParser {

    /// Matches one `[mm:ss]`, `[mm:ss.xx]` or `[mm:ss.xxx]` tag.
    ///
    /// The fractional part is one to three digits and is scaled by its own
    /// length: `.5` is five tenths, `.50` is fifty hundredths and `.500` is five
    /// hundred thousandths, and all three mean half a second.
    private static let timeTagPattern = "\\[(\\d{1,3}):(\\d{2})(?:[.:](\\d{1,3}))?\\]"

    /// Matches one enhanced-LRC word tag, `<mm:ss.xx>`, which times the word
    /// that follows it.
    private static let wordTagPattern = "<(\\d{1,3}):(\\d{2})(?:[.:](\\d{1,3}))?>"

    /// Matches the `[offset:±ms]` metadata tag, which shifts every line.
    /// A positive offset means the lyrics should appear earlier.
    private static let offsetTagPattern = "\\[offset:\\s*([+-]?\\d+)\\s*\\]"

    static func parse(_ lrc: String) -> [LyricLine] {
        guard let timeRegex = try? NSRegularExpression(pattern: timeTagPattern) else { return [] }

        let offset = parseOffset(lrc)
        var lyrics: [LyricLine] = []

        for line in lrc.components(separatedBy: .newlines) {
            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            let matches = timeRegex.matches(in: line, range: fullRange)
            guard !matches.isEmpty else { continue }

            // A line may carry several timestamps -- a repeated chorus is written
            // once with one tag per repetition. The text starts after the last of
            // them, and the line is emitted at every timestamp it carries.
            guard let lastMatch = matches.last else { continue }
            let textStart = lastMatch.range.location + lastMatch.range.length
            guard textStart <= nsLine.length else { continue }

            // A timestamp with no text behind it is not junk: LRC uses it to mark
            // where singing stops, which is what delimits an instrumental break.
            // Keep it as an empty line so callers can see the gap.
            let body = nsLine.substring(from: textStart)
            let tagged = words(in: body, offset: offset)
            // Word tags never reach the screen, whether or not they time any
            // words: a tag with no text after it (`Hello<00:12.00>`, or a
            // line of tags alone) times nothing, but is still markup.
            let text = strippingWordTags(from: body).trimmingCharacters(in: .whitespaces)

            // The word tags time the first occurrence of a line. A repeated
            // chorus written once with several line tags gets the same words
            // moved along by however far each repetition is from the first.
            // The shift is measured on the timestamps as written; the offset
            // and the clamp at zero come after, or a first occurrence pulled
            // up to zero would throw every repetition's spacing off.
            let written = matches.compactMap { timestamp(from: $0, in: nsLine) }
            let first = written.first ?? 0
            for raw in written {
                let lineStart = max(0, raw - offset)
                let timedWords = tagged.map { timedLine(prefix: $0.prefix, words: $0.words, lineStart: lineStart, shift: raw - first) }
                lyrics.append(LyricLine(timestamp: lineStart, text: text, words: timedWords))
            }
        }

        return closingOpenWords(in: lyrics.sorted { $0.timestamp < $1.timestamp })
    }

    /// One occurrence of a tagged line: any text before the first tag is timed
    /// from the line's own start to the first word, and every word is moved
    /// by `shift` for a repetition of the line.
    private static func timedLine(prefix: String, words: [LyricWord], lineStart: TimeInterval, shift: TimeInterval) -> [LyricWord] {
        // Words arrive with the offset applied but not clamped, so the clamp
        // at zero happens once, after the shift. An open last word keeps its
        // marker (an end before its start) for `closingOpenWords`.
        let shifted = words.map { word in
            let start = max(0, word.start + shift)
            return LyricWord(
                text: word.text,
                start: start,
                end: word.end < word.start ? -1 : max(start, word.end + shift)
            )
        }
        guard !prefix.trimmingCharacters(in: .whitespaces).isEmpty else { return shifted }
        let firstStart = shifted.first?.start ?? lineStart
        return [LyricWord(text: prefix, start: lineStart, end: max(lineStart, firstStart))] + shifted
    }

    /// The words of an enhanced-LRC line (`<00:12.00>Fly <00:12.80>me`), with
    /// any text written before the first tag, or nil when the line carries no
    /// word tags.
    ///
    /// Each tag starts the word after it and ends the one before. A closing tag
    /// after the last word ends that one; without it the last word is left
    /// open (end before start) for `closingOpenWords` to end at the next line.
    private static func words(in body: String, offset: TimeInterval) -> (prefix: String, words: [LyricWord])? {
        guard let regex = try? NSRegularExpression(pattern: wordTagPattern) else { return nil }
        let nsBody = body as NSString
        let tags = regex.matches(in: body, range: NSRange(location: 0, length: nsBody.length))
        guard !tags.isEmpty else { return nil }
        var prefix = nsBody.substring(to: tags[0].range.location)

        var words: [LyricWord] = []
        for (position, tag) in tags.enumerated() {
            guard let start = timestamp(from: tag, in: nsBody) else { continue }
            let textStart = tag.range.location + tag.range.length
            let textEnd = position + 1 < tags.count ? tags[position + 1].range.location : nsBody.length
            let text = nsBody.substring(with: NSRange(location: textStart, length: textEnd - textStart))
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else {
                // A space timed on its own (`<00:11> <00:12>`) still separates
                // the words around it; it goes onto the word before, or onto
                // the untimed text when no word came before. Either way the
                // words join up to the same text the line displays.
                if !text.isEmpty {
                    if let last = words.popLast() {
                        words.append(LyricWord(text: last.text + text, start: last.start, end: last.end))
                    } else {
                        prefix += text
                    }
                }
                continue
            }

            let end = position + 1 < tags.count ? timestamp(from: tags[position + 1], in: nsBody) : nil
            words.append(LyricWord(
                text: text,
                start: start - offset,
                end: end.map { $0 - offset } ?? -.infinity
            ))
        }
        return words.isEmpty ? nil : (prefix, words)
    }

    /// The line body with every enhanced-LRC word tag taken out.
    private static func strippingWordTags(from body: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: wordTagPattern) else { return body }
        let range = NSRange(location: 0, length: (body as NSString).length)
        return regex.stringByReplacingMatches(in: body, range: range, withTemplate: "")
    }

    /// Ends each line's open last word where the next line begins.
    private static func closingOpenWords(in lines: [LyricLine]) -> [LyricLine] {
        lines.enumerated().map { position, line in
            guard var words = line.words, let last = words.last, last.end < last.start else { return line }
            let next = position + 1 < lines.count ? lines[position + 1].timestamp : last.start + 1
            words[words.count - 1] = LyricWord(text: last.text, start: last.start, end: max(next, last.start))
            return LyricLine(timestamp: line.timestamp, text: line.text, isTimed: line.isTimed, words: words)
        }
    }

    /// Reads the `[offset:±ms]` tag, in seconds. Returns 0 when absent.
    private static func parseOffset(_ lrc: String) -> TimeInterval {
        guard let regex = try? NSRegularExpression(pattern: offsetTagPattern) else { return 0 }
        let nsLRC = lrc as NSString
        let range = NSRange(location: 0, length: nsLRC.length)
        guard let match = regex.firstMatch(in: lrc, range: range),
              match.range(at: 1).location != NSNotFound,
              let milliseconds = Double(nsLRC.substring(with: match.range(at: 1)))
        else { return 0 }
        return milliseconds / 1000
    }

    private static func timestamp(from match: NSTextCheckingResult, in line: NSString) -> TimeInterval? {
        let minuteRange = match.range(at: 1)
        let secondRange = match.range(at: 2)
        guard minuteRange.location != NSNotFound, secondRange.location != NSNotFound,
              let minutes = Double(line.substring(with: minuteRange)),
              let seconds = Double(line.substring(with: secondRange))
        else { return nil }

        var fraction: TimeInterval = 0
        let fractionRange = match.range(at: 3)
        if fractionRange.location != NSNotFound {
            let digits = line.substring(with: fractionRange)
            if let value = Double(digits) {
                // Scale by the number of digits written, so ".5" is not read as
                // five hundredths of a second.
                fraction = value / pow(10, Double(digits.count))
            }
        }

        return minutes * 60 + seconds + fraction
    }
}
