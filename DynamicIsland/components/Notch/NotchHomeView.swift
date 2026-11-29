/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Originally from boring.notch project
 * Modified and adapted for Atoll (DynamicIsland)
 * See NOTICE for details.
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

import Combine
import Defaults
import SwiftUI
import AppKit
import AVFoundation

private final class DynamicIslandArtworkLoopRegistry {
    static let shared = DynamicIslandArtworkLoopRegistry()
    private var playersByURL: [URL: DynamicIslandArtworkLoopController] = [:]

    func player(for url: URL) -> DynamicIslandArtworkLoopController {
        if let existing = playersByURL[url] {
            existing.retain()
            return existing
        }
        let controller = DynamicIslandArtworkLoopController(url: url)
        controller.retain()
        playersByURL[url] = controller
        return controller
    }

    func release(_ controller: DynamicIslandArtworkLoopController, for url: URL) {
        controller.release()
        if playersByURL[url] === controller, controller.referenceCount == 0 {
            playersByURL[url] = nil
        }
    }
}

private final class DynamicIslandArtworkLoopController {
    let player: AVQueuePlayer
    private var looper: AVPlayerLooper?
    private var playbackStateCancellable: AnyCancellable?
    var referenceCount = 0

    init(url: URL) {
        let item = AVPlayerItem(url: url)
        player = AVQueuePlayer()
        player.isMuted = true
        player.actionAtItemEnd = .none
        looper = AVPlayerLooper(player: player, templateItem: item)

        if MusicManager.shared.isPlaying {
            player.play()
        }

        playbackStateCancellable = MusicManager.shared.$isPlaying
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isPlaying in
                guard let self else { return }
                if isPlaying {
                    self.player.play()
                } else {
                    self.player.pause()
                }
            }
    }

    func retain() {
        referenceCount += 1
    }

    func release() {
        referenceCount -= 1
    }

    deinit {
        player.pause()
        looper = nil
        playbackStateCancellable = nil
    }
}

private final class DynamicIslandArtworkVideoContainerView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.backgroundColor = NSColor.clear.cgColor
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func layout() {
        super.layout()
        // SwiftUI owns the enclosing transition timing. Prevent the video
        // layer from adding a second implicit frame animation during that
        // transition, which makes Canvas artwork lag behind static artwork.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}

private struct DynamicIslandArtworkVideoView: NSViewRepresentable {
    let url: URL
    let videoGravity: AVLayerVideoGravity

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> DynamicIslandArtworkVideoContainerView {
        let view = DynamicIslandArtworkVideoContainerView(frame: .zero)
        // SwiftUI mounts this view during the open transition; the shared
        // player is already warm, so attaching the layer on the next runloop
        // turn keeps AVPlayerLayer setup off the mount's critical path.
        context.coordinator.scheduleAttach(layer: view.playerLayer, url: url, gravity: videoGravity)
        return view
    }

    func updateNSView(_ nsView: DynamicIslandArtworkVideoContainerView, context: Context) {
        context.coordinator.scheduleAttach(layer: nsView.playerLayer, url: url, gravity: videoGravity)
    }

    final class Coordinator {
        private var controller: DynamicIslandArtworkLoopController?
        private var currentURL: URL?
        private var attachTask: Task<Void, Never>?
        private var attachGeneration: Int = 0

        func scheduleAttach(layer: AVPlayerLayer, url: URL, gravity: AVLayerVideoGravity) {
            // Increment generation to invalidate any pending deferred attach
            attachGeneration &+= 1
            let generation = attachGeneration

            attachTask?.cancel()
            attachTask = Task { @MainActor in
                // Yield to let updateNSView run first if it's pending
                await Task.yield()
                // Only proceed if this is still the latest generation
                guard generation == attachGeneration else { return }
                attach(layer: layer, url: url, gravity: gravity)
            }
        }

        func attach(layer: AVPlayerLayer, url: URL, gravity: AVLayerVideoGravity) {
            layer.videoGravity = gravity

            if currentURL != url || controller == nil {
                detach()
                currentURL = url
                controller = DynamicIslandArtworkLoopRegistry.shared.player(for: url)
            }

            if layer.player !== controller?.player {
                layer.player = controller?.player
            }
        }

        func detach() {
            attachTask?.cancel()
            attachTask = nil
            guard let controller, let currentURL else { return }
            DynamicIslandArtworkLoopRegistry.shared.release(controller, for: currentURL)
            self.controller = nil
            self.currentURL = nil
        }

        deinit {
            detach()
        }
    }
}

struct DynamicIslandArtworkSourceView: View {
    @ObservedObject private var musicManager = MusicManager.shared
    @Default(.showLiveCanvasInDynamicIsland) private var showLiveCanvasInDynamicIsland

    let cornerRadius: CGFloat
    let contentMode: ContentMode
    var prefersVideo: Bool = true

    private var liveCanvasURL: URL? {
        guard showLiveCanvasInDynamicIsland, prefersVideo else { return nil }
        return musicManager.videoArtworkURL
    }

    var body: some View {
        Group {
            if let liveCanvasURL {
                DynamicIslandArtworkVideoView(url: liveCanvasURL, videoGravity: .resizeAspectFill)
            } else {
                Image(nsImage: musicManager.albumArt)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

// MARK: - Music Player Components

struct MusicPlayerView: View {
    @EnvironmentObject var vm: DynamicIslandViewModel
    let albumArtNamespace: Namespace.ID
    var body: some View {
        HStack(alignment: .top, spacing: LyricsHeroMetrics.classicArtworkSpacing) {
            // The artwork itself is drawn by the home view's shared layer
            // (`LyricsHeroLayer`), so it stays one view across lyrics layouts.
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .lyricsHeroSlot(.artwork)
            MusicControlsView(heroNamespace: albumArtNamespace)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The player for the lyrics row: artwork beside the source app, title and
/// artist, with the progress bar and the control row underneath.
struct CompactMusicPlayerView: View {
    @ObservedObject private var musicManager = MusicManager.shared
    @Default(.playerColorTinting) private var playerColorTinting
    @Environment(\.lyricsProgressEngaged) private var isProgressEngaged
    let albumArtNamespace: Namespace.ID

    static let artworkSize: CGFloat = 68
    private static let artworkSpacing: CGFloat = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
                // Behind the progress bar's times while it is in use.
                .progressEngagedBlur(isProgressEngaged)
            MusicControlsView(layout: .compact, heroNamespace: albumArtNamespace)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var textInset: CGFloat { Self.artworkSize + Self.artworkSpacing }

    /// The app playing, by name; a dedicated controller's own name when the
    /// app is not known.
    private var sourceName: String? {
        if let name = MediaSourceName.name(for: musicManager.bundleIdentifier) {
            return name
        }
        let controller = Defaults[.mediaController]
        return controller == .nowPlaying ? nil : controller.localizedName
    }

    /// The source's brand colour; for a source without one, a colour from
    /// the album, picked the way the classic layout colours its artist name.
    private var sourceColor: Color {
        musicManager.sourceBrandColor ?? musicManager.albumTint(tinting: playerColorTinting)
    }

    /// The track text runs the full width of the header, underneath the
    /// artwork: when a line scrolls it slides in behind the artwork and
    /// disappears into its glow, as in Apple Music.
    private var header: some View {
        ZStack(alignment: .leading) {
            // The artwork and its glow are drawn by the home view's shared
            // layer (`LyricsHeroLayer`), above the text, which slides under
            // them when it scrolls.
            VStack(alignment: .leading, spacing: 2) {
                if let source = sourceName {
                    Text(source)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(sourceColor)
                        .lineLimit(1)
                        .padding(.leading, textInset)
                        .revealAfterLayoutMorph()
                }
                // Title and artist -- album, drawn by the home view's shared
                // layer (`LyricsHeroLayer`), which runs them back under the
                // artwork from here.
                Color.clear
                    .frame(
                        width: max(0, SideLyricsLayout.compactPlayerWidth - textInset),
                        height: LyricsHeroMetrics.largeTrackInfoHeight
                    )
                    .lyricsHeroSlot(.trackInfo)
                    .padding(.leading, textInset)
            }
            .frame(width: SideLyricsLayout.compactPlayerWidth, alignment: .leading)

            artwork
        }
        .frame(width: SideLyricsLayout.compactPlayerWidth, height: Self.artworkSize, alignment: .leading)
    }

    /// Drawn by the home view's shared layer (`LyricsHeroLayer`).
    private var artwork: some View {
        Color.clear
            .frame(width: Self.artworkSize, height: Self.artworkSize)
            .lyricsHeroSlot(.artwork)
    }
}

/// The display name of the app a track is playing in, looked up once per app.
enum MediaSourceName {
    private static var cache: [String: String] = [:]

    /// Sources known by a fuller name than their app's: the Music app is
    /// Apple Music.
    private static let fixedNames: [String: String] = [
        "com.apple.Music": "Apple Music",
    ]

    static func name(for bundleIdentifier: String?) -> String? {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return nil }
        if let fixed = fixedNames[bundleIdentifier] { return fixed }
        if let cached = cache[bundleIdentifier] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return nil
        }
        let name = FileManager.default.displayName(atPath: url.path)
            .replacingOccurrences(of: ".app", with: "")
        cache[bundleIdentifier] = name
        return name
    }
}

/// Parts the large and the classic lyrics layouts both show as separate
/// views of the same thing -- the control row and the calendar. Each is
/// tagged with the same id in both, so when the layout changes it slides from
/// where it was to where it is going, at its new size. (The artwork, the
/// track info and the progress bar go further: they are one view throughout,
/// see `LyricsHeroLayer`.)
enum LyricsHero: String {
    case controls, calendar

    var id: String { "lyricsHero." + rawValue }
}

extension View {
    @ViewBuilder
    func lyricsHero(_ part: LyricsHero, in namespace: Namespace.ID?) -> some View {
        if let namespace {
            matchedGeometryEffect(id: part.id, in: namespace, properties: .position)
        } else {
            self
        }
    }
}

/// Switches between the large lyrics row and the classic layout, from
/// whichever one is showing.
struct LyricsLayoutSwitchButton: View {
    let target: LyricsLayoutStyle
    @State private var isPressed = false

    var body: some View {
        Image(systemName: target == .large
            ? "arrow.up.left.and.arrow.down.right"
            : "arrow.down.right.and.arrow.up.left")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.white.opacity(isPressed ? 0.85 : 0.5))
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
            // Switches as the button goes down rather than when it comes back
            // up, so the morph starts with the click.
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !isPressed else { return }
                        isPressed = true
                        Defaults[.lyricsLayout] = target
                    }
                    .onEnded { _ in isPressed = false }
            )
            .help(target == .large ? "Show large lyrics" : "Show the classic lyrics")
            .accessibilityLabel(target == .large ? "Show large lyrics" : "Show the classic lyrics")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { Defaults[.lyricsLayout] = target }
    }
}

struct LyricsSidePanelView: View {
    /// `.large`: the lyrics row's bold, Apple Music-style lines, no panel.
    /// `.classic`: the panel beside the standard player.
    var style: LyricsLayoutStyle = .large
    @ObservedObject private var musicManager = MusicManager.shared
    @EnvironmentObject private var vm: DynamicIslandViewModel
    @Default(.pinLyricsWhenClosed) private var pinLyricsWhenClosed
    @State private var suppressionToken = UUID()
    @State private var isSuppressing = false
    private var artistLineColor: Color {
        musicManager.albumTint(tinting: Defaults[.playerColorTinting])
    }

    @State private var isHovering = false

    /// Apple Music's look: bold lines, white where sung, the rest in a grey
    /// that keeps the column readable without competing with the current line.
    private var lyricsStyle: SyncedLyricsStyle {
        SyncedLyricsStyle(
            fontSize: 17,
            lineSpacing: 14,
            instrumentalFontSize: 14,
            horizontalPadding: 2,
            sung: .white,
            unsung: .white.opacity(0.42),
            idle: .white.opacity(0.42),
            tint: artistLineColor,
            currentWeight: .bold,
            idleWeight: .bold,
            flowing: true
        )
    }

    /// A new track gets a fresh list, cross-faded in, rather than the old
    /// one's rows, heights and scroll carried over to it.
    private var trackIdentity: String {
        "\(musicManager.songTitle)\u{1F}\(musicManager.artistName)\u{1F}\(musicManager.album)"
    }

    var body: some View {
        switch style {
        case .large: largeBody
        case .classic: classicBody
        }
    }

    /// The colour a line has yet to be sung in. Tinted rather than plain grey so
    /// the unsung remainder still reads as part of the current line.
    private var classicLyricsStyle: SyncedLyricsStyle {
        SyncedLyricsStyle(
            sung: .white,
            unsung: artistLineColor.opacity(0.55),
            idle: .white.opacity(0.5),
            tint: artistLineColor
        )
    }

    private var classicBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("Lyrics")
                    .font(.headline)
                    .foregroundStyle(artistLineColor)
                Spacer()
                LyricsLayoutSwitchButton(target: .large)
                pinButton
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 6)

            SyncedLyricsList(musicManager: musicManager, style: classicLyricsStyle)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.black.opacity(0.3))
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .onHover { hovering in
            updateSuppression(for: hovering)
        }
        .onDisappear {
            updateSuppression(for: false)
        }
    }

    private var largeBody: some View {
        SyncedLyricsList(musicManager: musicManager, style: lyricsStyle)
            .id(trackIdentity)
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.3), value: trackIdentity)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(alignment: .topTrailing) {
                // Out of the way until the pointer is over the lyrics, so the
                // column reads as lyrics rather than as a panel.
                LyricsLayoutSwitchButton(target: .classic)
                    .opacity(isHovering ? 1 : 0)
                    .animation(.easeInOut(duration: 0.18), value: isHovering)
            }
            .contentShape(Rectangle())
            .onHover { hovering in
                isHovering = hovering
                updateSuppression(for: hovering)
            }
            .onDisappear {
                updateSuppression(for: false)
            }
    }

    /// Keeps the current line under the notch once it closes again.
    ///
    /// Filled while pinned so the state reads at a glance from the panel that
    /// set it -- the strip it controls is only visible once the notch closes,
    /// which is exactly when this button is off screen.
    private var pinButton: some View {
        Button {
            withAnimation(.smooth) {
                pinLyricsWhenClosed.toggle()
            }
        } label: {
            Image(systemName: pinLyricsWhenClosed ? "pin.fill" : "pin")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(pinLyricsWhenClosed ? artistLineColor : Color.white.opacity(0.5))
                .rotationEffect(.degrees(pinLyricsWhenClosed ? 0 : 45))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(pinLyricsWhenClosed
            ? "Stop showing lyrics under the closed notch"
            : "Keep showing lyrics under the closed notch")
        .accessibilityLabel(pinLyricsWhenClosed
            ? "Unpin lyrics from closed notch"
            : "Pin lyrics to closed notch")
    }

    // Prevent lyrics scrolling to close the expanded notch
    private func updateSuppression(for hovering: Bool) {
        guard hovering != isSuppressing else { return }
        isSuppressing = hovering
        vm.setScrollGestureSuppression(hovering, token: suppressionToken)
    }
}

