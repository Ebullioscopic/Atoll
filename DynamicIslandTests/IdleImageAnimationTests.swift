/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Atoll

final class IdleImageAnimationTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("IdleImageAnimationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Which files count as images

    func testRecognisesLocalImageFiles() {
        for name in ["a.gif", "a.GIF", "a.png", "a.jpg", "a.jpeg", "a.heic", "a.webp"] {
            XCTAssertTrue(IdleImageFrames.isSupportedImage(URL(fileURLWithPath: "/tmp/\(name)")), name)
        }
    }

    func testLeavesLottieFilesAndRemoteURLsToLottie() {
        XCTAssertFalse(IdleImageFrames.isSupportedImage(URL(fileURLWithPath: "/tmp/a.json")))
        XCTAssertFalse(IdleImageFrames.isSupportedImage(URL(fileURLWithPath: "/tmp/no-extension")))
        XCTAssertFalse(IdleImageFrames.isSupportedImage(URL(string: "https://example.com/a.gif")!))
    }

    // MARK: - Decoding

    func testDecodesEveryFrameOfAGIFWithItsDelay() throws {
        let url = try writeImage(named: "three.gif", type: .gif, pixelSize: 16, delays: [0.05, 0.1, 0.2])

        let frames = try XCTUnwrap(IdleImageFrames.load(from: url))

        XCTAssertEqual(frames.images.count, 3)
        XCTAssertTrue(frames.isAnimated)
        XCTAssertEqual(frames.durations.count, 3)
        XCTAssertEqual(frames.durations[0], 0.05, accuracy: 0.001)
        XCTAssertEqual(frames.durations[1], 0.1, accuracy: 0.001)
        XCTAssertEqual(frames.durations[2], 0.2, accuracy: 0.001)
        XCTAssertEqual(frames.totalDuration, 0.35, accuracy: 0.001)
    }

    func testFramesWithoutADelayLastATenthOfASecond() throws {
        let url = try writeImage(named: "fast.gif", type: .gif, pixelSize: 16, delays: [0, 0])

        let frames = try XCTUnwrap(IdleImageFrames.load(from: url))

        XCTAssertEqual(frames.durations.count, 2)
        for duration in frames.durations {
            XCTAssertEqual(duration, IdleImageFrames.fallbackFrameDuration, accuracy: 0.001)
        }
    }

    func testStillImageIsOneFrame() throws {
        let url = try writeImage(named: "still.png", type: .png, pixelSize: 16, delays: [0])

        let frames = try XCTUnwrap(IdleImageFrames.load(from: url))

        XCTAssertEqual(frames.images.count, 1)
        XCTAssertFalse(frames.isAnimated)
    }

    func testSeveralImagesInAStillFileAreNotAnAnimation() throws {
        let url = try writeImage(named: "pages.tiff", type: .tiff, pixelSize: 16, delays: [0, 0])

        let frames = try XCTUnwrap(IdleImageFrames.load(from: url))

        XCTAssertEqual(frames.images.count, 1)
        XCTAssertFalse(frames.isAnimated)
    }

    func testAnimatedPNGKeepsItsFrames() throws {
        let url = try writeImage(named: "animated.png", type: .png, pixelSize: 16, delays: [0.05, 0.2])

        let frames = try XCTUnwrap(IdleImageFrames.load(from: url))

        XCTAssertEqual(frames.images.count, 2)
        XCTAssertTrue(frames.isAnimated)
        XCTAssertEqual(frames.totalDuration, 0.25, accuracy: 0.001)
    }

    func testLargeImagesAreDecodedSmallEnoughForTheNotch() throws {
        let url = try writeImage(named: "large.png", type: .png, pixelSize: 1024, delays: [0])

        let frames = try XCTUnwrap(IdleImageFrames.load(from: url))
        let image = try XCTUnwrap(frames.images.first)

        XCTAssertLessThanOrEqual(image.width, IdleImageFrames.maxPixelSize)
        XCTAssertLessThanOrEqual(image.height, IdleImageFrames.maxPixelSize)
    }

    func testLongAnimationsAreThinnedButKeepTheirLength() throws {
        let frameCount = IdleImageFrames.maxFrameCount + 20
        let url = try writeImage(
            named: "long.gif",
            type: .gif,
            pixelSize: 4,
            delays: Array(repeating: 0.05, count: frameCount)
        )

        let frames = try XCTUnwrap(IdleImageFrames.load(from: url))

        XCTAssertLessThanOrEqual(frames.images.count, IdleImageFrames.maxFrameCount)
        XCTAssertEqual(frames.images.count, frames.durations.count)
        XCTAssertEqual(frames.totalDuration, 0.05 * Double(frameCount), accuracy: 0.01)
    }

    func testFileThatIsNotAnImageGivesNothing() throws {
        let url = directory.appendingPathComponent("broken.gif")
        try Data("not an image".utf8).write(to: url)

        XCTAssertNil(IdleImageFrames.load(from: url))
        XCTAssertNil(IdleImageFrames.load(from: directory.appendingPathComponent("missing.gif")))
    }

    // MARK: - Stored animations

    func testImageSourceSurvivesBeingSaved() throws {
        let animation = CustomIdleAnimation(
            name: "Mine",
            source: .imageFile(URL(fileURLWithPath: "/tmp/mine.gif"))
        )

        let data = try JSONEncoder().encode(animation)
        let decoded = try JSONDecoder().decode(CustomIdleAnimation.self, from: data)

        XCTAssertEqual(decoded, animation)
        XCTAssertEqual(decoded.source.displayType, "Image")
    }

    func testAnimationsSavedBeforeImagesExistedStillLoad() throws {
        let saved = """
        {"id":"630D29B7-8C4D-4C71-87F6-D0839DCB1505","isBuiltIn":true,"name":"Orange Cat Peeping",\
        "source":{"lottieFile":{"_0":"file:///tmp/cat.json"}},"speed":1}
        """

        let decoded = try JSONDecoder().decode(CustomIdleAnimation.self, from: Data(saved.utf8))

        XCTAssertEqual(decoded.source, .lottieFile(URL(string: "file:///tmp/cat.json")!))
    }

    // MARK: - Helpers

    /// Writes a square image with one solid-colour frame per entry in
    /// `delays`, each frame a different shade so none is dropped as a repeat.
    private func writeImage(named name: String, type: UTType, pixelSize: Int, delays: [Double]) throws -> URL {
        let url = directory.appendingPathComponent(name)
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, delays.count, nil)
        )
        if type == .gif {
            let loop = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]]
            CGImageDestinationSetProperties(destination, loop as CFDictionary)
        }
        for (index, delay) in delays.enumerated() {
            let context = try XCTUnwrap(CGContext(
                data: nil,
                width: pixelSize,
                height: pixelSize,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            let shade = CGFloat(index % 200 + 20) / 255
            context.setFillColor(CGColor(red: shade, green: 0.4, blue: 1 - shade, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
            let image = try XCTUnwrap(context.makeImage())
            var properties: [CFString: Any]?
            if type == .gif {
                properties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]]
            } else if type == .png, delays.count > 1 {
                properties = [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: delay]]
            }
            CGImageDestinationAddImage(destination, image, properties as CFDictionary?)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }
}
