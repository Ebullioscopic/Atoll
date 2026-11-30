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

        func matches(_ other: Track) -> Bool {
            func same(_ lhs: String, _ rhs: String) -> Bool {
                lhs.trimmingCharacters(in: .whitespaces)
                    .compare(rhs.trimmingCharacters(in: .whitespaces), options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }
            return same(title, other.title) && same(artist, other.artist) && same(album, other.album)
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

        let script = """
        tell application "Music"
            if player state is stopped then return {"", "", "", ""}
            try
                return {name of current track, artist of current track, album of current track, lyrics of current track}
            on error
                return {"", "", "", ""}
            end try
        end tell
        """
        guard let descriptor = try? await runScript(script),
              descriptor.numberOfItems >= 4,
              let name = descriptor.atIndex(1)?.stringValue,
              let artist = descriptor.atIndex(2)?.stringValue,
              let album = descriptor.atIndex(3)?.stringValue,
              let body = descriptor.atIndex(4)?.stringValue
        else { return nil }

        // The track may have changed while the script ran -- possibly to
        // another recording with the same title. Only the track the lookup
        // started for may answer it, or its lyrics would be cached under the
        // previous track's key.
        guard Track(title: name, artist: artist, album: album).matches(track) else { return nil }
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