struct AlbumArtView: View {
    @ObservedObject var musicManager = MusicManager.shared
    @ObservedObject var vm: DynamicIslandViewModel
    @Default(.showLiveCanvasInDynamicIsland) private var showLiveCanvasInDynamicIsland
    let albumArtNamespace: Namespace.ID
    /// The source app's icon on the artwork's corner. Off where the app is
    /// already named beside the artwork.
    var showsAppIcon: Bool = true
    /// The built-in glow behind the artwork. Off where the host draws its
    /// own: this one is masked to a square before it is scaled and turned,
    /// and over a dark background its straight edges show.
    var showsLightingEffect: Bool = true
    /// The card flip when the track changes. Off where the artwork should
    /// simply swap to the new one.
    var flipsOnTrackChange: Bool = true

    private var usesLiveCanvasArtwork: Bool {
        showLiveCanvasInDynamicIsland && musicManager.videoArtworkURL != nil
    }

    private var albumArtCornerRadius: CGFloat {
        Defaults[.cornerRadiusScaling]
            ? musicManager.albumArt.size.width / musicManager.albumArt.size.height > 1.0
                ? MusicPlayerImageSizes.cornerRadiusInset.opened / 3
                : MusicPlayerImageSizes.cornerRadiusInset.opened
            : musicManager.albumArt.size.width / musicManager.albumArt.size.height > 1.0
                ? MusicPlayerImageSizes.cornerRadiusInset.closed / 3
                : MusicPlayerImageSizes.cornerRadiusInset.closed
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if Defaults[.lightingEffect] {
                // Stays in place and only fades when a host turns it off or
                // on (a lyrics layout change): it goes quickly, and comes back
                // only once the layout has settled -- shown at once, it
                // smeared the artwork's outline all through the morph.
                albumArtBackground
                    .opacity(showsLightingEffect ? 1 : 0)
                    .animation(
                        showsLightingEffect
                            ? LyricsLayoutMotion.reveal.delay(LyricsLayoutMotion.morphDuration)
                            : .easeOut(duration: 0.15),
                        value: showsLightingEffect
                    )
            }
            albumArtButton
        }
    }

    private var albumArtBackground: some View {
        GeometryReader { geo in
            Color.clear
                .background(
                    Image(nsImage: musicManager.albumArtGlowTexture)
                        .resizable()
                        .aspectRatio(nil, contentMode: .fill)
                )
                .mask(
                    RadialGradient(
                        gradient: Gradient(colors: [.white, .white.opacity(0.7), .clear]),
                        center: .center,
                        startRadius: 0,
                        endRadius: geo.size.width * 0.65
                    )
                )
                .scaleEffect(x: 1.3, y: 1.4)
                .rotationEffect(.degrees(92))
                .opacity(
                    usesLiveCanvasArtwork
                        ? (musicManager.isPlaying ? 0.62 : 0.18)
                        : (musicManager.isPlaying ? 0.5 : 0)
                )
                .shadow(
                    color: Color(nsColor: musicManager.avgColor).opacity(usesLiveCanvasArtwork ? 0.24 : 0.16),
                    radius: usesLiveCanvasArtwork ? 22 : 14,
                    x: 0,
                    y: 0
                )
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private var albumArtButton: some View {
        ZStack {
            Button {
                musicManager.openMusicApp()
            } label: {
                ZStack(alignment:.bottomTrailing) {
                    albumArtImage
                    appIconOverlay
                }
                .albumArtFlip(angle: flipsOnTrackChange ? musicManager.flipAngle : 0)
                .parallax3D()
                .padding(.bottom, -5)

            }
            .buttonStyle(PlainButtonStyle())
            .scaleEffect(musicManager.isPlaying ? 1 : 0.85)
            
            albumArtDarkOverlay
        }
    }

    private var albumArtDarkOverlay: some View {
        Rectangle()
            .aspectRatio(1, contentMode: .fit)
            .foregroundColor(Color.black)
            .opacity(musicManager.isPlaying ? 0 : 0.8)
            .blur(radius: 50)
    }

    private var albumArtImage: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                DynamicIslandArtworkSourceView(
                    cornerRadius: albumArtCornerRadius,
                    contentMode: .fit
                )
            }
            .matchedGeometryEffect(id: "albumArt", in: albumArtNamespace)
        .clipped()
    }

    @ViewBuilder
    private var appIconOverlay: some View {
        if vm.notchState == .open && !musicManager.usingAppIconForArtwork {
            AppIcon(for: musicManager.bundleIdentifier ?? "com.apple.Music")
                .resizable()
                .scaledToFill()
                .frame(width: 36, height: 36)
                .offset(x: 10, y: 10)
                // Stays on the artwork and only fades when a host turns it
                // off or on (a lyrics layout change): removed and re-added,
                // it flew off the moving artwork on its own exit animation.
                // It leaves quickly, well inside the layout morph, and comes
                // back over the second half of it.
                .opacity(showsAppIcon ? 1 : 0)
                .animation(
                    showsAppIcon
                        ? .easeIn(duration: 0.25).delay(0.25)
                        : .easeOut(duration: 0.2),
                    value: showsAppIcon
                )
                .transition(.scale.combined(with: .opacity).animation(.bouncy.delay(0.3)))
                .zIndex(2)
        }
    }
}

