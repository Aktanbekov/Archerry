import ArrowEngine
import XCTest

final class SoundHintTests: XCTestCase {
    func shot(_ number: Int, at start: Double, points: Int, weakAcquisition: Bool = false) -> TrackedShot {
        TrackedShot(number: number, startTime: start, lastSeenTime: start + 0.2, impactTime: start + 0.3,
                    landingX: 0.5, landingY: 0.5, landingSeen: true, weakAcquisition: weakAcquisition,
                    path: (0..<points).map { .init(time: start + Double($0) / 30, x: 0.5, y: 0.5) })
    }

    func testWeakMeansFaintOrFewPoints() {
        XCTAssertTrue(SoundHint.isWeak(shot(1, at: 0, points: 4)))
        XCTAssertTrue(SoundHint.isWeak(shot(1, at: 0, points: 9, weakAcquisition: true)))
        XCTAssertFalse(SoundHint.isWeak(shot(1, at: 0, points: 5)))
    }

    func testUnheardWeakShotsGoOnceAStrongShotWasHeard() {
        let shots = [
            shot(1, at: 10, points: 8),   // strong, heard at 9.5
            shot(2, at: 20, points: 3),   // weak, heard at 19.0 (1.0 s before)
            shot(3, at: 30, points: 3),   // weak, nothing heard
            shot(4, at: 40, points: 8),   // strong, nothing heard: kept
        ]
        let kept = SoundHint.apply(to: shots, sounds: [9.5, 19.0, 28.5])
        XCTAssertEqual(kept.map(\.startTime), [10, 20, 40])
        XCTAssertEqual(kept.map(\.number), [1, 2, 3])
        XCTAssertEqual(kept.map(\.heardAt), [9.5, 19.0, nil])
    }

    func testTheWindowIsFromBeforeToAfterTheFlight() {
        let strong = shot(1, at: 10, points: 8)
        XCTAssertNotNil(SoundHint.heard(shot(2, at: 20, points: 3), in: [18.8]))
        XCTAssertNotNil(SoundHint.heard(shot(2, at: 20, points: 3), in: [20.3]))
        XCTAssertNil(SoundHint.heard(shot(2, at: 20, points: 3), in: [18.7]))
        XCTAssertNil(SoundHint.heard(shot(2, at: 20, points: 3), in: [20.4]))
        XCTAssertEqual(SoundHint.apply(to: [strong, shot(2, at: 20, points: 3)], sounds: [9.9, 18.7]).count, 1)
    }

    /// One arrow in a short clip: nothing shows the microphone hears
    /// releases, so sound cannot count against it (EX1, EX2, EX4).
    func testWithoutAHeardStrongShotEveryShotIsKept() {
        let shots = [shot(1, at: 13.7, points: 3), shot(2, at: 30, points: 3, weakAcquisition: true)]
        XCTAssertFalse(SoundHint.applies(to: shots, sounds: [12.42]))
        XCTAssertEqual(SoundHint.apply(to: shots, sounds: [12.42]).count, 2)
        XCTAssertEqual(SoundHint.apply(to: shots, sounds: []).count, 2)
    }
}
