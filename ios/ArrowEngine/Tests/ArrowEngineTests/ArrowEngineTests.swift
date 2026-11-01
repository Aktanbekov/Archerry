@testable import ArrowEngine
import XCTest

final class ArrowEngineTests: XCTestCase {
    func testEngineSelfTest() {
        let (failures, summary) = ArrowTracker.selfTest()
        XCTAssertEqual(failures, 0, summary)
    }

    func testRotationFromPreferredTransform() {
        XCTAssertEqual(VideoTrackInfo.rotation(of: .identity), 0)
        // An iPhone portrait recording: the landscape buffer turns clockwise.
        XCTAssertEqual(VideoTrackInfo.rotation(of: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)), 90)
        XCTAssertEqual(VideoTrackInfo.rotation(of: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 1920, ty: 1080)), 180)
        XCTAssertEqual(VideoTrackInfo.rotation(of: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 1920)), 270)
    }

    func testLargeVideosDecodeAt1080p() {
        func info(_ width: CGFloat, _ height: CGFloat) -> VideoTrackInfo {
            VideoTrackInfo(naturalSize: CGSize(width: width, height: height), preferredTransform: .identity,
                           nominalFrameRate: 30, duration: 10, rotation: 90,
                           uprightSize: CGSize(width: height, height: width))
        }
        let limit = ArrowAnalysis.maximumShortSide
        // An iPhone 4K recording: landscape buffers, shown upright as 1080x1920.
        XCTAssertEqual(info(3840, 2160).reducedSize(shortSideAtMost: limit), CGSize(width: 1920, height: 1080))
        XCTAssertEqual(VideoTrackInfo.upright(CGSize(width: 1920, height: 1080), rotation: 90),
                       CGSize(width: 1080, height: 1920))
        // 4:3 keeps its shape, each side even.
        XCTAssertEqual(info(4032, 3024).reducedSize(shortSideAtMost: limit), CGSize(width: 1440, height: 1080))
        XCTAssertEqual(info(2706, 1522).reducedSize(shortSideAtMost: limit), CGSize(width: 1920, height: 1080))
        // 1080p and smaller decode as they are.
        XCTAssertNil(info(1920, 1080).reducedSize(shortSideAtMost: limit))
        XCTAssertNil(info(1280, 720).reducedSize(shortSideAtMost: limit))
    }

    func testAStaticSceneGivesNoShots() {
        guard let tracker = ArrowTracker(configuration: .init(fps: 30, videoRange: false)) else {
            return XCTFail("no engine")
        }
        var frame = [UInt8](repeating: 90, count: 320 * 240)
        for i in 0..<frame.count where i % 7 == 0 { frame[i] = 120 }
        for _ in 0..<40 {
            frame.withUnsafeBufferPointer { _ = tracker.push(luma: $0.baseAddress!, width: 320, height: 240, bytesPerRow: 320) }
        }
        XCTAssertEqual(tracker.finish(), 0)
        XCTAssertEqual(tracker.stats.frames, 40)
    }
}
