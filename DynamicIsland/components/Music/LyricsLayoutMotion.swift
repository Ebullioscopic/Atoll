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

/// How the home view changes between the large and the classic lyrics layout.
///
/// Parts both layouts show morph from one to the other as single elements:
/// the artwork, track info and progress bar are one view throughout
/// (`LyricsHeroLayer`); the controls and the calendar (`LyricsHero`) hand
/// over, the outgoing copy going at once and the incoming one starting where
/// it was. Parts only one layout has never overlap that morph: the
/// outgoing ones go at once too, and the incoming ones wait for the morph to
/// finish, then rise into place out of a blur.
enum LyricsLayoutMotion {
    /// The spring the shared parts and the notch itself move on.
    static let morph = Animation.spring(response: 0.5, dampingFraction: 0.88)
    /// How long the morph is treated as running.
    static let morphDuration: TimeInterval = 0.5
    /// The reveal of the parts only the incoming layout has.
    static let reveal = Animation.easeOut(duration: 0.35)
    /// How far below its place a revealed part starts, and how blurred.
    static let revealOffset: CGFloat = 12
    static let revealBlur: CGFloat = 8

    /// For the layouts themselves as they swap. The incoming one is shown at
    /// once, so its shared parts are visible from where the outgoing ones
    /// were. The outgoing one is hidden at once -- so nothing is drawn twice --
    /// but stays in place for the length of the morph: the incoming parts
    /// take their starting point from it, and removing it outright left them
    /// nothing to start from after the first frame, so they snapped.
    static let swap = AnyTransition.asymmetric(
        insertion: .identity,
        removal: .modifier(active: InstantlyHidden(hidden: true), identity: InstantlyHidden(hidden: false))
            .animation(.linear(duration: morphDuration))
    )
}

/// Hidden or shown with no fade, whatever animation the change runs in.
private struct InstantlyHidden: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        content
            .opacity(hidden ? 0 : 1)
            .animation(nil, value: hidden)
            .allowsHitTesting(!hidden)
            // The outgoing layout's slots no longer say where the shared
            // parts go; the incoming layout's do.
            .transformPreference(LyricsHeroSlotsKey.self) { slots in
                if hidden { slots = [:] }
            }
    }
}

private struct LyricsLayoutMorphingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while the home view is changing lyrics layout.
    var lyricsLayoutMorphing: Bool {
        get { self[LyricsLayoutMorphingKey.self] }
        set { self[LyricsLayoutMorphingKey.self] = newValue }
    }
}

/// Holds a part back while a layout change is running, then lets it rise
/// into place out of a blur. Shown at once when it appears any other way.
private struct RevealAfterLayoutMorph: ViewModifier {
    @Environment(\.lyricsLayoutMorphing) private var morphing
    /// Nil until the part has appeared; it then follows the reveal.
    @State private var hidden: Bool?

    private var isHidden: Bool { hidden ?? morphing }

    func body(content: Content) -> some View {
        content
            .opacity(isHidden ? 0 : 1)
            .blur(radius: isHidden ? LyricsLayoutMotion.revealBlur : 0)
            .offset(y: isHidden ? LyricsLayoutMotion.revealOffset : 0)
            .onAppear {
                guard morphing else {
                    hidden = false
                    return
                }
                hidden = true
                DispatchQueue.main.asyncAfter(deadline: .now() + LyricsLayoutMotion.morphDuration) {
                    withAnimation(LyricsLayoutMotion.reveal) {
                        hidden = false
                    }
                }
            }
    }
}

extension View {
    /// See `RevealAfterLayoutMorph`.
    func revealAfterLayoutMorph() -> some View {
        modifier(RevealAfterLayoutMorph())
    }
}
