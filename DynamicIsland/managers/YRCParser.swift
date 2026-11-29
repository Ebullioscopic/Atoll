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

/// Parser for NetEase's word-by-word lyrics ("yrc").
///
/// Each line is `[lineStartMs,lineDurationMs]` followed by its words, each
/// `(wordStartMs,wordDurationMs,0)text`:
///
///     [19590,3570](19590,1770,0)Fly (21360,330,0)me (21690,300,0)to
///
/// Credit lines arrive as JSON objects (`{"t":0,"c":[...]}`) and carry no
/// words, so they are skipped.
enum YRCParser {
    private static let linePattern = "^\\[(\\d+),(\\d+)\\]"
    /// A word's text runs up to the next timing tuple, not the next "(", so
    /// lyrics with ordinary parentheses in them -- "Hello (again)" -- keep them.
    private static let wordPattern = "\\((\\d+),(\\d+),\\d+\\)(.*?)(?=\\(\\d+,\\d+,\\d+\\)|$)"

    static func parse(_ yrc: String) -> [LyricLine] {
        guard let lineRegex = try? NSRegularExpression(pattern: linePattern),
              let wordRegex = try? NSRegularExpression(pattern: wordPattern)
        else { return [] }

        var lines: [LyricLine] = []
        var previousEnd: TimeInterval = 0

        for raw in yrc.components(separatedBy: .newlines) {
            let nsLine = raw as NSString
            guard let header = lineRegex.firstMatch(in: raw, range: NSRange(location: 0, length: nsLine.length)),
                  let lineStartMs = Double(nsLine.substring(with: header.range(at: 1))),
                  let lineDurationMs = Double(nsLine.substring(with: header.range(at: 2)))
            else { continue }

            let bodyStart = header.range.location + header.range.length
            let bodyRange = NSRange(location: bodyStart, length: nsLine.length - bodyStart)
            let words: [LyricWord] = wordRegex.matches(in: raw, range: bodyRange).compactMap { match in
                guard let startMs = Double(nsLine.substring(with: match.range(at: 1))),
                      let durationMs = Double(nsLine.substring(with: match.range(at: 2)))
                else { return nil }
                let text = nsLine.substring(with: match.range(at: 3))
                guard !text.isEmpty else { return nil }
                return LyricWord(text: text, start: startMs / 1000, end: (startMs + durationMs) / 1000)
            }
            guard !words.isEmpty else { continue }

            let start = lineStartMs / 1000
            // A long silence before this line is an instrumental break. LRC
            // marks one with a bare timestamp where singing stops; yrc only
            // gives each line's own span, so the marker is put back here.
            if !lines.isEmpty, start - previousEnd >= MusicManager.instrumentalBreakThreshold {
                lines.append(LyricLine(timestamp: previousEnd, text: ""))
            }

            let text = words.map(\.text).joined().trimmingCharacters(in: .whitespaces)
            lines.append(LyricLine(timestamp: start, text: text, words: words))
            previousEnd = max(start + lineDurationMs / 1000, words.last?.end ?? start)
        }

        return lines.sorted { $0.timestamp < $1.timestamp }
    }
}
