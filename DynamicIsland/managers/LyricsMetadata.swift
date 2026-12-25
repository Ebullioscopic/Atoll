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

/// Whether a track's metadata names a particular song at all.
///
/// A ripper that cannot identify a disc writes "Unknown Artist" and numbers the
/// tracks, so every unidentified rip ever made shares the same title and artist.
/// lrclib holds twenty different songs filed under `Track 7` by `Unknown Artist`
/// — searching for that returns an *exact* match on both fields, and none of
/// them is the track playing. Scoring the results cannot help, because the
/// scores are perfect; the question has to be asked before the search.
enum LyricsMetadata {

    /// Artist names that mean "nobody filled this in".
    private static let placeholderArtists: Set<String> = [
        "unknown artist",
        "unknown",
        "unknown artists",
        "artist unknown",
        "no artist",
        "untitled artist"
    ]

    /// Titles that mean "this is the nth file on a disc", which names a
    /// position rather than a song.
    ///
    /// Anchored, so a real song called "Untitled" by a known artist is still
    /// looked up — that is a title someone chose, and the artist identifies it.
    private static let placeholderTitlePatterns: [String] = [
        "^(audio[ _-]*)?track[ _-]*[0-9]+$",
        "^track$",
        "^untitled[ _-]*[0-9]+$",
        "^unknown([ _-]*track)?([ _-]*[0-9]+)?$"
    ]

    /// True when the metadata could belong to any number of different songs, so
    /// any lyrics found for it would be somebody else's.
    static func namesNoParticularTrack(title: String, artist: String) -> Bool {
        let normalizedTitle = normalize(title)
        let normalizedArtist = normalize(artist)

        if normalizedTitle.isEmpty || normalizedArtist.isEmpty { return true }
        if placeholderArtists.contains(normalizedArtist) { return true }

        // An unnamed artist is the stronger signal, but a title that is only a
        // track number cannot identify a song either, whoever recorded it.
        return placeholderTitlePatterns.contains { pattern in
            normalizedTitle.range(of: pattern, options: [.regularExpression]) != nil
        }
    }

    private static func normalize(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }
}

/// Picking the right row out of an lrclib search response.
///
/// Two things have to be true of the row that wins: it has to be the best of
/// the candidates, and it has to be a candidate at all. Search *ranks*, it does
/// not filter — lrclib returns its closest guess even when that guess shares
/// nothing with the track playing, so without a floor the best of a bad set is
/// accepted silently.
enum LyricsSearchResults {

    static func bestMatch(
        in results: [[String: Any]],
        artist: String,
        title: String,
        album: String,
        duration: TimeInterval = 0
    ) -> [String: Any]? {
        let artist = normalizedForMatching(artist)
        let title = normalizedForMatching(title)
        let album = normalizedForMatching(album)

        // Filter first, then rank. Ranking first and checking the winner
        // afterwards throws away a good row whenever a bad one outscores it --
        // a wrong artist with an exactly matching title, album and synced
        // lyrics outscores a right artist matched only by containment.
        //
        // Timings come before everything else that is left. They used to be
        // worth three points against twenty available elsewhere, so a row with
        // no timings but an exactly matching album beat a row that had them and
        // agreed slightly less precisely -- and the song then displayed as
        // plain text with no line ever lit. Whether the words can be followed
        // at all is a bigger difference than which pressing they came from, so
        // it is decided first and the score only separates rows that are alike
        // in it.
        return results
            .filter {
                agreesOnTitleAndArtist($0, artist: artist, title: title)
                    && ($0["instrumental"] as? Bool != true
                        || isReliableInstrumentalMatch($0, title: title, duration: duration))
            }
            .max { lhs, rhs in
                let lhsSynced = carriesSyncedLyrics(lhs), rhsSynced = carriesSyncedLyrics(rhs)
                if lhsSynced != rhsSynced { return rhsSynced }
                // Then the recording's length. The same song comes in more
                // than one cut -- a video with a minute of intro, a radio
                // edit, an acoustic take -- each with the same words on
                // different timings, and the length is what tells them apart.
                // The album could not: Kill Bill's 276-second video cut is
                // filed under "SOS" too, outscored the 154-second album cut on
                // it, and every line came a minute late.
                //
                // Only a length known to differ counts against a row. A row
                // whose length is unknown, on either side, may well be the
                // same recording, so it ranks with the matching ones and the
                // score decides between them, as before. Each row's rank is
                // its own (no pair is judged on what the two of them happen to
                // know), which keeps the ordering consistent for `max`.
                let lhsGap = durationGap(lhs, duration: duration), rhsGap = durationGap(rhs, duration: duration)
                let lhsOther = isOtherRecording(lhsGap), rhsOther = isOtherRecording(rhsGap)
                if lhsOther != rhsOther { return lhsOther }
                let lhsScore = score(for: lhs, artist: artist, title: title, album: album)
                let rhsScore = score(for: rhs, artist: artist, title: title, album: album)
                if lhsScore != rhsScore { return lhsScore < rhsScore }
                // Alike in everything else: the closer known length.
                return (lhsGap ?? .infinity) > (rhsGap ?? .infinity)
            }
    }