struct MusicControlsView: View {
    @EnvironmentObject var vm: DynamicIslandViewModel
    @ObservedObject var musicManager = MusicManager.shared
    @ObservedObject var coordinator = DynamicIslandViewCoordinator.shared
    @State private var hudValue: Double = 0
    @State private var hudDragging: Bool = false
    @State private var hudLastDragged: Date = .distantPast
    @Default(.showShuffleAndRepeat) private var showCustomControls
    @Default(.musicControlSlots) private var slotConfig
    @Default(.showMediaOutputControl) private var showMediaOutputControl
    @Default(.musicSkipBehavior) private var musicSkipBehavior
    @Default(.enableLyrics) private var enableLyrics
    @Default(.showCalendar) private var showCalendar
    @Default(.showCalendarBesideMusicPlayer) private var showCalendarBesideMusicPlayer
    @Environment(\.lyricsProgressEngaged) private var isProgressEngaged
    /// From the view model, which changes it together with the notch size.
    private var lyricsLayout: LyricsLayoutStyle { vm.lyricsLayout }
    @State private var songInfoHeight: CGFloat = 0
    private let seekInterval: TimeInterval = 10
    /// Room the classic lyric line leaves at its end for the layout switch.
    private static let inlineSwitchWidth: CGFloat = 24
    /// Gap between the artist and the classic lyric line, which sits closer
    /// to the progress bar below it than to the artist above.
    private static let inlineLyricTopGap: CGFloat = 10
    /// The title, artist, line and bar sit this far in from the gap beside
    /// the artwork.
    private static let columnLeadingInset: CGFloat = 5
    /// How far a classic lyric line rises in from, and out to.
    private static let inlineLyricTravel: CGFloat = 6

    /// The standard player in the classic lyrics layout. The home view
    /// without lyrics keeps the standard player's original spacing.
    private var isClassicLyrics: Bool { enableLyrics && lyricsLayout == .classic }

    enum Layout {
        /// Beside the artwork: title and artist stacked, slider with its
        /// time labels underneath.
        case standard
        /// Under the artwork and track info, in the lyrics row: just the
        /// progress bar and the control row.
        case compact
    }

    var layout: Layout = .standard
    /// Shared with the other lyrics layout, so the title, artist, progress
    /// bar and controls carry across when the layout changes.
    var heroNamespace: Namespace.ID? = nil

    var body: some View {
        switch layout {
        case .standard:
            standardBody
        case .compact:
            compactBody
        }
    }

