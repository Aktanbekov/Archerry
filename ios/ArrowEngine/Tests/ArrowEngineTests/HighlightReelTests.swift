import ArrowEngine
import AVFoundation
import CoreGraphics
import XCTest

/// The reel on whatever platform the tests run on: `swift test` on the Mac,
/// and the iOS simulator through `xcodebuild test`, which is where Xcode 27's
/// custom-compositor playback failure showed up.
final class HighlightReelTests: XCTestCase {
    /// A portrait clip as the phone records it: landscape buffers turned
    /// upright by the track's transform. Plain gray, so the marks stand out.
    static let natural = CGSize(width: 1920, height: 1080)
    static let upright = CGSize(width: 1080, height: 1920)
    static let portrait = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)

    /// One arrow flying down to land at (0.3, 0.8): off-centre, so a picture
    /// that is not upright puts the landing somewhere else.
    static let shot = TrackedShot(
        number: 1, startTime: 0.5, lastSeenTime: 0.9, impactTime: 1.0,
        landingX: 0.3, landingY: 0.8, landingSeen: true, weakAcquisition: false,
        path: (0...4).map { i in
            let f = Double(i) / 4
            return .init(time: 0.5 + 0.1 * Double(i), x: 0.8 - 0.45 * f, y: 0.2 + 0.55 * f)
        }
    )

    static func makeClip(at url: URL, seconds: Double = 2) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(natural.width),
            AVVideoHeightKey: Int(natural.height),
        ])
        input.transform = portrait
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(natural.width),
            kCVPixelBufferHeightKey as String: Int(natural.height),
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting(), "\(String(describing: writer.error))")
        writer.startSession(atSourceTime: .zero)
        for i in 0..<Int(seconds * 30) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            let frame = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(frame, [])
            memset(CVPixelBufferGetBaseAddress(frame), 128, CVPixelBufferGetDataSize(frame))
            CVPixelBufferUnlockBaseAddress(frame, [])
            XCTAssertTrue(adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
    }

    /// RGBA of the pixel at fractions (x, y) of an upright image, top left
    /// origin.
    static func pixel(of image: CGImage, x: Double, y: Double) -> [UInt8] {
        var rgba = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Draw the image so the wanted pixel lands on the 1x1 canvas.
        let px = x * Double(image.width), py = (1 - y) * Double(image.height)
        context.draw(image, in: CGRect(x: -px.rounded(.down), y: -py.rounded(.down),
                                       width: Double(image.width), height: Double(image.height)))
        return rgba
    }

    static func isLandingRed(_ rgba: [UInt8]) -> Bool {
        rgba[0] > 190 && rgba[1] < 120 && rgba[2] < 120
    }

    var clip: URL!

    override func setUp() async throws {
        clip = FileManager.default.temporaryDirectory.appendingPathComponent("reel-test-\(UUID().uuidString).mp4")
        try await Self.makeClip(at: clip)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: clip)
    }

    func makeReel() async throws -> HighlightReel {
        let reel = try await HighlightReel.make(asset: AVURLAsset(url: clip), shots: [Self.shot])
        return try XCTUnwrap(reel)
    }

    func testPlanSlowsTheFlightAndHoldsTheSummary() async throws {
        let reel = try await makeReel()
        // 0.3 s lead-in, 1 s of flight 4x slower, 0.7 s tail, 3 s summary.
        XCTAssertEqual(reel.duration, 8.0, accuracy: 0.05)
        XCTAssertEqual(reel.segments.map(\.shotNumber), [1, nil])
        XCTAssertEqual(reel.renderSize, Self.upright)
    }

    /// The overlay the app draws over playback marks the landing where the
    /// export does.
    func testOverlayMarksTheLanding() async throws {
        let reel = try await makeReel()
        let width = Int(reel.renderSize.width), height = Int(reel.renderSize.height)
        let cg = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        cg.translateBy(x: 0, y: CGFloat(height))
        cg.scaleBy(x: 1, y: -1)
        reel.drawOverlay(in: cg, at: 6.5)
        let image = try XCTUnwrap(cg.makeImage())
        XCTAssertTrue(Self.isLandingRed(Self.pixel(of: image, x: 0.3, y: 0.8)))
        // Mid-flight, the landing is not marked yet.
        cg.clear(CGRect(x: 0, y: 0, width: width, height: height))
        reel.drawOverlay(in: cg, at: 1.0)
        let flying = try XCTUnwrap(cg.makeImage())
        XCTAssertFalse(Self.isLandingRed(Self.pixel(of: flying, x: 0.3, y: 0.8)))
    }

    /// The player item the app shows must play: on Xcode 27 one with the
    /// custom compositor fails before its first frame.
    func testPlayerItemPlaysUpright() async throws {
        let reel = try await makeReel()
        let item = reel.playerItem()
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        let deadline = Date().addingTimeInterval(15)
        while item.status == .unknown, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(item.status, .readyToPlay, "\(String(describing: item.error))")
        XCTAssertEqual(item.presentationSize, Self.upright)
        player.play()
        var frames = 0
        while frames < 3, Date() < deadline {
            let time = output.itemTime(forHostTime: CACurrentMediaTime())
            if output.hasNewPixelBuffer(forItemTime: time),
               output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) != nil {
                frames += 1
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        player.pause()
        XCTAssertEqual(frames, 3, "the reel did not play: \(String(describing: item.error))")
    }

    /// The saved reel is upright, as long as the reel, and has the landing
    /// drawn in.
    func testExportDrawsTheMarks() async throws {
        let reel = try await makeReel()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("reel-export-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        try await reel.export(to: url)

        let exported = AVURLAsset(url: url)
        let exportedDuration = try await exported.load(.duration).seconds
        XCTAssertEqual(exportedDuration, reel.duration, accuracy: 0.1)
        let generator = AVAssetImageGenerator(asset: exported)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (summary, _) = try await generator.image(at: CMTime(seconds: 6.5, preferredTimescale: 600))
        XCTAssertEqual(CGSize(width: summary.width, height: summary.height), Self.upright)
        XCTAssertTrue(Self.isLandingRed(Self.pixel(of: summary, x: 0.3, y: 0.8)),
                      "landing pixel \(Self.pixel(of: summary, x: 0.3, y: 0.8))")
    }
}
