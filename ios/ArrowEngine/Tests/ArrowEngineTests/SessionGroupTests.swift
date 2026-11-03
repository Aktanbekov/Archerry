import ArrowEngine
import XCTest

final class SessionGroupTests: XCTestCase {
    func shot(_ number: Int, x: Double, y: Double, seen: Bool = true) -> TrackedShot {
        TrackedShot(number: number, startTime: Double(number), lastSeenTime: Double(number) + 0.2,
                    impactTime: Double(number) + 0.3, landingX: x, landingY: y, landingSeen: seen,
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

    func testTheWidestPairIsTheTwoHitsFarthestApart() throws {
        let group = SessionGroup(shots: [
            shot(1, x: 0.5 - 3 / 112.5, y: 0.4),
            shot(2, x: 0.5, y: 0.4 - 2 / 200.0),
            shot(3, x: 0.5 + 3 / 112.5, y: 0.4 - 8 / 200.0),
            shot(4, x: 0.5 + 30 / 112.5, y: 0.4),   // a miss, farther but left out
        ], mark: mark)
        let pair = try XCTUnwrap(group.widestPair)
        XCTAssertEqual(Set([pair.0.number, pair.1.number]), [1, 3])
        let dx = pair.0.x - pair.1.x, dy = pair.0.y - pair.1.y
        XCTAssertEqual((dx * dx + dy * dy).squareRoot(), group.groupSize!, accuracy: 1e-9)
    }

    func testAPairNeedsTwoHits() {
        XCTAssertNil(SessionGroup(shots: [shot(1, x: 0.5, y: 0.4)], mark: mark).widestPair)
        XCTAssertNil(SessionGroup(shots: [], mark: mark).widestPair)
        let two = SessionGroup(shots: [shot(1, x: 0.5, y: 0.4), shot(2, x: 0.5, y: 0.41)], mark: mark)
        XCTAssertEqual(two.widestPair.map { [$0.0.number, $0.1.number] }, [1, 2])
    }

    func testArrowsKeepWhetherTheirLandingWasSeen() {
        let group = SessionGroup(shots: [shot(1, x: 0.5, y: 0.4), shot(2, x: 0.5, y: 0.41, seen: false)],
                                 mark: mark)
        XCTAssertEqual(group.arrows.map(\.landingSeen), [true, false])
    }

    func testTheSightMovesTowardsTheGroup() {
        let lowRight = SessionGroup(shots: [shot(1, x: 0.5 + 4 / 112.5, y: 0.4 + 6 / 200.0)], mark: mark)
        XCTAssertEqual(lowRight.instruction(for: .sight), "Move sight down and right")
        XCTAssertEqual(lowRight.instruction(for: .aim), "Aim a little higher and left")

        let high = SessionGroup(shots: [shot(1, x: 0.5, y: 0.4 - 6 / 200.0)], mark: mark)
        XCTAssertEqual(high.instruction(for: .sight), "Move sight up")
        XCTAssertEqual(high.instruction(for: .aim), "Aim a little lower")

        let left = SessionGroup(shots: [shot(1, x: 0.5 - 4 / 112.5, y: 0.4)], mark: mark)
        XCTAssertEqual(left.instruction(for: .sight), "Move sight left")
        XCTAssertEqual(left.instruction(for: .aim), "Aim a little right")
    }

    func testACentredGroupNeedsNoCorrection() {
        let centred = SessionGroup(shots: [shot(1, x: 0.5, y: 0.4)], mark: mark)
        XCTAssertEqual(centred.instruction(for: .sight), "Sight is centred")
        XCTAssertEqual(centred.instruction(for: .aim), "Aim is centred")

        let none = SessionGroup(shots: [shot(1, x: 0.95, y: 0.95)], mark: mark)
        XCTAssertNil(none.instruction(for: .sight))
    }

    func testMeasurementsShowADecimalOnlyBelowTen() {
        XCTAssertEqual(SessionGroup.fractionDigits(forDisplaying: 0.04), 1)
        XCTAssertEqual(SessionGroup.fractionDigits(forDisplaying: 9.94), 1)
        XCTAssertEqual(SessionGroup.fractionDigits(forDisplaying: 9.96), 0)   // would read 10.0
        XCTAssertEqual(SessionGroup.fractionDigits(forDisplaying: 10), 0)
        XCTAssertEqual(SessionGroup.fractionDigits(forDisplaying: 48.03), 0)
        XCTAssertEqual(SessionGroup.fractionDigits(forDisplaying: -3.2), 1)
        XCTAssertEqual(SessionGroup.fractionDigits(forDisplaying: -12), 0)
    }
}