    private var standardBody: some View {
        VStack(alignment: .leading) {
            songInfoAndSlider
            // The slack goes between the slider and the controls, keeping the
            // controls at the bottom as before.
            Spacer(minLength: 0)
            if shouldShowControlHUDRow {
                controlHUDRow
            } else {
                playbackControls
            }
        }
        .buttonStyle(PlainButtonStyle())
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Title, artist, optional lyric line and slider, at their own height.
    ///
    /// The reader supplies the width (the marquees need it), but a
    /// `GeometryReader` also takes whatever height it is offered and lets its
    /// content overflow it. When the column was short -- a taller header at a
    /// scaled resolution, a lyric line -- the slider's time labels spilled down
    /// over the shuffle and volume buttons. The reader is now held at its
    /// content's measured height, so the controls always sit below the labels.
    private var songInfoAndSlider: some View {
        GeometryReader { geo in
            VStack(alignment: .leading, spacing: 4) {
                songInfo(width: geo.size.width)
                    .zIndex(1) // Ensure it draws above the waveform scrubber
                musicSlider
                    .zIndex(0)
            }
            .background {
                GeometryReader { content in
                    Color.clear
                        .onAppear { songInfoHeight = content.size.height }
                        .onChange(of: content.size.height) { _, height in songInfoHeight = height }
                }
            }
        }
        .frame(height: songInfoHeight > 0 ? songInfoHeight : nil)
        .padding(.top, LyricsHeroMetrics.classicTitleTopInset)
        .padding(.leading, Self.columnLeadingInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func songInfo(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Title and artist are drawn by the home view's shared layer
            // (`LyricsHeroLayer`), so they stay the same views -- scrolling
            // and all -- across lyrics layouts.
            Color.clear
                .frame(
                    width: width,
                    height: isClassicLyrics
                        ? LyricsHeroMetrics.classicLyricsTrackInfoHeight
                        : LyricsHeroMetrics.classicTrackInfoHeight
                )
                .lyricsHeroSlot(.trackInfo)
            // The classic layout's single lyric line, while the calendar
            // uses the space a lyrics panel would take.
            if isClassicLyrics && showCalendar && showCalendarBesideMusicPlayer {
                // The line, with the switch to large lyrics floating over its
                // end -- the only place the classic layout can offer it while
                // the calendar takes the space a lyrics panel would use. The
                // line fades out before the switch rather than being cut.
                ZStack(alignment: .trailing) {
                    ZStack(alignment: .leading) {
                        // A short rise with a fade, rather than a whole
                        // line's height.
                        let transition = AnyTransition.asymmetric(
                            insertion: .offset(y: Self.inlineLyricTravel).combined(with: .opacity),
                            removal: .offset(y: -Self.inlineLyricTravel).combined(with: .opacity)
                        )

                        let line = musicManager.currentLyrics.trimmingCharacters(in: .whitespacesAndNewlines)
                        let isInstrumentalBreak = musicManager.isInInstrumentalBreak

                        if isInstrumentalBreak {
                            // The track is between verses, so mark it the way the side
                            // panel does instead of leaving a hole in the layout. Driven
                            // by the break itself rather than by the line being blank:
                            // during an intro there is no current line to blank out, so
                            // testing the text would miss it.
                            InstrumentalBreakNotes(fontSize: 10, weight: .regular)
                                .foregroundStyle(.white.opacity(0.7))
                            .transition(transition)
                        }

                        if !isInstrumentalBreak, !line.isEmpty {
                            ClassicLyricLine(
                                width: width,
                                trailingReserve: Self.inlineSwitchWidth,
                                leadingFade: LyricsHeroMetrics.classicTextFade
                            )
                            // Each timed line its own view, so the same words
                            // sung twice in a row start again from the
                            // beginning -- by text, the repeat kept the first
                            // one's finished scroll.
                            .id(musicManager.currentLyricIndex)
                            .transition(transition)
                            .animation(.easeInOut(duration: 0.32), value: musicManager.currentLyricIndex)
                        }
                    }
                    .frame(width: width, alignment: .leading)

                    LyricsLayoutSwitchButton(target: .large)
                }
                // Above the line and the switch together, so the switch is
                // centred on the line rather than on the line and its gap.
                .padding(.top, Self.inlineLyricTopGap)
                // Behind the progress bar's times while it is in use, like the
                // track info above it.
                .progressEngagedBlur(isProgressEngaged)
                .revealAfterLayoutMorph()
            }
        }
    }

    // MARK: Compact layout

    private var compactBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Drawn by the home view's shared layer (`LyricsHeroLayer`).
            Color.clear
                .frame(height: CompactProgressBar.height)
                .lyricsHeroSlot(.progress)

            if shouldShowControlHUDRow {
                controlHUDRow
            } else {
                playbackControls
            }
        }
        .buttonStyle(PlainButtonStyle())
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The progress bar is drawn by the home view's shared layer
    /// (`LyricsHeroLayer`, `CompactProgressBar`) -- the same bar the large
    /// layout uses, so a layout change carries it across.
    private var musicSlider: some View {
        Color.clear
            .frame(height: CompactProgressBar.height)
            .lyricsHeroSlot(.progress)
            .padding(
                .top,
                isClassicLyrics
                    ? LyricsHeroMetrics.classicLyricsProgressTopInset
                    : LyricsHeroMetrics.classicProgressTopInset
            )
    }

    private var playbackControls: some View {
        HStack(spacing: 8) {
            ForEach(Array(displayedSlots.enumerated()), id: \.offset) { _, slot in
                slotView(for: slot)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .lyricsHero(.controls, in: heroNamespace)
    }

    private var shouldShowControlHUDRow: Bool {
        guard vm.notchState == .open else { return false }
        guard coordinator.sneakPeek.show else { return false }
        guard Defaults[.enableSystemHUD] else { return false }
        guard !Defaults[.enableCustomOSD] && !Defaults[.enableVerticalHUD] && !Defaults[.enableCircularHUD] else { return false }

        switch coordinator.sneakPeek.type {
        case .volume:
            return Defaults[.enableVolumeHUD]
        case .brightness:
            return Defaults[.enableBrightnessHUD]
        case .backlight:
            return Defaults[.enableKeyboardBacklightHUD]
        default:
            return false
        }
    }

    private var controlHUDRow: some View {
        HStack(alignment: .center, spacing: 10) {
            if !controlLeftIconName.isEmpty {
                Image(systemName: controlLeftIconName)
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 22, height: 22, alignment: .center)
            }

            controlHUDSlider

            if !controlRightIconName.isEmpty {
                Image(systemName: controlRightIconName)
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 22, height: 22, alignment: .center)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .onAppear { syncHUDValueIfNeeded(force: true) }
        .onChange(of: coordinator.sneakPeek.value) { _, _ in
            syncHUDValueIfNeeded(force: false)
        }
    }

    private var controlHUDSlider: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            CustomSlider(
                value: Binding(
                    get: { hudValue },
                    set: { newValue in
                        hudValue = newValue
                        updateControlHUDValue(newValue)
                    }
                ),
                range: 0...1,
                color: .white,
                dragging: $hudDragging,
                lastDragged: $hudLastDragged,
                onValueChange: { newValue in
                    updateControlHUDValue(newValue)
                },
                thumbSize: 10,
                restingTrackHeight: 4,
                draggingTrackHeight: 7
            )
            .frame(height: 7)
            Spacer(minLength: 0)
        }
        .frame(height: 22)
    }

    private func syncHUDValueIfNeeded(force: Bool) {
        guard shouldShowControlHUDRow else { return }
        guard force || !hudDragging else { return }

        let target = Double(coordinator.sneakPeek.value)
        guard target != hudValue else { return }

        guard !force else {
            // First sync when the row appears: adopt the current level outright
            // rather than sliding up to it from wherever the slider last sat.
            hudValue = target
            return
        }

        // The keys deliver discrete steps (1/16 of the range each), and nothing
        // animated the fill between them, so the track jumped. Glide instead —
        // short enough to keep up with key auto-repeat, and interruptible, so a
        // held key reads as one continuous sweep rather than a queue of hops.
        withAnimation(.easeOut(duration: 0.18)) {
            hudValue = target
        }
    }

    private func updateControlHUDValue(_ newValue: Double) {
        let clamped = max(0, min(1, newValue))
        switch coordinator.sneakPeek.type {
        case .volume:
            SystemVolumeController.shared.setVolume(Float(clamped))
        case .brightness:
            SystemBrightnessController.shared.setBrightness(Float(clamped))
        case .backlight:
            SystemKeyboardBacklightController.shared.setLevel(Float(clamped))
        default:
            break
        }
    }

    private var controlLeftIconName: String {
        switch coordinator.sneakPeek.type {
        case .volume:
            return SystemVolumeController.shared.isMuted ? "speaker.slash" : "speaker.wave.1"
        case .brightness:
            return "sun.min.fill"
        case .backlight:
            return "light.min"
        default:
            return ""
        }
    }

    private var controlRightIconName: String {
        switch coordinator.sneakPeek.type {
        case .volume:
            return SystemVolumeController.shared.isMuted ? "" : "speaker.wave.3"
        case .brightness:
            return "sun.max.fill"
        case .backlight:
            return "light.max"
        default:
            return ""
        }
    }

    private var brandAccentColor: Color {
        musicManager.brandAccentColor
    }

    private var repeatIcon: String {
        switch musicManager.repeatMode {
        case .off:
            return "repeat"
        case .all:
            return "repeat"
        case .one:
            return "repeat.1"
        }
    }

    private var repeatIconColor: Color {
        switch musicManager.repeatMode {
        case .off:
            return .white
        case .all, .one:
            return brandAccentColor
        }
    }

    private var displayedSlots: [MusicControlButton] {
        if showCustomControls {
            let normalized = slotConfig.normalized(allowingMediaOutput: showMediaOutputControl, isAppleMusicActive: musicManager.isAppleMusicActive, canFavorite: musicManager.activeSourceCanEverFavorite)
            return normalized.contains(where: { $0 != .none }) ? normalized : MusicControlButton.defaultLayout
        }

        switch musicSkipBehavior {
        case .track:
            return MusicControlButton.minimalLayout
        case .tenSecond:
            return [.none, .seekBackward, .playPause, .seekForward, .none]
        }
    }

    @ViewBuilder
    private func slotView(for control: MusicControlButton) -> some View {
        switch control {
        case .none:
            Spacer(minLength: 0)
        case .playPause:
            HoverButton(
                icon: musicManager.isPlaying ? (musicManager.isLiveStream ? "stop.fill" : "pause.fill") : "play.fill",
                scale: .large
            ) {
                MusicManager.shared.togglePlay()
            }
        case .trackBackward:
            playbackButton(
                icon: "backward.fill",
                press: nil,
                trigger: skipGestureTrigger(for: .trackBackward),
                skipDirection: .backward
            ) {
                musicManager.previousTrack()
            }
        case .trackForward:
            playbackButton(
                icon: "forward.fill",
                press: nil,
                trigger: skipGestureTrigger(for: .trackForward),
                skipDirection: .forward
            ) {
                musicManager.nextTrack()
            }
        case .seekBackward:
            playbackButton(
                icon: "gobackward.10",
                press: .wiggle(.counterClockwise),
                trigger: skipGestureTrigger(for: .seekBackward)
            ) {
                musicManager.seek(by: -seekInterval)
            }
        case .seekForward:
            playbackButton(
                icon: "goforward.10",
                press: .wiggle(.clockwise),
                trigger: skipGestureTrigger(for: .seekForward)
            ) {
                musicManager.seek(by: seekInterval)
            }
        case .shuffle:
            HoverButton(
                icon: "shuffle",
                iconColor: musicManager.isShuffled ? brandAccentColor : .white,
                scale: .medium
            ) {
                MusicManager.shared.toggleShuffle()
            }
        case .repeatMode:
            HoverButton(
                icon: repeatIcon,
                iconColor: repeatIconColor,
                scale: .medium
            ) {
                MusicManager.shared.toggleRepeat()
            }
        case .mediaOutput:
            MediaOutputPickerButton()
        case .airPlay:
            AirPlayPickerButton()
        case .lyrics:
            HoverButton(
                icon: enableLyrics ? "quote.bubble.fill" : "quote.bubble",
                iconColor: enableLyrics ? brandAccentColor : .white,
                scale: .medium
            ) {
                enableLyrics.toggle()
            }
        case .lyricsLayout:
            // Large lyrics row or the classic panel. Turns lyrics on as well
            // when they are off, since a layout of nothing is no answer.
            HoverButton(
                icon: lyricsLayout == .large ? "rectangle.split.3x1.fill" : "rectangle.split.3x1",
                iconColor: enableLyrics && lyricsLayout == .large ? brandAccentColor : .white,
                scale: .medium
            ) {
                if enableLyrics {
                    Defaults[.lyricsLayout] = lyricsLayout == .large ? .classic : .large
                } else {
                    withAnimation(.smooth) {
                        enableLyrics = true
                    }
                }
            }
            .help(lyricsLayout == .large ? "Switch to the classic lyrics panel" : "Switch to large lyrics")
        case .likeTrack:
            LikeTrackControl { presentation, toggle in
                HoverButton(
                    icon: presentation.iconName,
                    iconColor: presentation.isActive ? brandAccentColor : .white,
                    scale: .medium
                ) {
                    toggle()
                }
            }
        }
    }

    private struct SkipTrigger {
        let token: Int
        /// nil for the track buttons: the pulse advances the skip glyph rather
        /// than moving the button.
        let pressEffect: HoverButton.PressEffect?
    }

    private func playbackButton(
        icon: String,
        press: HoverButton.PressEffect?,
        trigger: SkipTrigger?,
        skipDirection: SkipTrackGlyph.Direction? = nil,
        action: @escaping () -> Void
    ) -> some View {
        HoverButton(
            icon: icon,
            scale: .medium,
            pressEffect: press,
            externalTriggerToken: trigger?.token,
            externalTriggerEffect: trigger?.pressEffect,
            skipDirection: skipDirection
        ) {
            action()
        }
    }

    private func skipGestureTrigger(for control: MusicControlButton) -> SkipTrigger? {
        guard let pulse = musicManager.skipGesturePulse else { return nil }

        switch control {
        case .trackBackward where pulse.behavior == .track && pulse.direction == .backward:
            return SkipTrigger(token: pulse.token, pressEffect: nil)
        case .trackForward where pulse.behavior == .track && pulse.direction == .forward:
            return SkipTrigger(token: pulse.token, pressEffect: nil)
        case .seekBackward where pulse.behavior == .tenSecond && pulse.direction == .backward:
            return SkipTrigger(token: pulse.token, pressEffect: .wiggle(.counterClockwise))
        case .seekForward where pulse.behavior == .tenSecond && pulse.direction == .forward:
            return SkipTrigger(token: pulse.token, pressEffect: .wiggle(.clockwise))
        default:
            return nil
        }
    }
}

// MARK: - Main View

struct NotchHomeView: View {
    @EnvironmentObject var vm: DynamicIslandViewModel
    @ObservedObject var webcamManager = WebcamManager.shared
    @ObservedObject var batteryModel = BatteryStatusViewModel.shared
    @ObservedObject var coordinator = DynamicIslandViewCoordinator.shared
    @ObservedObject private var extensionNotchExperienceManager = ExtensionNotchExperienceManager.shared
    @ObservedObject private var musicManager = MusicManager.shared
    @Default(.showStandardMediaControls) private var showStandardMediaControls
    @Default(.autoHideInactiveNotchMediaPlayer) private var autoHideInactiveNotchMediaPlayer
    @Default(.showCalendar) private var showCalendar
    @Default(.showCalendarBesideMusicPlayer) private var showCalendarBesideMusicPlayer
    @Default(.enableLyrics) private var enableLyrics
    @Default(.lyricsPanelWidth) private var lyricsPanelWidth
    @Default(.lyricsPanelOffset) private var lyricsPanelOffset
    /// From the view model, which changes it together with the notch size.
    private var lyricsLayout: LyricsLayoutStyle { vm.lyricsLayout }
    /// The layout the home view last settled on. Differs from `lyricsLayout`
    /// for as long as a change between them is running -- worked out in the
    /// same pass that swaps the layouts, so the parts appearing with the new
    /// one already know to wait.
    @State private var settledLyricsLayout: LyricsLayoutStyle?
    /// The progress bar is hovered or dragged.
    @State private var isProgressEngaged = false
    @State private var settleTask: Task<Void, Never>?
    @State private var showCalendarDeferred = false
    @State private var calendarSyncGeneration = 0
    let albumArtNamespace: Namespace.ID

