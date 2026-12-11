/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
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

import AppKit
import ImageIO
import Lottie
import LottieUI
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Decoded frames

/// The frames of an image file, decoded small enough for the notch.
/// A still image is one frame; a GIF, APNG or animated WebP is several.
final class IdleImageFrames {
    let images: [CGImage]
    /// Seconds each frame stays on screen, one entry per image.
    let durations: [Double]

    var totalDuration: Double { durations.reduce(0, +) }
    var isAnimated: Bool { images.count > 1 }

    init(images: [CGImage], durations: [Double]) {
        self.images = images
        self.durations = durations
    }

    /// The idle slot is a few dozen points wide, so frames are decoded no
    /// larger than this many pixels on their long side.
    static let maxPixelSize = 256
    /// Longer animations are thinned to this many frames to bound memory.
    static let maxFrameCount = 300
    /// Used when a frame carries no delay, or one too short to be meant.
    static let fallbackFrameDuration = 0.1

    private static let cache: NSCache<NSString, IdleImageFrames> = {
        let cache = NSCache<NSString, IdleImageFrames>()
        cache.countLimit = 4
        return cache
    }()

    /// Whether `url` points at an image this view can show.
    static func isSupportedImage(_ url: URL) -> Bool {
        guard url.isFileURL,
              let type = UTType(filenameExtension: url.pathExtension.lowercased())
        else { return false }
        return type.conforms(to: .image)
    }

    /// Decodes `url`, reusing the last result while the file is unchanged.
    static func load(from url: URL) -> IdleImageFrames? {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate?.timeIntervalSince1970 ?? 0
        let key = "\(url.path)|\(modified)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let frames = decode(url) else { return nil }
        cache.setObject(frames, forKey: key)
        return frames
    }

    private static func decode(_ url: URL) -> IdleImageFrames? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]

        // A file can hold several images without being an animation (the
        // pages of a TIFF, the sizes of an icon). Those show one image.
        guard count > 1, isAnimation(source) else {
            let primary = CGImageSourceGetPrimaryImageIndex(source)
            let index = primary < count ? primary : 0
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, thumbnailOptions as CFDictionary) else {
                return nil
            }
            return IdleImageFrames(images: [image], durations: [fallbackFrameDuration])
        }

        // Keep every `step`-th frame; a kept frame absorbs the time of the
        // ones dropped after it, so the animation runs at its own pace.
        let step = max(1, Int((Double(count) / Double(maxFrameCount)).rounded(.up)))
        var images: [CGImage] = []
        var durations: [Double] = []
        var index = 0
        while index < count {
            let end = min(index + step, count)
            if let image = CGImageSourceCreateThumbnailAtIndex(source, index, thumbnailOptions as CFDictionary) {
                images.append(image)
                durations.append((index..<end).reduce(0) { $0 + frameDuration(source, at: $1) })
            }
            index = end
        }

        guard !images.isEmpty else { return nil }
        return IdleImageFrames(images: images, durations: durations)
    }

    /// Whether the file's images are the frames of an animation.
    private static func isAnimation(_ source: CGImageSource) -> Bool {
        if let type = CGImageSourceGetType(source), UTType(type as String) == .gif { return true }
        return (0..<CGImageSourceGetCount(source)).contains { animationDelay(source, at: $0) != nil }
    }

    private static func frameDuration(_ source: CGImageSource, at index: Int) -> Double {
        // Browsers treat near-zero delays as 100 ms; so do we.
        guard let delay = animationDelay(source, at: index), delay >= 0.02 else { return fallbackFrameDuration }
        return delay
    }

    /// The delay a frame asks for, or nil when it carries no animation timing.
    private static func animationDelay(_ source: CGImageSource, at index: Int) -> Double? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else {
            return nil
        }
        let candidates: [(dictionary: CFString, unclamped: CFString, clamped: CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
            (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime),
        ]
        for candidate in candidates {
            guard let dictionary = properties[candidate.dictionary] as? [CFString: Any] else { continue }
            if let delay = (dictionary[candidate.unclamped] as? Double) ?? (dictionary[candidate.clamped] as? Double) {
                return delay
            }
        }
        return nil
    }
}

