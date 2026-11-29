/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import Defaults
import SwiftUI

// MARK: - Slots

/// Parts of the player that stay the same views whichever lyrics layout is
/// showing. A layout only marks out where each goes (`lyricsHeroSlot`); the
/// home view draws the part itself into the current layout's slot, in one
/// layer above both (`LyricsHeroLayer`).
///
/// Being the same view is what lets a layout change be a real morph: the
/// artwork resizes with its corners intact, the track info's type grows or
/// shrinks and keeps scrolling, and the progress bar is visibly one bar --
/// rather than one view handing over to another in a single frame, which is
/// all matching two separate views can do.
enum LyricsHeroSlot: Hashable {
    case artwork
    case trackInfo
    case progress
}

struct LyricsHeroSlotsKey: PreferenceKey {
    static var defaultValue: [LyricsHeroSlot: Anchor<CGRect>] = [:]

    static func reduce(value: inout [LyricsHeroSlot: Anchor<CGRect>], nextValue: () -> [LyricsHeroSlot: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

extension View {
    /// Marks this view's bounds as where `slot` is drawn.
    func lyricsHeroSlot(_ slot: LyricsHeroSlot) -> some View {
        anchorPreference(key: LyricsHeroSlotsKey.self, value: .bounds) { [slot: $0] }
    }
}

/// Heights the two layouts give the track info, so a slot is as tall as what
/// is drawn into it.
enum LyricsHeroMetrics {
    /// The standard player: title and artist at the headline size, no gap.
    static let classicTrackInfoHeight: CGFloat = 33
    /// The classic lyrics layout opens the title and artist a little.
    static let classicLyricsLineSpacing: CGFloat = 4
    static let classicLyricsTrackInfoHeight: CGFloat = classicTrackInfoHeight + classicLyricsLineSpacing
    /// Between the standard player's artwork and its text column.
    static let classicArtworkSpacing: CGFloat = 12
    /// The fade at the standard player's text's own leading edge, there
    /// while a line is scrolled off its start.
    static let classicTextFade: CGFloat = 12
    /// The standard player's title size, which the calendar's heading
    /// beside it matches.
    static let classicTitleFontSize: CGFloat = 13
    /// Where the standard player's title starts below the top of its row,
    /// which the calendar's heading beside it matches.
    static let classicTitleTopInset: CGFloat = 10
    /// Large: a 17pt title over a 13pt subtitle, 2pt apart.
    static let largeTrackInfoHeight: CGFloat = 39
    /// Space above the standard player's bar.
    static let classicProgressTopInset: CGFloat = 4
    /// The classic lyrics layout's bar sits close under its lyric line.
    static let classicLyricsProgressTopInset: CGFloat = 0
}

private struct LyricsProgressEngagedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while the progress bar is hovered or dragged.
    var lyricsProgressEngaged: Bool {
        get { self[LyricsProgressEngagedKey.self] }
        set { self[LyricsProgressEngagedKey.self] = newValue }
    }
}

extension View {
    /// Blurs this behind the progress bar's times while the bar is in use
    /// (`engaged`), and brings it back into focus after; only where `active`.
    func progressEngagedBlur(_ engaged: Bool, active: Bool = true) -> some View {
        blur(radius: active && engaged ? 6 : 0)
            .animation(.easeInOut(duration: CompactProgressBar.transitionDuration), value: engaged)
    }
}

// MARK: - Layer

/// Draws the shared parts into the slots the current layout marks out.
/// Positioned within the home view, so the slot rectangles are in its space.
struct LyricsHeroLayer: View {
    @EnvironmentObject private var vm: DynamicIslandViewModel
    @ObservedObject private var musicManager = MusicManager.shared
    @Default(.playerColorTinting) private var playerColorTinting
    @Default(.lightingEffect) private var lightingEffect
    @Default(.enableLyrics) private var enableLyrics

    let rects: [LyricsHeroSlot: CGRect]
    /// Which layout's look the parts take: the large row's, or the standard
    /// player's (the classic layout, and the home view without lyrics).
    let style: LyricsLayoutStyle
    /// True while a layout change is running.
    let isMorphing: Bool
    let albumArtNamespace: Namespace.ID
    @Binding var isProgressEngaged: Bool

    /// Where each part was last given a slot.
    @State private var lastRects: [LyricsHeroSlot: CGRect] = [:]

    private var isLarge: Bool { style == .large }
    /// The standard player in the classic lyrics layout, as opposed to the
    /// home view without lyrics, which keeps its original spacing.
    private var isClassicLyrics: Bool {
        !isLarge && enableLyrics && vm.lyricsLayout == .classic
    }

    /// The slots to draw into. While a layout change runs, a part keeps its
    /// last slot until the incoming layout reports its new one: a slot that
    /// went missing for an update -- between the outgoing layout giving its
    /// slots up and the incoming one laying its out -- used to remove the
    /// part and add it back, so it appeared at its new place with no morph.
    private var slots: [LyricsHeroSlot: CGRect] {
        isMorphing ? lastRects.merging(rects) { _, current in current } : rects
    }

    var body: some View {
        let slots = self.slots
        ZStack(alignment: .topLeading) {
            // The track info goes under the artwork, which it scrolls behind
            // in the large layout.
            if let rect = slots[.trackInfo] {
                trackInfo(in: rect)
            }
            if let rect = slots[.progress] {
                progress(in: rect)
            }
            if let rect = slots[.artwork] {
                artwork(in: rect)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // A layout change moves every part from its old slot to its new one,
        // and eases its look across, on the morph spring. A slot that settles
        // an update or two late -- a layout measuring itself -- is still
        // carried there on the spring rather than jumped to.
        .animation(LyricsLayoutMotion.morph, value: style)
        .animation(isMorphing ? LyricsLayoutMotion.morph : nil, value: slots)
        .onChange(of: rects) { _, current in
            lastRects.merge(current) { _, new in new }
        }
        .onAppear {
            lastRects = rects
        }
    }

    // MARK: Artwork

    private func artwork(in rect: CGRect) -> some View {
        // No card flip in either layout: the flip angle accumulates, and
        // turning the flip back on for the classic layout swung the artwork
        // round to it in the middle of the morph.
        AlbumArtView(
            vm: vm,
            albumArtNamespace: albumArtNamespace,
            showsAppIcon: !isLarge,
            showsLightingEffect: false,
            flipsOnTrackChange: false
        )
        // Behind the progress bar's times only in the large layout, where
        // they run across the header beside it. On the artwork alone:
        // blurring with the glow would draw the glow into a layer of its
        // own, away from the black it blends with.
        .progressEngagedBlur(isProgressEngaged, active: isLarge)
        .frame(width: rect.width, height: rect.height)
        // The glow is part of the artwork: sized from the same frame, so a
        // layout change carries it with the artwork -- its place, size and
        // blur in exactly the artwork's proportion -- instead of one layout's
        // glow being replaced by another's. A background, so its blur margin
        // never sizes the artwork: in a stack beside it, the margin made the
        // stack -- and with it the artwork -- far larger than the slot.
        .background {
            if lightingEffect {
                ArtworkGlow(size: rect.size, blurScale: isLarge ? 1 : ArtworkGlow.classicBlurScale)
                    .id(ObjectIdentifier(musicManager.albumArt))
                    .transition(.opacity)
            }
        }
        // A new track's glow fades in over the old one's.
        .animation(.easeInOut(duration: 0.6), value: ObjectIdentifier(musicManager.albumArt))
        .position(x: rect.midX, y: rect.midY)
    }

    // MARK: Track info

    /// In the large layout the track info runs back under the artwork, so a
    /// scrolling line slides behind it; how far is the gap from the artwork's
    /// leading edge to where the text rests. The standard player's text
    /// fades at its own edge instead.
    private func underlap(for rect: CGRect) -> CGFloat {
        guard isLarge, let artwork = rects[.artwork] else { return 0 }
        return max(0, rect.minX - artwork.minX)
    }

    private func trackInfo(in rect: CGRect) -> some View {
        let underlap = underlap(for: rect)
        let rowWidth = rect.width + underlap
        return CompactTrackMarquee(
            title: .init(
                text: musicManager.songTitle,
                fontSize: isLarge ? 17 : LyricsHeroMetrics.classicTitleFontSize,
                weight: isLarge ? .bold : .semibold,
                color: .white,
                badge: musicManager.isCurrentTrackExplicit
                    ? AnyView(MusicExplicitBadge(fontSize: 9, height: 14))
                    : nil
            ),
            subtitle: .init(
                text: isLarge ? artistAndAlbum : musicManager.artistName,
                fontSize: 13,
                weight: isLarge ? .regular : .medium,
                color: isLarge ? .white.opacity(0.85) : classicArtistColor
            ),
            rowWidth: rowWidth,
            leadingInset: underlap,
            lineSpacing: isLarge ? 2 : (isClassicLyrics ? LyricsHeroMetrics.classicLyricsLineSpacing : 0),
            leadingFade: isLarge ? CompactTrackMarquee.defaultLeadingFade : LyricsHeroMetrics.classicTextFade
        )
        .frame(width: rowWidth, height: rect.height, alignment: .topLeading)
        // Behind the progress bar's times, in both layouts.
        .progressEngagedBlur(isProgressEngaged)
        .position(x: rect.minX - underlap + rowWidth / 2, y: rect.midY)
    }

    private var classicArtistColor: Color {
        musicManager.albumTint(tinting: playerColorTinting)
    }

    /// Artist and album on one line, as Apple Music writes them.
    private var artistAndAlbum: String {
        let artist = musicManager.artistName.trimmingCharacters(in: .whitespaces)
        let album = musicManager.album.trimmingCharacters(in: .whitespaces)
        guard !album.isEmpty, album != artist else { return artist }
        return artist.isEmpty ? album : "\(artist) — \(album)"
    }

    // MARK: Progress

    /// One bar in both layouts, moved and resized from one slot to the other.
    private func progress(in rect: CGRect) -> some View {
        CompactProgressBar(isEngaged: $isProgressEngaged)
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
    }
}

// MARK: - Artwork glow

/// The artwork's own light behind it: a blurred copy of the art. Everything
/// about it -- its frame, its blur, the margin the blur spreads into -- is a
/// fixed proportion of the artwork's size, so it grows and shrinks with the
/// artwork exactly.
///
/// The copy's lightness is evened out (`artworkGlowTone`, ArtworkGlow.metal)
/// so every cover glows about as strongly, then screened over the notch.
/// It used to be brightened and blended hard light, which over black shows
/// only colour channels brighter than mid-grey: a blue or purple cover kept
/// one dim channel and barely glowed, while a red or white one kept all of
/// its light and glowed far too strongly.
struct ArtworkGlow: View {
    @ObservedObject private var musicManager = MusicManager.shared
    let size: CGSize
    /// Scales the blur, and with it how far the glow spreads.
    var blurScale: CGFloat = 1

    /// Blur, as a fraction of the artwork's width (12pt on a 68pt artwork).
    private static let blurRatio: CGFloat = 12.0 / 68.0
    /// The standard player's larger artwork keeps its glow closer.
    static let classicBlurScale: CGFloat = 0.55
    /// Corner radius, as a fraction of the artwork's width.
    private static let cornerRatio: CGFloat = 10.0 / 68.0
    /// How bright, in relative luminance, every colour's glow should look.
    private static let targetLuminance: Float = 0.3
    /// How much more saturated the glow is than the art.
    private static let chromaBoost: Float = 1.4
    /// The most a dark colour's glow is thickened.
    private static let maxGain: Float = 4

    var body: some View {
        let blur = size.width * Self.blurRatio * blurScale
        Image(nsImage: musicManager.albumArt)
            .resizable()
            .aspectRatio(contentMode: .fill)
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: size.width * Self.cornerRatio, style: .continuous))
            // Room for the blur to spread inside the view's own bounds. The
            // effects below draw the copy into a layer the size of those
            // bounds, and without the margin the blur was cut off square at
            // the artwork's edge.
            .padding(blur * 3)
            .blur(radius: blur)
            .colorEffect(ShaderLibrary.artworkGlowTone(
                .float(Self.targetLuminance),
                .float(Self.chromaBoost),
                .float(Self.maxGain)
            ))
            // Half as strong while paused.
            .opacity(musicManager.isPlaying ? 0.8 : 0.4)
            .blendMode(.screen)
            .animation(.easeInOut(duration: 0.4), value: musicManager.isPlaying)
            .allowsHitTesting(false)
    }
}

// MARK: - Type

/// A system font whose size animates, so text can grow or shrink smoothly
/// rather than switch size in one frame.
struct AnimatableSystemFont: ViewModifier, Animatable {
    var size: CGFloat
    let weight: Font.Weight

    var animatableData: CGFloat {
        get { size }
        set { size = newValue }
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight))
    }
}