    /// Whether the music player should actively display (enabled AND has real content).
    private var shouldShowMusicPlayer: Bool {
        showStandardMediaControls && (!autoHideInactiveNotchMediaPlayer || musicManager.hasActiveSession)
    }

    /// The calendar can be kept off the home view while the player is on it (#920).
    private var showsCalendarBesidePlayer: Bool {
        showCalendar && showCalendarBesideMusicPlayer
    }

    /// Lyrics get a row of their own: the compact player, the lyrics panel and,
    /// when it sits beside the player, the calendar. Mirrors `lyricsRowActive()`.
    private var shouldShowSideLyrics: Bool {
        shouldShowMusicPlayer && enableLyrics && lyricsLayout == .large
    }

    /// The classic layout: a lyrics panel beside the standard player, unless
    /// the calendar is using that space -- then lyrics drop to one line under
    /// the artist name. Mirrors `classicSideLyricsActive()`.
    private var shouldShowClassicSideLyrics: Bool {
        shouldShowMusicPlayer && enableLyrics && lyricsLayout == .classic && !showsCalendarBesidePlayer
    }

    private var showsCalendarInLyricsRow: Bool {
        showsCalendarBesidePlayer && showCalendarDeferred
    }
    
    var body: some View {
        Group {
            if !coordinator.firstLaunch {
                mainContent
                    .onAppear {
                        syncCalendarDeferred()
                    }
                    .onChange(of: showCalendar) { _, newValue in
                        syncCalendarDeferred()
                    }
            }
        }
        .transition(.opacity)
    }

    private func syncCalendarDeferred() {
        guard showCalendar else {
            showCalendarDeferred = false
            calendarSyncGeneration &+= 1
            return
        }
        let generation = calendarSyncGeneration
        DispatchQueue.main.async {
            if generation == calendarSyncGeneration {
                showCalendarDeferred = true
            }
        }
    }

    private var isMorphingLyricsLayout: Bool {
        settledLyricsLayout.map { $0 != lyricsLayout } ?? false
    }

    private var mainContent: some View {
        // One container, not a `Group`: modifiers on a `Group` apply to each
        // of its children, so the entrance transition below -- the fade and
        // slide from the top for when the home view appears -- also ran on
        // the outgoing and incoming layout every time the lyrics layout
        // changed, sliding one off and the other in instead of letting their
        // shared parts move into place.
        ZStack {
            if Defaults[.enableMinimalisticUI] {
                if let overridePayload = minimalisticOverridePayload {
                    ExtensionMinimalisticExperienceView(
                        payload: overridePayload,
                        albumArtNamespace: albumArtNamespace
                    )
                } else {
                    MinimalisticMusicPlayerView(albumArtNamespace: albumArtNamespace)
                }
            } else if shouldShowSideLyrics {
                sideLyricsContent
                    .transition(LyricsLayoutMotion.swap)
            } else if shouldShowClassicSideLyrics {
                classicSideLyricsContent
                    .transition(LyricsLayoutMotion.swap)
            } else {
                standardHomeContent
                    .transition(LyricsLayoutMotion.swap)
            }
        }
        // The artwork, track info and progress bar, drawn into whichever
        // layout's slots are showing -- one set of views throughout.
        .overlayPreferenceValue(LyricsHeroSlotsKey.self) { slots in
            GeometryReader { proxy in
                LyricsHeroLayer(
                    rects: slots.mapValues { proxy[$0] },
                    style: shouldShowSideLyrics ? .large : .classic,
                    isMorphing: isMorphingLyricsLayout,
                    albumArtNamespace: albumArtNamespace,
                    isProgressEngaged: $isProgressEngaged
                )
            }
        }
        .environment(\.lyricsProgressEngaged, isProgressEngaged)
        // Switching between the large and the classic lyrics layout morphs the
        // parts they share (see `LyricsHero`, `LyricsLayoutMotion`).
        .animation(LyricsLayoutMotion.morph, value: lyricsLayout)
        .environment(\.lyricsLayoutMorphing, isMorphingLyricsLayout)
        .onAppear {
            settledLyricsLayout = lyricsLayout
        }
        .onChange(of: lyricsLayout) { _, layout in
            settleTask?.cancel()
            settleTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(LyricsLayoutMotion.morphDuration))
                guard !Task.isCancelled else { return }
                settledLyricsLayout = layout
            }
        }