// MARK: - Image view

/// Shows a still image, or plays an animated one, scaled to fit.
struct IdleImageAnimationView: NSViewRepresentable {
    let url: URL
    var speed: CGFloat = 1.0
    var loopMode: AnimationLoopMode = .loop

    func makeNSView(context: Context) -> IdleImageLayerView {
        let view = IdleImageLayerView()
        view.configure(url: url, speed: speed, loopMode: loopMode)
        return view
    }

    func updateNSView(_ view: IdleImageLayerView, context: Context) {
        view.configure(url: url, speed: speed, loopMode: loopMode)
    }
}

final class IdleImageLayerView: NSView {
    private static let animationKey = "idleImageFrames"

    private var url: URL?
    private var speed: CGFloat = 1.0
    private var loopMode: AnimationLoopMode = .loop
    private var frames: IdleImageFrames?
    private var loadToken = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspect
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // Let SwiftUI's frame decide the size instead of the image's own.
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    func configure(url: URL, speed: CGFloat, loopMode: AnimationLoopMode) {
        let urlChanged = url != self.url
        let playbackChanged = speed != self.speed || loopMode != self.loopMode
        self.url = url
        self.speed = speed
        self.loopMode = loopMode

        if urlChanged {
            reload()
        } else if playbackChanged {
            applyFrames()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Core Animation drops a layer's animations when it leaves a window.
        if window != nil { applyFrames() }
    }

    private func reload() {
        guard let url else { return }
        loadToken += 1
        let token = loadToken
        frames = nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let loaded = IdleImageFrames.load(from: url)
            DispatchQueue.main.async {
                guard let self, token == self.loadToken else { return }
                self.frames = loaded
                self.applyFrames()
            }
        }
    }

    private func applyFrames() {
        guard let layer else { return }
        layer.removeAnimation(forKey: Self.animationKey)
        guard let frames, let first = frames.images.first else {
            layer.contents = nil
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = loopMode == .playOnce ? frames.images.last : first
        CATransaction.commit()

        guard frames.isAnimated, frames.totalDuration > 0, speed > 0 else { return }

        // Discrete keyframes need one more key time than values: the times
        // at which each frame starts, then 1 for the end of the last one.
        var keyTimes: [NSNumber] = [0]
        var elapsed = 0.0
        for duration in frames.durations {
            elapsed += duration
            keyTimes.append(NSNumber(value: min(1, elapsed / frames.totalDuration)))
        }
        keyTimes[keyTimes.count - 1] = 1

        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = frames.images
        animation.keyTimes = keyTimes
        animation.calculationMode = .discrete
        animation.duration = frames.totalDuration
        animation.speed = Float(speed)
        animation.isRemovedOnCompletion = false
        switch loopMode {
        case .loop:
            animation.repeatCount = .infinity
        case .playOnce:
            animation.repeatCount = 1
            animation.fillMode = .forwards
        case .autoReverse:
            animation.autoreverses = true
            animation.repeatCount = .infinity
        }
        layer.add(animation, forKey: Self.animationKey)
    }
}

// MARK: - Any idle animation source

/// Plays an idle animation whatever its source: a Lottie file, a Lottie URL
/// or an image file. Callers size and position it themselves.
struct IdleAnimationPlayerView: View {
    let source: AnimationSource
    var speed: CGFloat = 1.0
    var loopMode: AnimationLoopMode = .loop

    var body: some View {
        switch source {
        case .lottieFile(let url), .lottieURL(let url):
            LottieView(state: LUStateData(
                type: .loadedFrom(url),
                speed: speed,
                loopMode: loopMode.lottieLoopMode
            ))
        case .imageFile(let url):
            IdleImageAnimationView(url: url, speed: speed, loopMode: loopMode)
        }
    }
}
