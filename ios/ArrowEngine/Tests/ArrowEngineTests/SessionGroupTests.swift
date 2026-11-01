import ArrowEngine
import XCTest

final class SessionGroupTests: XCTestCase {
    func shot(_ number: Int, x: Double, y: Double) -> TrackedShot {
        TrackedShot(number: number, startTime: Double(number), lastSeenTime: Double(number) + 0.2,
                    impactTime: Double(number) + 0.3, landingX: x, landingY: y, landingSeen: true,
                    weakAcquisition: false, path: [])
    }

    /// A portrait picture, 9:16, with a 40 cm face whose radius is a tenth
    /// of the height: 1 cm is 1/200 of the height, 1/112.5 of the width.
    let mark = TargetMark(centerX: 0.5, centerY: 0.4, radius: 0.1, aspect: 9.0 / 16, faceSizeCM: 40)

    func testLandingsAreCentimetresRightAndUp() {
        let offset = mark.offsetCM(x: 0.5 + 10 / 112.5, y: 0.4 - 5 / 200.0)
        XCTAssertEqual(offset.x, 10, accuracy: 1e-9)
        XCTAssertEqual(offset.y, 5, accuracy: 1e-9)
    }

    func testAMissIsBeyondTheOuterEdge() {
        let group = SessionGroup(shots: [
            shot(1, x: 0.5, y: 0.4 + 19.9 / 200),   // 19.9 cm low: in
            shot(2, x: 0.5, y: 0.4 + 20.1 / 200),   // 20.1 cm low: out
        ], mark: mark)
        XCTAssertEqual(group.arrows.map(\.isMiss), [false, true])
        XCTAssertEqual(group.misses, 1)
        XCTAssertEqual(group.hits.map(\.number), [1])
    }

    func testGroupSizeIsTheWidestSpreadOfTheHits() {
        let group = SessionGroup(shots: [
            shot(1, x: 0.5 - 3 / 112.5, y: 0.4),
            shot(2, x: 0.5 + 3 / 112.5, y: 0.4 - 8 / 200.0),
            shot(3, x: 0.5, y: 0.4 - 2 / 200.0),
            shot(4, x: 0.5 + 30 / 112.5, y: 0.4),   // a miss, left out
        ], mark: mark)
        XCTAssertEqual(group.groupSize!, 10, accuracy: 1e-9)   // (-3, 0) to (3, 8)
        XCTAssertEqual(group.misses, 1)
        XCTAssertEqual(group.center!.x, 0, accuracy: 1e-9)
        XCTAssertEqual(group.center!.y, 10.0 / 3, accuracy: 1e-9)
    }

    func testTheSightFollowsTheArrow() {
        let lowRight = SessionGroup(shots: [shot(1, x: 0.5 + 4 / 112.5, y: 0.4 + 6 / 200.0)], mark: mark)
        XCTAssertEqual(lowRight.vertical, .down)
        XCTAssertEqual(lowRight.horizontal, .right)

        let highLeft = SessionGroup(shots: [shot(1, x: 0.5 - 4 / 112.5, y: 0.4 - 6 / 200.0)], mark: mark)
        XCTAssertEqual(highLeft.vertical, .up)
        XCTAssertEqual(highLeft.horizontal, .left)
    }

    /// Within 2.5% of the 40 cm diameter, 1 cm, an axis is centred.
    func testASmallOffsetNeedsNoCorrection() {
        let group = SessionGroup(shots: [shot(1, x: 0.5 + 0.9 / 112.5, y: 0.4 + 1.1 / 200)], mark: mark)
        XCTAssertNil(group.horizontal)
        XCTAssertEqual(group.vertical, .down)
    }

    func testExcludedShotsAreNotCounted() {
        var marked = mark
        marked.excluded = [2]
        let group = SessionGroup(shots: [
            shot(1, x: 0.5, y: 0.4),
            shot(2, x: 0.95, y: 0.95),
        ], mark: marked)
        XCTAssertEqual(group.arrows.map(\.number), [1])
        XCTAssertEqual(group.misses, 0)
    }

    func testOneHitHasACentreButNoGroupSize() {
        let one = SessionGroup(shots: [shot(1, x: 0.5, y: 0.4), shot(2, x: 0.95, y: 0.95)], mark: mark)
        XCTAssertNil(one.groupSize)
        XCTAssertNotNil(one.center)
        XCTAssertNil(one.vertical)
        XCTAssertNil(one.horizontal)

        let none = SessionGroup(shots: [shot(1, x: 0.95, y: 0.95)], mark: mark)
        XCTAssertNil(none.groupSize)
        XCTAssertNil(none.center)
        XCTAssertEqual(none.misses, 1)
    }

    func testTheFirstGuessSitsOnTheMedianLanding() {
        let shots = [shot(1, x: 0.50, y: 0.40), shot(2, x: 0.52, y: 0.42), shot(3, x: 0.48, y: 0.41),
                     shot(4, x: 0.95, y: 0.10)]
        let guess = TargetMark.around(shots, aspect: 9.0 / 16, faceSizeCM: 40)
        XCTAssertEqual(guess.centerX, 0.51, accuracy: 1e-9)
        XCTAssertEqual(guess.centerY, 0.405, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(guess.radius, 0.03)
        XCTAssertLessThanOrEqual(guess.radius, 0.5)
        XCTAssertEqual(guess.faceSizeCM, 40)
    }
}