        .transition(.opacity.animation(.smooth.speed(0.9))
            .combined(with: .move(edge: .top)))
        .blur(radius: vm.notchState == .closed ? 30 : 0)
        .padding(Defaults[.enableMinimalisticUI] ? 0 : 8) //Putting the main padding for home view here for consistency
    }

    /// The home view without a lyrics row: the standard player with the
    /// calendar and the mirror beside it as they are enabled -- which is also
    /// the classic layout while the calendar sits beside the player.
    private var standardHomeContent: some View {
        HStack(alignment: .top, spacing: SideLyricsLayout.hStackSpacing) {
            // Normal mode: Show full music player with optional calendar and webcam
            if shouldShowMusicPlayer {
                MusicPlayerView(albumArtNamespace: albumArtNamespace)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if showCalendar && showCalendarDeferred
                && (!shouldShowMusicPlayer || showCalendarBesideMusicPlayer) {
                Group {
                    if shouldShowMusicPlayer {
                        CalendarView()
                            .lyricsHero(.calendar, in: albumArtNamespace)
                    } else {
                        StandaloneCalendarView()
                    }
                }
                .frame(
                    maxWidth: sharesRowWithPlayerAndMirror ? HomeWidgetsLayout.calendarWidth : .infinity,
                    alignment: .leading
                )
                .onHover { isHovering in
                    vm.isHoveringCalendar = isHovering
                }
                .environmentObject(vm)
            }

            if mirrorIsVisible {
                if sharesRowWithPlayerAndMirror {
                    cameraPreview
                        .frame(width: HomeWidgetsLayout.mirrorWidth)
                } else {
                    cameraPreview
                }
            }
        }
    }

    /// The compact player keeps a fixed column and the lyrics panel its
    /// configured width; the last column in the row takes any spare width
    /// (the calendar, else the mirror, else the lyrics panel).
    private var sideLyricsContent: some View {
        HStack(alignment: .top, spacing: SideLyricsLayout.hStackSpacing) {
            CompactMusicPlayerView(albumArtNamespace: albumArtNamespace)
                .frame(width: SideLyricsLayout.compactPlayerWidth)

            LyricsSidePanelView()
                .revealAfterLayoutMorph()
                .frame(
                    minWidth: max(0, lyricsPanelWidth),
                    maxWidth: lyricsPanelTakesSpareWidth ? .infinity : max(0, lyricsPanelWidth),
                    alignment: .topLeading
                )
                // The offset moves the lyrics without moving their frame, so
                // room is made on whichever side they move towards: the
                // calendar or the mirror after them never ends up underneath.
                .padding(.leading, max(0, -lyricsPanelOffset))
                .padding(.trailing, max(0, lyricsPanelOffset))
                .offset(x: lyricsPanelOffset)

            if showsCalendarInLyricsRow {
                CalendarView()
                    .lyricsHero(.calendar, in: albumArtNamespace)
                    .frame(minWidth: HomeWidgetsLayout.calendarWidth, maxWidth: .infinity, alignment: .leading)
                    .onHover { isHovering in
                        vm.isHoveringCalendar = isHovering
                    }
                    .environmentObject(vm)
            }

            if mirrorIsVisible {
                if showsCalendarInLyricsRow {
                    cameraPreview
                        .frame(width: HomeWidgetsLayout.mirrorWidth)
                } else {
                    cameraPreview
                        .frame(minWidth: SideLyricsLayout.minimumMirrorWidth, maxWidth: .infinity)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// The classic layout's row: the standard player, the lyrics panel at its
    /// configured width and offset, and the mirror.
    private var classicSideLyricsContent: some View {
        HStack(alignment: .top, spacing: SideLyricsLayout.hStackSpacing) {
            MusicPlayerView(albumArtNamespace: albumArtNamespace)
                .frame(minWidth: SideLyricsLayout.minimumPlayerWidth, maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)

            LyricsSidePanelView(style: .classic)
                .revealAfterLayoutMorph()
                .frame(width: max(0, lyricsPanelWidth), alignment: .topLeading)
                // The offset moves the panel without moving its frame, so it
                // keeps that much room on the side it moves towards.
                .padding(.leading, max(0, -lyricsPanelOffset))
                .padding(.trailing, max(0, lyricsPanelOffset))
                .offset(x: lyricsPanelOffset)

            if mirrorIsVisible {
                cameraPreview
                    .frame(minWidth: SideLyricsLayout.minimumMirrorWidth, maxWidth: .infinity)
            }
        }
    }

    private var lyricsPanelTakesSpareWidth: Bool {
        !showsCalendarInLyricsRow && !mirrorIsVisible
    }

    /// The player, the calendar and the mirror all share the row, so the calendar
    /// and the mirror keep fixed columns and the player takes the rest (#447).
    private var sharesRowWithPlayerAndMirror: Bool {
        shouldShowMusicPlayer && showsCalendarBesidePlayer && mirrorIsVisible
    }

    private var mirrorIsVisible: Bool {
        Defaults[.showMirror] && webcamManager.cameraAvailable && vm.notchState == .open
    }

    private var cameraPreview: some View {
        CameraPreviewView(webcamManager: webcamManager)
            .scaledToFit()
            .opacity(vm.notchState == .closed ? 0 : 1)
            .blur(radius: vm.notchState == .closed ? 20 : 0)
    }

    private var minimalisticOverridePayload: ExtensionNotchExperiencePayload? {
        extensionNotchExperienceManager.minimalisticReplacementPayload()
    }
}

struct MusicSliderView: View {
    @Binding var sliderValue: Double
    @Binding var duration: Double
    @Binding var lastDragged: Date
    var color: NSColor
    @Binding var dragging: Bool
    let currentDate: Date
    let timestampDate: Date
    let elapsedTime: Double
    let playbackRate: Double
    let isPlaying: Bool
    let isLiveStream: Bool
    var onValueChange: (Double) -> Void
    var labelLayout: TimeLabelLayout = .stacked
    var trailingLabel: TrailingLabel = .duration
    var restingTrackHeight: CGFloat = 8
    var draggingTrackHeight: CGFloat = 14
    /// When set, bypasses Defaults[.sliderColor] (used by lock screen appearance).
    var tintOverride: Color? = nil
    /// Greys the track out until it is reached for, the way Apple's transport
    /// sliders do. Opt-in: the notch's own slider is meant to carry the album
    /// colour at rest.
    var desaturatesWhenIdle: Bool = false

    enum TimeLabelLayout {
        case stacked
        case inline
    }

    enum TrailingLabel {
        case duration
        case remaining
    }

    var body: some View {
        Group {
            if isLiveStream {
                liveStreamView
            } else {
                switch labelLayout {
                case .stacked:
                    stackedContent
                case .inline:
                    inlineContent
                }
            }
        }
        .onAppear {
            guard !isLiveStream else { return }
            guard !dragging else { return }
            setSliderValueWithoutAnimation(MusicManager.shared.estimatedPlaybackPosition())
        }
        .onChange(of: currentDate) { newDate in
            guard !isLiveStream else { return }
            guard !dragging, timestampDate.timeIntervalSince(lastDragged) > -1 else { return }
            setSliderValueWithoutAnimation(MusicManager.shared.estimatedPlaybackPosition(at: newDate))
        }
        .onChange(of: isPlaying) { _, playing in
            // Snap slider to the exact position when music pauses so
            // the in-flight animation doesn't coast past the true value.
            if !playing {
                sliderValue = MusicManager.shared.estimatedPlaybackPosition()
            }
        }
        .onChange(of: isLiveStream) { isLive in
            if isLive {
                sliderValue = 0
            }
        }
    }

    private func setSliderValueWithoutAnimation(_ value: Double) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            sliderValue = value
        }
    }

    private var stackedContent: some View {
        VStack(spacing: 6) {
            sliderCore
                .frame(height: sliderFrameHeight)

            HStack {
                Text(Self.timeString(from: sliderValue))
                Spacer()
                Text(trailingTimeText)
            }
            .fontWeight(.medium)
            .foregroundColor(timeLabelColor)
            .font(.system(size: 11, weight: .medium, design: .default).monospacedDigit())
        }
    }

    private var inlineContent: some View {
        HStack(spacing: 6) {
            Text(Self.timeString(from: sliderValue))
                .font(inlineLabelFont)
                .foregroundColor(timeLabelColor)
                .frame(width: 36, alignment: .leading)

            sliderCore
                .frame(height: sliderFrameHeight)
                .frame(maxWidth: .infinity)

            Text(trailingTimeText)
                .font(inlineLabelFont)
                .foregroundColor(timeLabelColor)
                .frame(width: 42, alignment: .trailing)
        }
    }

    @ViewBuilder
    private var liveStreamView: some View {
        switch labelLayout {
        case .stacked:
            LiveStreamProgressIndicator(tint: sliderTint)
                .frame(maxWidth: .infinity)
                .frame(height: sliderFrameHeight)
                
        case .inline:
            HStack(spacing: 6) {
                Spacer()
                    .frame(width: 36)
                LiveStreamProgressIndicator(tint: sliderTint)
                    .frame(maxWidth: .infinity)
                    .frame(height: sliderFrameHeight)

                Spacer()
                    .frame(width: 42)
            }
        }
    }

    @ViewBuilder
    private var sliderCore: some View {
        if hasUsableDuration {
            CustomSlider(
                value: $sliderValue,
                range: 0 ... duration,
                color: sliderTint,
                dragging: $dragging,
                lastDragged: $lastDragged,
                onValueChange: onValueChange,
                restingTrackHeight: restingTrackHeight,
                draggingTrackHeight: draggingTrackHeight,
                desaturatesWhenIdle: desaturatesWhenIdle
            )
        } else {
            // Non-interactive fallback matching CustomSlider's idle appearance:
            // gray track + colored fill at current estimated position. No seeking
            // allowed until hasUsableDuration becomes true.
            // Use estimated playback position and a surrogate duration so the
            // fill renders meaningfully even before the real duration arrives.
            let estimatedPosition: Double = {
                guard isPlaying else { return min(elapsedTime, duration) }
                let timeDifference = currentDate.timeIntervalSince(timestampDate)
                let estimated = elapsedTime + (timeDifference * playbackRate)
                return min(max(0, estimated), duration)
            }()
            let surrogateDuration = max(1, estimatedPosition * 2, elapsedTime * 2)
            let progress = surrogateDuration > 0 ? min(max(estimatedPosition / surrogateDuration, 0), 1) : 0
            GeometryReader { geometry in
                let width = geometry.size.width
                let trackHeight = restingTrackHeight
                let filledWidth = max(1, width) * progress
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(.gray.opacity(0.3))
                        .frame(height: trackHeight)
                        .cornerRadius(trackHeight / 2)
                        .transaction { $0.disablesAnimations = true }
                    Rectangle()
                        .fill(sliderTint)
                        .frame(width: filledWidth, height: trackHeight)
                        .cornerRadius(trackHeight / 2)
                        .transaction { $0.disablesAnimations = true }
                }
            }
            .frame(height: restingTrackHeight)
        }
    }

    private var sliderTint: Color {
        if let tintOverride {
            return tintOverride
        }
        switch Defaults[.sliderColor] {
        case .albumArt:
            return Color(nsColor: color).ensureMinimumBrightness(factor: 0.6)
        case .accent:
            return .accentColor
        case .white:
            return .white
        }
    }

    private var timeLabelColor: Color {
        if let tintOverride {
            return tintOverride
        }
        return Defaults[.playerColorTinting]
            ? Color(nsColor: color).ensureMinimumBrightness(factor: 0.6)
            : .gray
    }

    /// Whether the reported duration is one a track could actually have.
    ///
    /// Senders do not always report a usable one — a live stream has none to
    /// give, and some hand back a sentinel or an epoch timestamp instead. The
    /// remaining-time label subtracts the position from it and formats the
    /// result as hours, so an epoch came out on screen as `-1732919508:00:54`.
    /// A day is well past any track and well short of those.
    private var hasUsableDuration: Bool {
        Self.isUsableDuration(duration)
    }

    static func isUsableDuration(_ duration: Double) -> Bool {
        duration.isFinite && duration > 0 && duration <= 24 * 60 * 60
    }

    /// Shown in place of a time there is no sensible value for, rather than a
    /// formatted impossibility.
    static let unknownTime = "--:--"

    private var trailingTimeText: String {
        guard hasUsableDuration else { return Self.unknownTime }

        switch trailingLabel {
        case .duration:
            return Self.timeString(from: duration)
        case .remaining:
            // A position that is not a position cannot be subtracted from
            // anything, and a negative one would inflate what is left rather
            // than reduce it.
            guard sliderValue.isFinite, sliderValue >= 0 else { return Self.unknownTime }

            let remaining = Self.timeString(from: max(duration - sliderValue, 0))
            // The minus belongs to a time, not to the absence of one: prefixing
            // it unconditionally turned --:-- into ---:--.
            return remaining == Self.unknownTime ? remaining : "-" + remaining
        }
    }

    private var inlineLabelFont: Font {
        .system(size: 11, weight: .medium, design: .default).monospacedDigit()
    }

    private var sliderFrameHeight: CGFloat {
        max(restingTrackHeight, draggingTrackHeight)
    }

    static func timeString(from seconds: Double) -> String {
        // Int(_:) traps on a value too large to represent, and NaN has no
        // meaning here either; neither belongs on screen as a time.
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else {
            return Self.unknownTime
        }

        let totalMinutes = Int(seconds) / 60
        let remainingSeconds = Int(seconds) % 60
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainingSeconds)
        } else {
            return String(format: "%d:%02d", minutes, remainingSeconds)
        }
    }

}


