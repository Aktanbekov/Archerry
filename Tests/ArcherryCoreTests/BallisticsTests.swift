import XCTest
@testable import ArcherryCore

final class BallisticsTests: XCTestCase {

    func testDragFreeFlightMatchesTheClosedFormParabola() throws {
        let solver = TrajectorySolver()
        let profile = ArrowProfile(launchSpeed: 50, dragCoefficient: 0)
        let trajectory = try XCTUnwrap(
            solver.solve(launchHeight: 10, heading: .zero, elevation: .zero, profile: profile)
        )

        // t = sqrt(2h/g), x = v * t.
        let expectedTime = (2 * 10 / 9.80665).squareRoot()
        let expectedRange = 50 * expectedTime

        XCTAssertEqual(trajectory.impact.time, expectedTime, accuracy: 0.001)
        XCTAssertEqual(trajectory.horizontalRange, expectedRange, accuracy: 0.02)
        XCTAssertEqual(trajectory.impact.position.z, 0, accuracy: 1e-9)
    }

    func testFlatShotFromShoulderHeightLandsWhereAnArcherWouldExpect() throws {
        // 100 m/s loosed dead level from 1.5 m. Ignoring drag the arrow would carry
        // 55 m; drag pulls that in, while the drag on the vertical component keeps
        // it airborne slightly longer. The answer lands around 50 m.
        let solver = TrajectorySolver()
        let profile = ArrowProfile(launchSpeed: 100, dragCoefficient: 0.005)
        let trajectory = try XCTUnwrap(
            solver.solve(launchHeight: 1.5, heading: .zero, elevation: .zero, profile: profile)
        )

        XCTAssertGreaterThan(trajectory.horizontalRange, 45)
        XCTAssertLessThan(trajectory.horizontalRange, 56)
        // Loosed level, the arrow only ever falls.
        XCTAssertEqual(trajectory.maximumOrdinate, 0, accuracy: 1e-6)
    }

    func testElevationExtendsTheShot() throws {
        let solver = TrajectorySolver()
        let profile = ArrowProfile.compound

        let flat = try XCTUnwrap(
            solver.solve(launchHeight: 1.5, heading: .zero, elevation: .zero, profile: profile)
        )
        let lofted = try XCTUnwrap(
            solver.solve(launchHeight: 1.5, heading: .zero, elevation: .degrees(45), profile: profile)
        )

        XCTAssertGreaterThan(lofted.horizontalRange, flat.horizontalRange * 3)
        XCTAssertGreaterThan(lofted.maximumOrdinate, 50)
    }

    func testDragSlowsTheArrowDownrange() {
        let profile = ArrowProfile.compound
        XCTAssertEqual(profile.launchSpeed, 300 * 0.3048, accuracy: 1e-9)
        // Speed decays exponentially with distance travelled.
        XCTAssertLessThan(profile.speed(after: 50), profile.launchSpeed)
        XCTAssertGreaterThan(profile.speed(after: 50), profile.launchSpeed * 0.6)
        XCTAssertEqual(profile.speed(after: 0), profile.launchSpeed, accuracy: 1e-12)
    }

    func testFlightHeadsInTheCommandedDirection() throws {
        let solver = TrajectorySolver()
        let trajectory = try XCTUnwrap(
            solver.solve(launchHeight: 1.5, heading: .degrees(90), elevation: .zero,
                         profile: .recurve)
        )
        // Loosed due east, so the impact should be east of the shooting line.
        XCTAssertGreaterThan(trajectory.impact.position.x, 10)
        XCTAssertEqual(trajectory.impact.position.y, 0, accuracy: 1e-6)
    }

    func testSolverRejectsALaunchAlreadyOnTheGround() {
        let solver = TrajectorySolver()
        XCTAssertNil(solver.solve(launchHeight: 0, heading: .zero, elevation: .zero, profile: .compound))
    }

    func testSearchRegionStretchesDownrangeWithElevationUncertainty() throws {
        let solver = TrajectorySolver()
        let result = try XCTUnwrap(
            solver.searchRegion(launchHeight: 1.5,
                                heading: .zero,
                                elevation: .degrees(10),
                                profile: .compound,
                                elevationUncertainty: .degrees(3),
                                headingUncertainty: .degrees(2))
        )

        XCTAssertGreaterThan(result.centre.y, 50, "a 10-degree loft should carry well downrange")
        // Elevation error moves the impact much further than bearing error does.
        XCTAssertGreaterThan(result.region.elongation, 1.5)
        XCTAssertEqual(result.region.majorAxisBearing.degrees, 0, accuracy: 1e-6)
    }

    func testArcherUnitsConvertCorrectly() {
        let profile = ArrowProfile(launchSpeedFPS: 300, fpsLostPerYard: 1.5)
        // 300 fps in metres per second.
        XCTAssertEqual(profile.launchSpeed, 91.44, accuracy: 0.01)
        // After one yard the arrow should have shed about 1.5 fps.
        let afterOneYard = profile.speed(after: 0.9144) / 0.3048
        XCTAssertEqual(afterOneYard, 298.5, accuracy: 0.05)
    }
}
