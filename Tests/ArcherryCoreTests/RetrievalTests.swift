import XCTest
@testable import ArcherryCore

final class RetrievalTests: XCTestCase {

    func testDistanceAndTurnToAnArrow() {
        let directions = RetrievalGuidance.directions(
            from: .zero,
            facing: .degrees(90),
            to: Vec3(0, 50, 0),
            uncertainty: .circle(radius: 1)
        )

        XCTAssertEqual(directions.distance, 50, accuracy: 1e-9)
        XCTAssertEqual(directions.bearing.degrees, 0, accuracy: 1e-9)
        // Facing east, the arrow is due north: a 90 degree turn to the left.
        XCTAssertEqual(directions.relativeTurn.degrees, -90, accuracy: 1e-9)
    }

    func testTightFixIsCalledASpot() {
        let directions = RetrievalGuidance.directions(
            from: .zero, facing: .zero, to: Vec3(0, 20, 0),
            uncertainty: .circle(radius: 1)
        )
        XCTAssertEqual(directions.pattern, .spot)
        XCTAssertTrue(directions.instruction.contains("straight ahead"))
    }

    /// The case that matters most: a single mark at range. The engine must say
    /// "walk out and sweep", not point at a spot it cannot actually resolve.
    func testElongatedFixBecomesASweepAlongTheLine() {
        let ellipse = UncertaintyEllipse(semiMajor: 9, semiMinor: 0.3, majorAxisBearing: .zero)
        let directions = RetrievalGuidance.directions(
            from: .zero, facing: .zero, to: Vec3(0, 50, 0), uncertainty: ellipse
        )

        XCTAssertEqual(directions.pattern, .sweepLine)
        XCTAssertEqual(directions.sweepBearing.degrees, 0, accuracy: 1e-9)
        // Two sigma either side of the estimate.
        XCTAssertEqual(directions.sweepLength, 36, accuracy: 1e-9)
        XCTAssertTrue(directions.instruction.contains("sweep"))
    }

    func testVeryLooseFixAsksForASecondSighting() {
        let directions = RetrievalGuidance.directions(
            from: .zero, facing: .zero, to: Vec3(0, 80, 0),
            uncertainty: .circle(radius: 12)
        )
        XCTAssertEqual(directions.pattern, .wideArea)
        XCTAssertTrue(directions.instruction.contains("Mark it again"))
    }

    func testInstructionNamesTheTurnDirection() {
        let right = RetrievalGuidance.directions(
            from: .zero, facing: .zero, to: Vec3(30, 30, 0), uncertainty: .circle(radius: 1)
        )
        XCTAssertTrue(right.instruction.contains("right"), right.instruction)

        let left = RetrievalGuidance.directions(
            from: .zero, facing: .zero, to: Vec3(-30, 30, 0), uncertainty: .circle(radius: 1)
        )
        XCTAssertTrue(left.instruction.contains("left"), left.instruction)
    }

    func testGeodeticDirectionsAgreeWithLocalOnes() {
        let observer = GeoPoint(latitude: 48.0, longitude: 11.0, altitude: 500)
        let plane = LocalTangentPlane(origin: observer)
        let target = plane.toGeodetic(Vec3(0, 60, 0))

        let directions = RetrievalGuidance.directions(
            from: observer, facing: .zero, to: target, uncertainty: .circle(radius: 2)
        )
        XCTAssertEqual(directions.distance, 60, accuracy: 0.05)
        XCTAssertEqual(directions.bearing.degrees, 0, accuracy: 0.01)
    }

    func testRouteVisitsTheNearestOutstandingArrowFirst() {
        var session = ShootingSession(name: "Route", kind: .markedOutdoor)
        session.intrinsics = Fixtures.intrinsics

        func shot(index: Int, at position: Vec3, retrieved: Bool) -> Shot {
            var mark = ArrowMark(referenceFrameID: "line", referenceFrameTime: 0,
                                 pixel: PixelPoint(x: 960, y: 800))
            mark.solvedPosition = position
            mark.uncertainty = .circle(radius: 1)
            mark.isReliable = true
            mark.isRetrieved = retrieved
            return Shot(index: index, marks: [mark])
        }

        session.shots = [
            shot(index: 1, at: Vec3(0, 60, 0), retrieved: false),
            shot(index: 2, at: Vec3(0, 20, 0), retrieved: false),
            shot(index: 3, at: Vec3(0, 5, 0), retrieved: true),
            shot(index: 4, at: Vec3(0, 40, 0), retrieved: false)
        ]

        let route = RetrievalGuidance.route(for: session, from: .zero, facing: .zero)

        XCTAssertEqual(route.map({ $0.shot.index }), [2, 4, 1],
                       "nearest first, and the one already picked up is dropped")
        XCTAssertEqual(route[0].directions.distance, 20, accuracy: 1e-9)
    }

    func testRouteSkipsShotsWithNoPositionAtAll() {
        var session = ShootingSession(name: "Partial")
        session.shots = [Shot(index: 1, marks: [])]
        XCTAssertTrue(RetrievalGuidance.route(for: session, from: .zero, facing: .zero).isEmpty)
    }

    func testEllipseKeepsMajorAxisLongest() {
        // Passing the axes the wrong way round should be corrected, not trusted.
        let ellipse = UncertaintyEllipse(semiMajor: 1, semiMinor: 9, majorAxisBearing: .degrees(0))
        XCTAssertEqual(ellipse.semiMajor, 9)
        XCTAssertEqual(ellipse.semiMinor, 1)
        XCTAssertEqual(ellipse.majorAxisBearing.degrees, 90, accuracy: 1e-9)
    }

    func testEllipseGeometry() {
        let ellipse = UncertaintyEllipse(semiMajor: 8, semiMinor: 2, majorAxisBearing: .zero)
        XCTAssertEqual(ellipse.elongation, 4, accuracy: 1e-12)
        XCTAssertEqual(ellipse.equivalentRadius, 4, accuracy: 1e-12)
        XCTAssertEqual(ellipse.area, .pi * 16, accuracy: 1e-9)
        XCTAssertEqual(ellipse.scaled(by: 2).semiMajor, 16, accuracy: 1e-12)
    }
}
