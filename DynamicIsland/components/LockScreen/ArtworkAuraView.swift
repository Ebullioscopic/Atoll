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
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

/// A backdrop of the album art's colors, moving slowly.
///
/// The movement is Core Animation's: the art is blurred once per track, and
/// the layers it is put in are turned by the window server from then on, so a
/// screen that may stay up for hours costs the app nothing per frame.
struct ArtworkAuraView: NSViewRepresentable {
    let artwork: NSImage
    let isMoving: Bool

    func makeNSView(context: Context) -> ArtworkAuraLayerView {
        ArtworkAuraLayerView(frame: .zero)
    }

    func updateNSView(_ view: ArtworkAuraLayerView, context: Context) {
        view.isMoving = isMoving
        view.show(artwork)
    }
}

final class ArtworkAuraLayerView: NSView {
    /// One turning copy of the art. Sizes and places are fractions of the
    /// view's longer side and of the view.
    private struct Glow {
        let size: CGFloat
        let center: CGPoint
        let opacity: Float
        /// Seconds for one turn; negative turns the other way.
        let turn: CFTimeInterval
    }

    private static let glows = [
        Glow(size: 1.7, center: CGPoint(x: 0.5, y: 0.5), opacity: 0.5, turn: 140),
        Glow(size: 1.15, center: CGPoint(x: 0.2, y: 0.32), opacity: 0.9, turn: -90),
        Glow(size: 1, center: CGPoint(x: 0.82, y: 0.7), opacity: 0.8, turn: 115)
    ]

    private let glowLayers = ArtworkAuraLayerView.glows.map { _ in CALayer() }
    private let shadeLayer = CALayer()
    private let vignetteLayer = CAGradientLayer()
    private let grainLayer = CALayer()
    private var shown: NSImage?
    private var preparation: Task<Void, Never>?

