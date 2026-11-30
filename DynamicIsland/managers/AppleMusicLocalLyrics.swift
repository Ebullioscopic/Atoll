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

/// The lyrics Music keeps on the playing track itself.
///
/// This is the track's `lyrics` property: what the user or the file's tags
/// put there. Apple's own synced lyrics for streamed Apple Music tracks are
/// not exposed to other apps -- the property reads empty for those -- so this
/// covers library tracks that carry their own lyrics, including LRC with
/// timestamps, which some people store there.
enum AppleMusicLocalLyrics {
    static let bundleIdentifier = "com.apple.Music"

    /// The track a lookup was started for, as the player reported it.
    struct Track: Equatable {
        let title: String
        let artist: String
        let album: String
        /// Length in seconds; nil when unknown. Tells apart two recordings
        /// that share a title, artist and album.
        var duration: TimeInterval? = nil

        /// How far two reports of one recording's length may differ: the
        /// player's own report and Music's `duration` are rounded differently.
        static let durationTolerance: TimeInterval = 2

        func matches(_ other: Track) -> Bool {
            func same(_ lhs: String, _ rhs: String) -> Bool {
                lhs.trimmingCharacters(in: .whitespaces)
                    .compare(rhs.trimmingCharacters(in: .whitespaces), options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }
            guard same(title, other.title), same(artist, other.artist), same(album, other.album) else { return false }
            // Only compared when both sides know it: a missing length must not
            // reject an otherwise matching track.
            if let lhs = duration, let rhs = other.duration, lhs > 0, rhs > 0 {
                return abs(lhs - rhs) <= Self.durationTolerance
            }
            return true
        }
    }

    /// The current track's lyrics, if it is still `track` and has any.
    ///
    /// `isMusicRunning` and `runScript` are seams for tests; the app uses the
    /// defaults.
    static func fetch(
        expecting track: Track,
        isMusicRunning: () -> Bool = { RunningApplicationsCache.shared.isRunning(AppleMusicLocalLyrics.bundleIdentifier) },
        runScript: (String) async throws -> NSAppleEventDescriptor? = { try await AppleScriptHelper.execute($0) }
    ) async -> LyricsResolution? {
        // `tell application "Music"` launches Music when it is not running.
        // A lookup can still be in flight after the user quits Music -- it
        // was started while Music was playing -- so check right before the
        // script runs, not only when the lookup began.
        guard isMusicRunning() else { return nil }

        // The script checks again itself: it runs later, on another task,
        // and the running-applications cache only catches up with a quit
        // asynchronously. `application "Music" is running` asks without
        // launching it.
        let script = """
        if application "Music" is running then
            tell application "Music"
                if player state is stopped then return {"", "", "", "", 0}
                try
                    -- One track for every field: each read of `current track`
                    -- asks again, so a track change between reads would mix
                    -- two tracks' fields. `t` keeps the one read first, and a
                    -- different track by the end rejects the reply.
                    set t to current track
                    set trackID to persistent ID of t
                    set reply to {name of t, artist of t, album of t, lyrics of t, duration of t}
                    if persistent ID of current track is not trackID then return {"", "", "", "", 0}
                    return reply
                on error
                    return {"", "", "", "", 0}
                end try
            end tell
        else
            return {"", "", "", "", 0}
        end if
        """
        guard let descriptor = try? await runScript(script),
              descriptor.numberOfItems >= 4,
              let name = descriptor.atIndex(1)?.stringValue,
              let artist = descriptor.atIndex(2)?.stringValue,
              let album = descriptor.atIndex(3)?.stringValue,
              let body = descriptor.atIndex(4)?.stringValue
        else { return nil }
        let duration = descriptor.numberOfItems >= 5 ? descriptor.atIndex(5)?.doubleValue : nil

        // The track may have changed while the script ran -- possibly to
        // another recording with the same title, artist and album, which only
        // its length tells apart. Only the track the lookup started for may
        // answer it, or its lyrics would be cached under the previous track's
        // key.
        let playing = Track(title: name, artist: artist, album: album, duration: duration)
        guard playing.matches(track) else { return nil }
        return resolution(from: body)
    }

    /// Timed lines when the body is LRC, plain lines otherwise; nil when empty.
    static func resolution(from body: String) -> LyricsResolution? {
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let timed = LRCParser.parse(body)
        if !timed.isEmpty {
            return LyricsResolution(lines: timed)
        }
        return LyricsResolution(lines: LyricLine.untimedLines(from: body))
    }
}
