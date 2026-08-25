import XCTest
@testable import ArcherryCore

final class TriangulationTests: XCTestCase {

    func testTwoSightingsRecoverTheTruePosition() throws {
        let intrinsics = Fixtures.intrinsics
        let truth = Vec3(0, 40, 0)

        // Mark the arrow from the shooting line, then step ten metres to the
        // right and mark it again.
        let pose1 = CameraPose(position: Vec3(0, 0, 1.5), heading: .zero, pitch: .degrees(-6))
        let pose2 = CameraPose(position: Vec3(10, 0, 1.5), heading: .degrees(-14), pitch: .degrees(-6))

        let pixel1 = try XCTUnwrap(projectWorldPoint(truth, pose: pose1, intrinsics: intrinsics))
        let pixel2 = try XCTUnwrap(projectWorldPoint(truth, pose: pose2, intrinsics: intrinsics))
        XCTAssertTrue(intrinsics.contains(pixel1))
        XCTAssertTrue(intrinsics.contains(pixel2))

        let fix = try Triangulation.fix(pixel1: pixel1, intrinsics1: intrinsics, pose1: pose1,
                                        pixel2: pixel2, intrinsics2: intrinsics, pose2: pose2)

        XCTAssertEqual(fix.point.distance(to: truth), 0, accuracy: 0.2)
        XCTAssertEqual(fix.residual, 0, accuracy: 0.05)
        XCTAssertGreaterThan(fix.crossingAngle.degrees, 10)
    }

    /// The reason triangulation is in the engine at all: crossing two sightings
    /// collapses the downrange axis that a single mark cannot pin down.
    func testCrossingTwoMarksBeatsASingleMark() throws {
        let intrinsics = Fixtures.intrinsics
        let truth = Vec3(0, 40, 0)
        let pose1 = CameraPose(position: Vec3(0, 0, 1.5), heading: .zero, pitch: .degrees(-6))
        // Fifteen metres of baseline gives a crossing angle of about 20 degrees.
        let pose2 = CameraPose(position: Vec3(15, 0, 1.5), heading: .degrees(-20.5), pitch: .degrees(-6))

        let pixel1 = try XCTUnwrap(projectWorldPoint(truth, pose: pose1, intrinsics: intrinsics))
        let pixel2 = try XCTUnwrap(projectWorldPoint(truth, pose: pose2, intrinsics: intrinsics))

        let solver = GroundPlaneSolver()
        let single = try XCTUnwrap(solver.solve(pixel: pixel1, intrinsics: intrinsics, pose: pose1))
        let error = solver.totalAngularError(intrinsics: intrinsics)
        let crossed = try Triangulation.fix(pixel1: pixel1, intrinsics1: intrinsics, pose1: pose1,
                                            pixel2: pixel2, intrinsics2: intrinsics, pose2: pose2,
                                            angularError: error)

        XCTAssertLessThan(crossed.uncertainty.area, single.uncertainty.area / 3,
                          "a second sighting from the side should shrink the search area sharply")
        XCTAssertLessThan(crossed.uncertainty.semiMajor, single.uncertainty.semiMajor)
    }

    func testNearParallelSightingsAreRejectedRatherThanGuessed() throws {
        let intrinsics = Fixtures.intrinsics
        let truth = Vec3(0, 40, 0)

        // Only 20 cm apart: the crossing angle is a fraction of a degree.
        let pose1 = CameraPose(position: Vec3(0, 0, 1.5), heading: .zero, pitch: .degrees(-6))
        let pose2 = CameraPose(position: Vec3(0.2, 0, 1.5), heading: .zero, pitch: .degrees(-6))

        let pixel1 = try XCTUnwrap(projectWorldPoint(truth, pose: pose1, intrinsics: intrinsics))
        let pixel2 = try XCTUnwrap(projectWorldPoint(truth, pose: pose2, intrinsics: intrinsics))

        XCTAssertThrowsError(
            try Triangulation.fix(pixel1: pixel1, intrinsics1: intrinsics, pose1: pose1,
                                  pixel2: pixel2, intrinsics2: intrinsics, pose2: pose2)
        ) { error in
            guard let triangulationError = error as? Triangulation.TriangulationError,
                  case .insufficientBaseline = triangulationError else {
                return XCTFail("expected insufficientBaseline, got \(error)")
            }
        }
    }

    func testRaysPointingAwayFromThePointAreRejected() {
        // Both cameras face north; the crossing point falls behind them.
        XCTAssertThrowsError(
            try Triangulation.fix(origin1: Vec3(0, 0, 1.5), direction1: Vec3(0, 1, 0),
                                  origin2: Vec3(10, 0, 1.5), direction2: Vec3(1, 1, 0))
        ) { error in
            XCTAssertEqual(error as? Triangulation.TriangulationError, .pointBehindCamera)
        }
    }

    func testResidualReportsInconsistentMarks() throws {
        // Two rays that pass 2 m apart in height. The midpoint is still returned,
        // but the residual is the signal that one of the marks is wrong.
        let fix = try Triangulation.fix(origin1: Vec3(0, 0, 0), direction1: Vec3(0, 1, 0),
                                        origin2: Vec3(10, 0, 2), direction2: Vec3(-1, 1, 0))
        XCTAssertEqual(fix.residual, 2.0, accuracy: 1e-9)
    }
}
