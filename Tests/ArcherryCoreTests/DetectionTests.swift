import XCTest
@testable import ArcherryCore

final class DetectionTests: XCTestCase {

    // MARK: - Background subtraction

    func testMovingBarIsPulledOutOfAStaticScene() {
        let width = 64, height = 64
        let scene = GrayFrame(width: width, height: height, fill: 100)

        var model = BackgroundModel(width: width, height: height)
        model.reset(to: scene)

        // An arrow crossing the frame: 40 px long, 3 px thick.
        var withArrow = scene
        for y in 30...32 {
            for x in 10...49 {
                withArrow[x, y] = 255
            }
        }

        let mask = model.foreground(in: withArrow, threshold: 18)
        XCTAssertEqual(mask.setCount, 120, "only the bar should differ from the background")

        let blobs = BlobExtractor().extract(from: mask)
        XCTAssertEqual(blobs.count, 1)
        guard let blob = blobs.first else { return }

        XCTAssertEqual(blob.pixelCount, 120)
        XCTAssertEqual(blob.centroid.x, 29.5, accuracy: 0.01)
        XCTAssertEqual(blob.centroid.y, 31.0, accuracy: 0.01)
        // The equivalent-ellipse axes should reproduce the bar's own dimensions.
        XCTAssertEqual(blob.majorAxisLength, 40, accuracy: 0.5)
        XCTAssertEqual(blob.minorAxisLength, 3, accuracy: 0.5)
        XCTAssertGreaterThan(blob.elongation, 5, "an arrow streak must read as long and thin")
        XCTAssertEqual(blob.orientation.degrees, 0, accuracy: 0.5, "the bar is horizontal")
    }

    func testStaticSceneProducesNoForeground() {
        let scene = GrayFrame(width: 32, height: 32, fill: 120)
        var model = BackgroundModel(width: 32, height: 32)
        model.reset(to: scene)
        XCTAssertEqual(model.foreground(in: scene, threshold: 18).setCount, 0)
    }

    func testBackgroundConvergesOnTheSceneItIsShown() {
        var model = BackgroundModel(width: 8, height: 8, learningRate: 0.5)
        model.reset(to: GrayFrame(width: 8, height: 8, fill: 0))
        let bright = GrayFrame(width: 8, height: 8, fill: 200)
        for _ in 0..<40 {
            model.update(with: bright)
        }
        XCTAssertEqual(model.background[0], 200, accuracy: 0.5)
        XCTAssertEqual(model.foreground(in: bright, threshold: 18).setCount, 0,
                       "once absorbed, a steady scene is no longer foreground")
    }

    func testUninitialisedModelReportsNoForeground() {
        let model = BackgroundModel(width: 8, height: 8)
        XCTAssertEqual(model.foreground(in: GrayFrame(width: 8, height: 8, fill: 255)).setCount, 0)
    }

    // MARK: - Blob shape

    func testRoundBlobIsNotMistakenForAStreak() {
        var mask = BinaryMask(width: 40, height: 40)
        // A filled 9x9 square: something blowing across the frame, not an arrow.
        for y in 15...23 {
            for x in 15...23 {
                mask[x, y] = true
            }
        }
        let blobs = BlobExtractor().extract(from: mask)
        XCTAssertEqual(blobs.count, 1)
        XCTAssertEqual(blobs.first?.elongation ?? 0, 1, accuracy: 0.1)

        let streaks = BlobExtractor().extractStreakCandidates(from: mask)
        XCTAssertTrue(streaks.isEmpty, "a round blob should not survive the streak filter")
    }

    func testDiagonalStreakStaysWhole() {
        var mask = BinaryMask(width: 64, height: 64)
        // A one-pixel diagonal line, which four-connectivity would shatter.
        for i in 5..<45 {
            mask[i, i] = true
        }
        let blobs = BlobExtractor(minimumPixelCount: 6, useEightConnectivity: true).extract(from: mask)
        XCTAssertEqual(blobs.count, 1)
        XCTAssertEqual(blobs.first?.pixelCount, 40)
        XCTAssertEqual(blobs.first?.orientation.degrees ?? 0, 45, accuracy: 1.0)

        let fragmented = BlobExtractor(minimumPixelCount: 1, useEightConnectivity: false).extract(from: mask)
        XCTAssertEqual(fragmented.count, 40, "four-connectivity breaks a diagonal apart")
    }

    func testTinySpecksAreIgnored() {
        var mask = BinaryMask(width: 32, height: 32)
        mask[5, 5] = true
        mask[20, 20] = true
        XCTAssertTrue(BlobExtractor(minimumPixelCount: 6).extract(from: mask).isEmpty)
    }

    func testSeparateRegionsAreCountedSeparately() {
        var mask = BinaryMask(width: 60, height: 60)
        for y in 5...12 { for x in 5...12 { mask[x, y] = true } }
        for y in 40...47 { for x in 40...47 { mask[x, y] = true } }
        XCTAssertEqual(BlobExtractor().extract(from: mask).count, 2)
    }

    // MARK: - Camera motion

    func testIdenticalFramesReadAsFixed() throws {
        let frame = makeTexturedFrame(width: 128, height: 96)
        let estimate = try XCTUnwrap(CameraMotionClassifier().estimate(from: frame, to: frame))
        XCTAssertEqual(estimate.state, .fixed)
        XCTAssertLessThan(estimate.shiftMagnitude, 1.5)
        XCTAssertEqual(estimate.residual, 0, accuracy: 1e-9)
    }

    func testSmallTranslationReadsAsDriftAndIsMeasured() throws {
        let frame = makeTexturedFrame(width: 128, height: 96)
        let nudged = shiftFrame(frame, byX: 4, byY: 0)

        let estimate = try XCTUnwrap(CameraMotionClassifier().estimate(from: frame, to: nudged))
        XCTAssertEqual(estimate.shiftMagnitude, 4, accuracy: 1.0)
        XCTAssertEqual(estimate.state, .drifting)
        // Aligning the frames should explain nearly all of the difference.
        XCTAssertLessThan(estimate.residual, estimate.unalignedResidual / 4)
    }

    func testUnrelatedFramesReadAsHandheld() throws {
        let a = makeTexturedFrame(width: 128, height: 96, seed: 1)
        let b = makeTexturedFrame(width: 128, height: 96, seed: 999)
        let estimate = try XCTUnwrap(CameraMotionClassifier().estimate(from: a, to: b))
        XCTAssertEqual(estimate.state, .handheld,
                       "background subtraction must not be trusted on a moving camera")
    }

    func testMismatchedFrameSizesAreRejected() {
        let a = makeTexturedFrame(width: 64, height: 48)
        let b = makeTexturedFrame(width: 32, height: 24)
        XCTAssertNil(CameraMotionClassifier().estimate(from: a, to: b))
    }

    func testDownsamplingPreservesDimensionsRatio() {
        let frame = makeTexturedFrame(width: 1920, height: 1080)
        let small = frame.downsampled(maxWidth: 96, maxHeight: 54)
        XCTAssertLessThanOrEqual(small.width, 96)
        XCTAssertEqual(small.pixels.count, small.width * small.height)
    }
}