struct CustomSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var color: Color = .white
    @Binding var dragging: Bool
    @Binding var lastDragged: Date
    var onValueChange: ((Double) -> Void)?
    var thumbSize: CGFloat = 12
    var restingTrackHeight: CGFloat = 8
    var draggingTrackHeight: CGFloat = 14
    /// See `MusicSliderView.desaturatesWhenIdle`.
    var desaturatesWhenIdle: Bool = false
    
    @State private var isHovering: Bool = false
    @Default(.enableRealTimeWaveform) var enableRealTimeWaveform
    @Default(.enableWaveformScrubber) var enableWaveformScrubber

    private var isEngaged: Bool { dragging || isHovering }

    private var trackSaturation: Double {
        desaturatesWhenIdle && !isEngaged ? 0 : 1
    }

    private var trackOpacity: Double {
        guard desaturatesWhenIdle else { return 1 }
        return isEngaged ? 1 : 0.82
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let trackHeight = CGFloat(dragging ? draggingTrackHeight : restingTrackHeight)
            let rangeSpan = range.upperBound - range.lowerBound

            let progress = rangeSpan == .zero ? 0 : (value - range.lowerBound) / rangeSpan
            let filledTrackWidth = min(max(progress, 0), 1) * max(1, width)
            
            let showScrubber = isHovering && enableRealTimeWaveform && enableWaveformScrubber

            ZStack(alignment: .bottomLeading) {
                // Background track
                if showScrubber {
                    RealTimeWaveformScrubberView(
                        color: color,
                        secondaryColor: Defaults[.coloredSpectrogram] ? Color(nsColor: MusicManager.shared.secondaryColor) : nil,
                        progress: progress,
                        minHeight: trackHeight
                    )
                    .frame(height: trackHeight * 3.5)
                    .offset(y: trackHeight * 0.2)
                    .transaction { $0.disablesAnimations = true }
                } else {
                    Rectangle()
                        .fill(.gray.opacity(0.3))
                        .frame(height: trackHeight)
                        .cornerRadius(trackHeight / 2)
                        .transaction { $0.disablesAnimations = true }
                }

                // Filled track
                if !showScrubber {
                    Rectangle()
                        .fill(color)
                        .frame(width: filledTrackWidth, height: trackHeight)
                        .cornerRadius(trackHeight / 2)
                        .transaction { $0.disablesAnimations = true }
                }
            }
            // The track swells from its middle, so it grows into the space
            // above and below equally instead of climbing off the baseline --
            // which is also what leaves it level with the times beside it.
            // The waveform scrubber is the exception: it is 3.5x the track and
            // is drawn to rise out of the bar, so it stays bottom-anchored.
            .frame(
                height: max(restingTrackHeight, draggingTrackHeight),
                alignment: showScrubber ? .bottom : .center
            )
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        withAnimation {
                            dragging = true
                        }
                        let newValue = range.lowerBound + Double(gesture.location.x / width) * rangeSpan
                        value = min(max(newValue, range.lowerBound), range.upperBound)
                    }
                    .onEnded { _ in
                        onValueChange?(value)
                        dragging = false
                        lastDragged = Date()
                    }
            )
            .saturation(trackSaturation)
            // Kept well above the volume bar's resting brightness: a seek bar
            // that fades as far as that one reads as disabled rather than idle.
            .opacity(trackOpacity)
            .animation(.easeOut(duration: 0.2), value: trackSaturation)
            .animation(.easeOut(duration: 0.2), value: trackOpacity)
            .animation(.bouncy.speed(1.4), value: dragging)
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.2)) {
                    isHovering = hovering
                }
            }
        }
    }
}

private struct MediaOutputPickerButton: View {
    @ObservedObject private var routeManager = AudioRouteManager.shared
    @StateObject private var volumeModel = MediaOutputVolumeViewModel()
    @State private var isPopoverPresented = false
    @State private var popoverToken = UUID()
    @EnvironmentObject private var vm: DynamicIslandViewModel

    var body: some View {
        HoverButton(icon: buttonIcon, iconColor: .white, scale: .medium) {
            isPopoverPresented.toggle()
            if isPopoverPresented {
                routeManager.refreshDevices()
            }
        }
        .accessibilityLabel("Media output")
        .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
            MediaOutputSelectorPopover(
                routeManager: routeManager,
                volumeModel: volumeModel,
                onHoverChanged: { _ in }
            ) {
                isPopoverPresented = false
                updatePopoverActivity()
            }
        }
        .onAppear {
            routeManager.refreshDevices()
        }
        .onChange(of: isPopoverPresented) { _, _ in
            updatePopoverActivity()
        }
        .onDisappear {
            vm.setMediaOutputPopoverActive(false, token: popoverToken)
        }
    }

    private var buttonIcon: String {
        routeManager.activeDevice?.iconName ?? "speaker.wave.2"
    }

    /// Reports whether this picker's popover is open, so the notch knows not to
    /// auto-close while it is.
    ///
    /// Keyed by a token unique to this presenter: several pickers can exist at
    /// once and the notch has to stay open while *any* of them is showing, so
    /// the view model tracks a set of open popovers rather than one flag that
    /// the second picker to close would clear on behalf of the first.
    private func updatePopoverActivity() {
        // Presentation alone, deliberately. Also requiring the pointer to be over
        // the popover raced the notch's own hover tracking: the popover is a
        // separate window, so moving into it reads as leaving the notch, and any
        // moment before the popover reported the pointer let the auto-close timer
        // shut the notch and take the popover with it. This is what the stats,
        // timer and clipboard popovers already do.
        vm.setMediaOutputPopoverActive(isPopoverPresented, token: popoverToken)
    }
}

