import XCTest
@testable import ArcherryCore

final class GeometryTests: XCTestCase {

    // MARK: - Camera basis

    func testCameraBasisIsRightHandedAndPointsNorthAtZeroHeading() {
        let pose = CameraPose(height: 1.5, heading: .zero, pitch: .zero, roll: .zero)

        XCTAssertEqual(pose.forward.x, 0, accuracy: 1e-12)
        XCTAssertEqual(pose.forward.y, 1, accuracy: 1e-12)
        XCTAssertEqual(pose.forward.z, 0, accuracy: 1e-12)

        // Image right is east, image down is world down.
        XCTAssertEqual(pose.right.x, 1, accuracy: 1e-12)
        XCTAssertEqual(pose.down.z, -1, accuracy: 1e-12)

        // right x down == forward keeps the camera frame right-handed.
        let cross = pose.right.cross(pose.down)
        XCTAssertEqual(cross.distance(to: pose.forward), 0, accuracy: 1e-12)
    }

    func testHeadingAndPitchMapIntoWorldDirections() {
        let pose = CameraPose(height: 1.5, heading: .degrees(90), pitch: .degrees(-10))
        // Facing east and tilted down.
        XCTAssertEqual(CameraPose.bearing(of: pose.forward).degrees, 90, accuracy: 1e-9)
        XCTAssertEqual(CameraPose.elevation(of: pose.forward).degrees, -10, accuracy: 1e-9)
        // Facing east, image right points south.
        XCTAssertEqual(CameraPose.bearing(of: pose.right).degrees, 180, accuracy: 1e-9)
    }

    func testWorldAndCameraDirectionsRoundTrip() {
        let pose = CameraPose(height: 1.4, heading: .degrees(37), pitch: .degrees(-8), roll: .degrees(12))
        let cameraVector = Vec3(0.3, -0.2, 1.0)
        let world = pose.worldDirection(fromCamera: cameraVector)
        let back = pose.cameraDirection(fromWorld: world)
        XCTAssertEqual(back.distance(to: cameraVector), 0, accuracy: 1e-12)
    }

    // MARK: - CoreMotion attitude

    func testFlatOnItsBackTheRearCameraLooksStraightDown() {
        // Identity attitude is the phone lying face-up, so the rear camera points
        // at the floor.
        let pose = CameraPose(height: 1.2, trueHeading: .degrees(45), attitude: .identity)
        XCTAssertEqual(pose.pitch.degrees, -90, accuracy: 1e-6)
        XCTAssertEqual(pose.heading.degrees, 45, accuracy: 1e-9)
        // Looking straight down there is no meaningful roll to recover; it must
        // fall back to zero rather than producing a NaN.
        XCTAssertTrue(pose.roll.radians.isFinite)
    }

    func testHeldUprightTheRearCameraLooksAtTheHorizon() {
        // Ninety degrees about the device x-axis stands the phone up in portrait.
        let upright = Quat(axis: Vec3(1, 0, 0), angle: .degrees(90))
        let pose = CameraPose(height: 1.5,
                              trueHeading: .degrees(180),
                              attitude: upright,
                              interfaceOrientation: .portrait)

        XCTAssertEqual(pose.pitch.degrees, 0, accuracy: 1e-6)
        XCTAssertEqual(pose.roll.degrees, 0, accuracy: 1e-6)
        XCTAssertEqual(pose.heading.degrees, 180, accuracy: 1e-9)
    }

    func testQuaternionRotationIsALengthPreservingRotation() {
        let q = Quat(axis: Vec3(0.3, -0.5, 0.8), angle: .degrees(37))
        let v = Vec3(1.2, -0.4, 2.0)
        let rotated = q.rotate(v)
        XCTAssertEqual(rotated.length, v.length, accuracy: 1e-12)
        // Rotating back by the conjugate returns the original vector.
        XCTAssertEqual(q.conjugate.rotate(rotated).distance(to: v), 0, accuracy: 1e-12)
    }

    // MARK: - Intrinsics

    func testPixelRayAndProjectionRoundTrip() {
        let intrinsics = Fixtures.intrinsics
        let pixel = PixelPoint(x: 1234, y: 700)
        let ray = intrinsics.ray(for: pixel)
        let projected = intrinsics.project(ray)
        XCTAssertNotNil(projected)
        XCTAssertEqual(projected!.x, pixel.x, accuracy: 1e-9)
        XCTAssertEqual(projected!.y, pixel.y, accuracy: 1e-9)
    }

    func testFieldOfViewConstructorsAgree() {
        let byVertical = CameraIntrinsics(verticalFieldOfView: .degrees(60), width: 1920, height: 1080)
        XCTAssertEqual(byVertical.verticalFieldOfView.degrees, 60, accuracy: 1e-9)

        let byHorizontal = CameraIntrinsics(horizontalFieldOfView: .degrees(70), width: 1920, height: 1080)
        XCTAssertEqual(byHorizontal.horizontalFieldOfView.degrees, 70, accuracy: 1e-9)
    }

    // MARK: - Ground plane

    func testGroundSolveRecoversAKnownPoint() throws {
        let intrinsics = Fixtures.intrinsics
        let pose = Fixtures.pose
        let truth = Vec3(2, 30, 0)

        let pixel = try XCTUnwrap(projectWorldPoint(truth, pose: pose, intrinsics: intrinsics))
        XCTAssertTrue(intrinsics.contains(pixel), "test point should fall inside the frame")

        let solution = try XCTUnwrap(
            GroundPlaneSolver().solve(pixel: pixel, intrinsics: intrinsics, pose: pose)
        )

        XCTAssertEqual(solution.worldPoint.x, truth.x, accuracy: 0.01)
        XCTAssertEqual(solution.worldPoint.y, truth.y, accuracy: 0.01)
        XCTAssertEqual(solution.worldPoint.z, 0, accuracy: 1e-12)
        XCTAssertEqual(solution.distance, 30.0666, accuracy: 0.01)
    }