    /// Lengths further apart than this are different recordings; within it,
    /// the same one, rounded differently.
    static let sameRecordingTolerance: TimeInterval = 3

    /// How far a result's length is from the track's, when both are known.
    static func durationGap(_ result: [String: Any], duration: TimeInterval) -> TimeInterval? {
        guard duration.isFinite, duration > 0,
              let candidate = result["duration"] as? Double,
              candidate.isFinite, candidate > 0 else { return nil }
        return abs(candidate - duration)
    }

    /// Whether a known gap puts a result in another recording. An unknown gap
    /// (`nil`) does not.
    static func isOtherRecording(_ gap: TimeInterval?) -> Bool {
        gap.map { $0 > sameRecordingTolerance } ?? false
    }

    /// An instrumental result ends provider fallback, so a substring title
    /// match is not enough. For example, LRCLIB returns a 76-second alternate
    /// version of 深呼吸 when the playing original is 214 seconds long.
    /// Trust the flag only for an exact normalized title and, when both sides
    /// report a duration, the same recording length (allowing rounding).
    static func isReliableInstrumentalMatch(_ result: [String: Any], title: String,
                                            duration: TimeInterval) -> Bool {
        guard field(result, "trackName") == normalizedForMatching(title) else { return false }
        guard duration.isFinite, duration > 0,
              let candidateDuration = result["duration"] as? Double,
              candidateDuration.isFinite, candidateDuration > 0 else { return true }
        return abs(candidateDuration - duration) <= 2
    }