    var isMoving = true {
        didSet { if isMoving != oldValue { updateMovement() } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        for (glow, glowLayer) in zip(Self.glows, glowLayers) {
            glowLayer.opacity = glow.opacity
            layer?.addSublayer(glowLayer)
        }
        shadeLayer.backgroundColor = NSColor.black.cgColor
        shadeLayer.opacity = 0.6
        layer?.addSublayer(shadeLayer)
        vignetteLayer.type = .radial
        vignetteLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        vignetteLayer.endPoint = CGPoint(x: 1.15, y: 1.15)
        vignetteLayer.colors = [0, 0.15, 0.75].map { NSColor.black.withAlphaComponent($0).cgColor }
        vignetteLayer.locations = [0, 0.4, 1]
        layer?.addSublayer(vignetteLayer)
        // Dark gradients this wide show steps between shades without it.
        grainLayer.backgroundColor = Self.grain.map { NSColor(patternImage: $0).cgColor }
        grainLayer.opacity = 0.035
        layer?.addSublayer(grainLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { preparation?.cancel() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let side = max(bounds.width, bounds.height)
        for (glow, glowLayer) in zip(Self.glows, glowLayers) {
            glowLayer.bounds = CGRect(x: 0, y: 0, width: side * glow.size, height: side * glow.size)
            glowLayer.position = CGPoint(x: bounds.width * glow.center.x, y: bounds.height * glow.center.y)
        }
        shadeLayer.frame = bounds
        vignetteLayer.frame = bounds
        grainLayer.frame = bounds
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Animations do not survive the layer leaving its window.
        updateMovement()
    }

    private func updateMovement() {
        let rotation = "transform.rotation.z"
        for (glow, glowLayer) in zip(Self.glows, glowLayers) {
            // Stops where it has got to and goes on from there: back at the
            // start, the colors would jump each time the song is paused.
            let angle = (glowLayer.presentation() ?? glowLayer).value(forKeyPath: rotation) as? Double ?? 0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            glowLayer.setValue(angle, forKeyPath: rotation)
            glowLayer.removeAnimation(forKey: "turn")
            CATransaction.commit()
            guard isMoving, window != nil else { continue }
            let turn = CABasicAnimation(keyPath: rotation)
            turn.fromValue = angle
            turn.toValue = angle + (glow.turn < 0 ? -2 : 2) * Double.pi
            turn.duration = abs(glow.turn)
            turn.repeatCount = .infinity
            glowLayer.add(turn, forKey: "turn")
        }
    }

    func show(_ artwork: NSImage) {
        guard artwork !== shown else { return }
        let isFirst = shown == nil
        shown = artwork
        preparation?.cancel()
        guard let image = artwork.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        preparation = Task { [weak self] in
            let prepared = await Task.detached(priority: .userInitiated) { Self.prepare(image) }.value
            guard let self, !Task.isCancelled, let prepared else { return }
            CATransaction.begin()
            CATransaction.setAnimationDuration(isFirst ? 0.3 : 1.2)
            for (index, glowLayer) in self.glowLayers.enumerated() {
                let fade = CATransition()
                fade.type = .fade
                glowLayer.add(fade, forKey: "contents")
                // The one behind fills the screen; those in front fade out
                // towards their edges, or their corners would show.
                glowLayer.contents = index == 0 ? prepared.full : prepared.round
            }
            self.shadeLayer.opacity = Float(Self.shade(forLuminance: prepared.luminance))
            CATransaction.commit()
        }
    }

    // MARK: Preparing the art

    private struct Prepared: @unchecked Sendable {
        let full: CGImage
        let round: CGImage
        let luminance: Double
    }

    /// How much black goes over the art for white text to stand out on it:
    /// little over a dark cover, a lot over a white one.
    nonisolated static func shade(forLuminance luminance: Double) -> Double {
        let (wanted, least) = (0.16, 0.2)
        guard luminance > wanted else { return least }
        return min(max(1 - wanted / luminance, least), 0.78)
    }

    private nonisolated static func prepare(_ image: CGImage) -> Prepared? {
        let side = 200
        let square = CGRect(x: 0, y: 0, width: side, height: side)
        guard let small = draw(side, { $0.interpolationQuality = .high; $0.draw(image, in: square) }) else { return nil }

        let vivid = CIFilter.colorControls()
        vivid.inputImage = CIImage(cgImage: small)
        vivid.saturation = 1.6
        vivid.contrast = 1.25
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = vivid.outputImage?.clampedToExtent()
        blur.radius = 22
        guard let blurred = blur.outputImage?.cropped(to: square),
              let full = CIContext(options: nil).createCGImage(blurred, from: square)
        else { return nil }

        // Black in the middle, clear at the edge.
        let round = draw(side) { context in
            context.draw(full, in: square)
            context.setBlendMode(.destinationIn)
            let center = CGPoint(x: side / 2, y: side / 2)
            guard let fade = CGGradient(
                colorsSpace: nil, colors: [CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 0)] as CFArray, locations: nil
            ) else { return }
            context.drawRadialGradient(
                fade, startCenter: center, startRadius: 0, endCenter: center,
                endRadius: CGFloat(side) / 2, options: .drawsAfterEndLocation
            )
        }
        guard let round else { return nil }
        return Prepared(full: full, round: round, luminance: luminance(of: full))
    }

    private nonisolated static func draw(_ side: Int, _ body: (CGContext) -> Void) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        body(context)
        return context.makeImage()
    }

    /// The average brightness, from 0 for black to 1 for white.
    nonisolated static func luminance(of image: CGImage) -> Double {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return 1 }
        pixel.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            context?.interpolationQuality = .medium
            context?.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return (0.2126 * Double(pixel[0]) + 0.7152 * Double(pixel[1]) + 0.0722 * Double(pixel[2])) / 255
    }

    private static let grain: NSImage? = {
        let side = 128
        var pixels = [UInt8](repeating: 0, count: side * side)
        for index in pixels.indices { pixels[index] = .random(in: 0...255) }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData), let image = CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: side / 2, height: side / 2))
    }()
}
