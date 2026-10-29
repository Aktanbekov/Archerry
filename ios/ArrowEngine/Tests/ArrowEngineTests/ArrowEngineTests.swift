import ArrowEngine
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