    func testGroundSolveReturnsNilAboveTheHorizon() {
        // With the camera pitched 6 degrees down the horizon sits at about y=442,
        // so anything higher in the frame is sky and has no ground solution.
        let pixel = PixelPoint(x: 960, y: 50)
        let solution = GroundPlaneSolver().solve(pixel: pixel,
                                                 intrinsics: Fixtures.intrinsics,
                                                 pose: Fixtures.pose)
        XCTAssertNil(solution, "a ray above the horizon must not produce a ground position")
    }

    func testGroundSolveIsNilForAZeroHeightCamera() {
        let pose = CameraPose(height: 0, heading: .zero, pitch: .degrees(-6))
        XCTAssertNil(GroundPlaneSolver().solve(pixel: PixelPoint(x: 960, y: 900),
                                               intrinsics: Fixtures.intrinsics,
                                               pose: pose))
    }

    /// The property the whole retrieval UI is built on: a single mark pins an
    /// arrow tightly across the line of sight and loosely along it.
    func testUncertaintyIsFarWorseDownrangeThanAcross() throws {
        let intrinsics = Fixtures.intrinsics
        let pose = Fixtures.pose
        let truth = Vec3(0, 50, 0)

        let pixel = try XCTUnwrap(projectWorldPoint(truth, pose: pose, intrinsics: intrinsics))
        let solution = try XCTUnwrap(
            GroundPlaneSolver().solve(pixel: pixel, intrinsics: intrinsics, pose: pose)
        )

        XCTAssertEqual(solution.distance, 50, accuracy: 0.05)
        XCTAssertGreaterThan(solution.uncertainty.elongation, 10,
                             "downrange error should dwarf cross-range error at 50 m")
        // The long axis points away from the camera, i.e. due north here.
        XCTAssertEqual(solution.uncertainty.majorAxisBearing.degrees, 0, accuracy: 1.0)

        // And the analytic ratio (d^2 + h^2) / (h * d) should be reproduced.
        let expected = (50.0 * 50.0 + 1.5 * 1.5) / (1.5 * 50.0)
        XCTAssertEqual(solution.uncertainty.elongation, expected, accuracy: 0.1)
    }

    func testUncertaintyRatioNeverDropsBelowTwo() throws {
        // (d^2 + h^2)/(h*d) is minimised at d == h, where it equals 2. Sample a
        // spread of distances to confirm the model never claims an isotropic fix.
        let intrinsics = Fixtures.intrinsics
        let solver = GroundPlaneSolver()
        for distance in [2.0, 5.0, 10.0, 25.0, 60.0] {
            let pose = CameraPose(height: 1.5, heading: .zero, pitch: .degrees(-6))
            let truth = Vec3(0, distance, 0)
            guard let pixel = projectWorldPoint(truth, pose: pose, intrinsics: intrinsics),
                  let solution = solver.solve(pixel: pixel, intrinsics: intrinsics, pose: pose) else {
                continue
            }
            XCTAssertGreaterThanOrEqual(solution.uncertainty.elongation, 1.99,
                                        "distance \(distance) produced an implausibly round region")
        }
    }

    func testRaisingTheCameraTightensTheDownrangeEstimate() throws {
        let intrinsics = Fixtures.intrinsics
        let solver = GroundPlaneSolver()
        let truth = Vec3(0, 40, 0)

        func downrangeSigma(atHeight h: Double) throws -> Double {
            // Aim at the point so it stays comfortably inside the frame.
            let pitch = Angle(radians: -atan2(h, 40))
            let pose = CameraPose(height: h, heading: .zero, pitch: pitch)
            let pixel = try XCTUnwrap(projectWorldPoint(truth, pose: pose, intrinsics: intrinsics))
            let solution = try XCTUnwrap(solver.solve(pixel: pixel, intrinsics: intrinsics, pose: pose))
            return solution.uncertainty.semiMajor
        }

        let low = try downrangeSigma(atHeight: 1.5)
        let high = try downrangeSigma(atHeight: 3.0)
        XCTAssertLessThan(high, low * 0.6, "doubling the lens height should roughly halve the error")
    }

    func testRangeOffsetSplitsIntoDownrangeAndCrossrange() throws {
        let intrinsics = Fixtures.intrinsics
        let pose = Fixtures.pose
        // 3 m right of the shooting line, 25 m out, with the archer facing north.
        let truth = Vec3(3, 25, 0)
        let pixel = try XCTUnwrap(projectWorldPoint(truth, pose: pose, intrinsics: intrinsics))
        let solution = try XCTUnwrap(
            GroundPlaneSolver().solve(pixel: pixel, intrinsics: intrinsics, pose: pose)
        )

        let offset = solution.offset(fromShootingPosition: Vec3(0, 0, 0), shootingHeading: .zero)
        XCTAssertEqual(offset.downrange, 25, accuracy: 0.02)
        XCTAssertEqual(offset.crossrange, 3, accuracy: 0.02)
    }

    func testReliableDistanceLimitIsFiniteAndGrowsWithHeight() {
        let solver = GroundPlaneSolver()
        let low = solver.reliableDistanceLimit(intrinsics: Fixtures.intrinsics, height: 1.5)
        let high = solver.reliableDistanceLimit(intrinsics: Fixtures.intrinsics, height: 3.0)
        XCTAssertTrue(low.isFinite)
        XCTAssertGreaterThan(low, 10)
        XCTAssertGreaterThan(high, low)
    }
}