    /// Whether a result actually carries timed lyrics.
    static func carriesSyncedLyrics(_ result: [String: Any]) -> Bool {
        !((result["syncedLyrics"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    /// Whether a result is plausibly the same recording, rather than merely the
    /// closest thing lrclib had. Both fields have to land: agreeing on the
    /// title alone is how covers, remixes and karaoke tracks get through.
    static func agreesOnTitleAndArtist(_ result: [String: Any], artist: String, title: String) -> Bool {
        let resultTitle = field(result, "trackName")

        guard overlaps(resultTitle, title),
              overlaps(field(result, "artistName"), artist),
              !carriesUnrequestedVersion(resultTitle, requested: title)
        else { return false }

        return true
    }

    /// Re-recordings whose words are the requested song's but whose *timings*
    /// are not.
    ///
    /// Containment is deliberately loose, so "Crimewave (Sped Up)" agrees with a
    /// request for "Crimewave". Usually harmless -- an exact title outscores a
    /// suffixed one, so the plain row wins when it exists -- but when the
    /// variant is all lrclib has, every line lands at the wrong moment. Better
    /// no lyrics than lyrics that drift.
    ///
    /// Only markers absent from the request count, so playing the sped-up
    /// version still finds the sped-up lyrics.
    static func carriesUnrequestedVersion(_ resultTitle: String, requested: String) -> Bool {
        versionMarkers.contains { marker in
            containsWord(resultTitle, marker) && !containsWord(requested, marker)
        }
    }

    /// Deliberately excludes remaster, live, mono and stereo: the request title
    /// has those stripped before it ever gets here, so treating them as markers
    /// would reject the very rows they were stripped to find.
    private static let versionMarkers: [String] = [
        "karaoke",
        "instrumental",
        "sped up",
        "spedup",
        "slowed",
        "nightcore",
        "remix",
        "re-record",
        "rerecord",
        // The artist-re-records-their-catalogue convention, as in "(Taylor's
        // Version)". The possessive is what makes this safe to match: a bare
        // "version" would also catch "(Album Version)", which is just the track.
        "'s version",
        "cover",
        "tribute",
        "acapella",
        "a cappella",
        "made popular by",
        "originally performed by"
    ]

    /// Matches on a leading word boundary only, deliberately. The trailing end
    /// is left open so a marker covers its own inflections -- "remix" catches
    /// "remixed", "re-record" catches "re-recorded" and "re-recording" -- while
    /// the leading boundary still keeps "undercover" from being a cover.
    private static func containsWord(_ haystack: String, _ needle: String) -> Bool {
        haystack.range(of: "\\b" + NSRegularExpression.escapedPattern(for: needle), options: [.regularExpression]) != nil
    }

    static func score(for result: [String: Any], artist: String, title: String, album: String) -> Int {
        let resultArtist = field(result, "artistName")
        let resultTitle = field(result, "trackName")
        let resultAlbum = field(result, "albumName")

        var score = 0

        if resultTitle == title { score += 8 }
        else if resultTitle.contains(title) || title.contains(resultTitle) { score += 4 }

        if resultArtist == artist { score += 8 }
        else if resultArtist.contains(artist) || artist.contains(resultArtist) { score += 4 }

        // Both sides have to carry text. The title and artist are already
        // non-empty by the time a result is a candidate, but nothing filters on
        // the album, and containment against an empty needle is a coin flip
        // decided by which overload resolves.
        if !album.isEmpty, !resultAlbum.isEmpty {
            if resultAlbum == album { score += 4 }
            else if resultAlbum.contains(album) || album.contains(resultAlbum) { score += 2 }
        }

        // Kept as a tiebreak for rows that are otherwise equal. `bestMatch`
        // already decides on timings before it consults the score at all.
        if carriesSyncedLyrics(result) {
            score += 3
        }

        return score
    }

    private static func overlaps(_ lhs: String, _ rhs: String) -> Bool {
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        return lhs == rhs || lhs.contains(rhs) || rhs.contains(lhs)
    }

    private static func field(_ result: [String: Any], _ key: String) -> String {
        normalizedForMatching((result[key] as? String) ?? "")
    }

    /// Both sides of every comparison have to come through here.
    ///
    /// The request is diacritic-folded before it is sent -- lrclib is searched
    /// for "Beyonce" -- but the response comes back spelled "Beyoncé". Folding
    /// only one side made the two disagree, which cost a scoring bonus quietly
    /// and, once agreement became mandatory, rejected the correct lyrics
    /// outright.
    static func normalizedForMatching(_ value: String) -> String {
        value
            .folding(options: .diacriticInsensitive, locale: .current)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Track-level availability is independent of the line currently playing.
enum LyricsAvailability: Equatable {
    case loading, timed, untimed, instrumental, unavailable
}

/// Cached alongside the words so provider metadata survives cache hits.
struct LyricsResolution {
    let lines: [LyricLine]
    let availability: LyricsAvailability

    init(lines: [LyricLine] = [], instrumental: Bool = false) {
        self.lines = lines
        let meaningful = lines.filter { LyricTextSemantics.isLyric($0.text) }
        if instrumental {
            availability = .instrumental
        } else if !meaningful.isEmpty {
            availability = meaningful.contains { $0.isTimed } ? .timed : .untimed
        } else if lines.contains(where: { LyricTextSemantics.isPlaceholder($0.text) }) {
            availability = .instrumental
        } else {
            availability = .unavailable
        }
    }

    /// Whether any line carries its own word timing.
    var hasWordTiming: Bool {
        lines.contains { $0.words != nil }
    }

    static func lrclib(_ result: [String: Any]) -> LyricsResolution {
        if result["instrumental"] as? Bool == true {
            return LyricsResolution(instrumental: true)
        }
        let synced = (result["syncedLyrics"] as? String) ?? ""
        if !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return LyricsResolution(lines: LRCParser.parse(synced))
        }
        return LyricsResolution(lines: LyricLine.untimedLines(from: (result["plainLyrics"] as? String) ?? ""))
    }
}

/// LRCLIB is asked first. A thrown request there is the same as an empty
/// catalogue: neither produced words, so the fallback still has to run.
/// Folding both calls into one `do` meant a transport failure skipped the
/// only provider that had the track, and the catch showed "No lyrics found".
///
/// With `prefersWordTiming`, a primary result timed only by line also asks the
/// fallback, and takes its lyrics when they are timed word by word.
enum LyricsProviderFallback {
    static func resolve(
        primary: () async throws -> LyricsResolution,
        fallback: () async throws -> LyricsResolution,
        prefersWordTiming: Bool = false
    ) async -> LyricsResolution {
        let primaryResult: LyricsResolution
        do {
            primaryResult = try await primary()
        } catch {
            print("Failed to fetch lyrics: \(error)")
            primaryResult = LyricsResolution()
        }
        guard !Task.isCancelled else { return primaryResult }

        if prefersWordTiming, primaryResult.availability == .timed, !primaryResult.hasWordTiming {
            if let secondary = try? await fallback(), secondary.hasWordTiming {
                return secondary
            }
            return primaryResult
        }

        guard primaryResult.availability == .unavailable else {
            return primaryResult
        }
        do {
            let secondary = try await fallback()
            if secondary.availability != .unavailable { return secondary }
        } catch {
            print("Failed to fetch lyrics: \(error)")
        }
        return primaryResult
    }
}


/// Presentation-only filtering; raw lyrics remain available to the full panel.
/// Require a complete credit label followed by a colon, never a substring.
enum LyricTextSemantics {
    private static let creditLabels: Set<String> = [
        "作词", "作詞", "作曲", "编曲", "編曲", "制作人", "製作人", "混音", "母带", "母帶",
        "lyrics by", "lyricist", "composer", "arranger", "producer", "mix", "mixing", "mastering"
    ]
    private static let placeholders: Set<String> = [
        "纯音乐请欣赏", "純音樂請欣賞", "此歌曲为没有填词的纯音乐请您欣赏",
        "该歌曲为纯音乐请欣赏", "instrumental", "instrumentaltrack", "nolyrics"
    ]

    static func isPlaceholder(_ text: String) -> Bool {
        let normalized = text.lowercased().unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).contains($0)
        }
        return placeholders.contains(String(String.UnicodeScalarView(normalized)))
    }

    static func isLyric(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isPlaceholder(text) else { return false }
        if let colon = text.firstIndex(where: { $0 == ":" || $0 == "：" }) {
            let label = text[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            if creditLabels.contains(label) { return false }
        }
        return true
    }
}