private struct AirPlayPickerButton: View {
    @ObservedObject private var musicManager = MusicManager.shared
    @ObservedObject private var airPlayManager = AppleMusicAirPlayManager.shared
    @State private var isPopoverPresented = false
    @State private var popoverToken = UUID()
    @EnvironmentObject private var vm: DynamicIslandViewModel

    private var isAppleMusicActive: Bool {
        musicManager.bundleIdentifier == "com.apple.Music"
    }

    var body: some View {
        HoverButton(icon: "airplayaudio", iconColor: .white, scale: .medium) {
            isPopoverPresented.toggle()
            if isPopoverPresented {
                Task { await airPlayManager.refreshDevices() }
            }
        }
        .accessibilityLabel("AirPlay")
        .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
            AirPlaySelectorPopover(
                airPlayManager: airPlayManager,
                onHoverChanged: { _ in }
            ) {
                isPopoverPresented = false
                updatePopoverActivity()
            }
        }
        .onAppear {
            if isAppleMusicActive {
                Task { await airPlayManager.refreshDevices() }
            }
        }
        .onChange(of: isPopoverPresented) { _, _ in
            updatePopoverActivity()
        }
        .onChange(of: musicManager.bundleIdentifier) { _, newBundle in
            if newBundle == "com.apple.Music" {
                Task { await airPlayManager.refreshDevices() }
            }
        }
        .onDisappear {
            vm.setMediaOutputPopoverActive(false, token: popoverToken)
        }
    }

    /// Reports whether this picker's popover is open, so the notch knows not to
    /// auto-close while it is.
    ///
    /// Keyed by a token unique to this presenter: several pickers can exist at
    /// once and the notch has to stay open while *any* of them is showing, so
    /// the view model tracks a set of open popovers rather than one flag that
    /// the second picker to close would clear on behalf of the first.
    private func updatePopoverActivity() {
        // Presentation alone, deliberately. Also requiring the pointer to be over
        // the popover raced the notch's own hover tracking: the popover is a
        // separate window, so moving into it reads as leaving the notch, and any
        // moment before the popover reported the pointer let the auto-close timer
        // shut the notch and take the popover with it. This is what the stats,
        // timer and clipboard popovers already do.
        vm.setMediaOutputPopoverActive(isPopoverPresented, token: popoverToken)
    }
}

struct MediaOutputSelectorPopover: View {
    @ObservedObject var routeManager: AudioRouteManager
    @ObservedObject var volumeModel: MediaOutputVolumeViewModel
    var onHoverChanged: (Bool) -> Void
    var dismiss: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            volumeSection
            Divider()
            devicesSection
        }
        .frame(width: 240)
        .padding(16)
        .onHover { hovering in
            onHoverChanged(hovering)
        }
        .onDisappear {
            onHoverChanged(false)
        }
    }

    private var volumeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button {
                    volumeModel.toggleMute()
                } label: {
                    // Half the chip, which is about where Apple puts a glyph
                    // inside a circular one. At 18pt the speaker's waves ran
                    // right up against the edge of the circle.
                    Image(systemName: volumeIconName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.primary)
                        .frame(width: 28, height: 28)
                        .background(
                            Circle()
                                .fill(Color.secondary.opacity(0.18))
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)

                Slider(
                    value: Binding(
                        get: { Double(volumeModel.level) },
                        set: { newValue in
                            volumeModel.setVolume(Float(newValue))
                        }
                    ),
                    in: 0 ... 1
                )
                .tint(.accentColor)
            }

            HStack {
                Text("Output volume")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Text(volumePercentage)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Output devices")
                .font(.caption)
                .foregroundColor(.secondary)

            if routeManager.devices.isEmpty {
                Text("No audio outputs available")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(routeManager.devices) { device in
                            Button {
                                routeManager.select(device: device)
                                dismiss()
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: device.iconName)
                                        .font(.system(size: 14, weight: .medium))
                                    Text(device.name)
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                    if device.id == routeManager.activeDeviceID {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 12, weight: .bold))
                                    }
                                }
                                .padding(.vertical, 6)
                                .padding(.horizontal, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(device.id == routeManager.activeDeviceID ? Color.primary.opacity(0.12) : .clear)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 240)
            }
        }
    }

    private var volumeIconName: String {
        if volumeModel.isMuted || volumeModel.level <= 0.001 {
            return "speaker.slash.fill"
        } else if volumeModel.level < 0.33 {
            return "speaker.wave.1.fill"
        } else if volumeModel.level < 0.66 {
            return "speaker.wave.2.fill"
        }
        return "speaker.wave.3.fill"
    }

    private var volumePercentage: String {
        "\(Int(round(volumeModel.level * 100)))%"
    }
}

struct AirPlaySelectorPopover: View {
    @ObservedObject var airPlayManager: AppleMusicAirPlayManager
    var onHoverChanged: (Bool) -> Void
    var dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("AirPlay")
                .font(.caption)
                .foregroundColor(.secondary)

            if airPlayManager.devices.isEmpty {
                Text("No AirPlay devices found")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(airPlayManager.devices) { device in
                            VStack(spacing: 4) {
                                Button {
                                    Task { await airPlayManager.toggleDevice(device) }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: device.iconName)
                                            .font(.system(size: 14, weight: .medium))
                                        Text(device.name)
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                        Spacer()
                                        if device.isSelected {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 12, weight: .bold))
                                        }
                                    }
                                    .padding(.vertical, 6)
                                    .padding(.horizontal, 8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(device.isSelected ? Color.primary.opacity(0.12) : .clear)
                                    )
                                }
                                .buttonStyle(.plain)

                                if device.isSelected {
                                    AirPlayVolumeSlider(
                                        airPlayManager: airPlayManager,
                                        deviceID: device.id
                                    )
                                    .padding(.horizontal, 8)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 300)
            }
        }
        .frame(width: 240)
        .padding(16)
        .onHover { hovering in
            onHoverChanged(hovering)
        }
        .onDisappear {
            onHoverChanged(false)
        }
    }
}

/// Local @State slider decoupled from the manager's @Published state.
/// This prevents SwiftUI from resetting the slider position when other
/// published properties on the manager change during a drag.
struct AirPlayVolumeSlider: View {
    @ObservedObject var airPlayManager: AppleMusicAirPlayManager
    let deviceID: String

    @State private var sliderValue: Double = 0
    @State private var isSyncing = false

    var body: some View {
        Slider(value: $sliderValue, in: 0...100)
            .tint(.accentColor)
            .onAppear {
                isSyncing = true
                sliderValue = Double(airPlayManager.currentVolume(for: deviceID))
                isSyncing = false
            }
            .onChange(of: sliderValue) { _, newValue in
                guard !isSyncing else { return }
                airPlayManager.setVolume(Int(newValue), for: deviceID)
            }
    }
}

final class MediaOutputVolumeViewModel: ObservableObject {
    @Published var level: Float
    @Published var isMuted: Bool

    private let controller: SystemVolumeController
    private var cancellables: Set<AnyCancellable> = []

    init(controller: SystemVolumeController = .shared) {
        self.controller = controller
        controller.start()
        level = controller.currentVolume
        isMuted = controller.isMuted

        NotificationCenter.default.publisher(for: .systemVolumeDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                guard let self,
                      let value = notification.userInfo?["value"] as? Float,
                      let muted = notification.userInfo?["muted"] as? Bool else { return }
                self.level = value
                self.isMuted = muted
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .systemAudioRouteDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncFromController()
            }
            .store(in: &cancellables)
    }

    /// How long the volume HUD stays suppressed after a change made from one of
    /// our own controls. Refreshed on every change, so a drag holds it off until
    /// shortly after the last movement.
    private static let ownControlHUDSuppression: TimeInterval = 1.5

    func setVolume(_ value: Float) {
        // The user is already looking at a volume control. Letting the change
        // raise the notch's volume HUD puts a second slider on screen and swaps
        // out the content this one is anchored to, tearing the popover down
        // mid-drag -- which is why the slider could not be dragged at all.
        HUDSuppressionCoordinator.shared.suppressVolumeHUD(for: Self.ownControlHUDSuppression)
        level = value
        if value > 0 {
            isMuted = false
        }
        controller.setVolume(value)
    }

    func toggleMute() {
        HUDSuppressionCoordinator.shared.suppressVolumeHUD(for: Self.ownControlHUDSuppression)
        isMuted.toggle()
        controller.toggleMute()
    }

    private func syncFromController() {
        level = controller.currentVolume
        isMuted = controller.isMuted
    }
}

#Preview {
    NotchHomeView(
        albumArtNamespace: Namespace().wrappedValue
    )
    .environmentObject(DynamicIslandViewModel())
}
