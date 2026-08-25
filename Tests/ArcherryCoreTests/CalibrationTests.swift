import XCTest
@testable import ArcherryCore

final class CalibrationTests: XCTestCase {

    func testPitchCalibrationRecoversAnInjectedBias() throws {
        let intrinsics = Fixtures.intrinsics
        let truePose = CameraPose(height: 1.5, heading: .zero, pitch: .degrees(-6))

        // The archer taps the foot of a target they know is 30 m away.
        let target = Vec3(0, 30, 0)
        let pixel = try XCTUnwrap(projectWorldPoint(target, pose: truePose, intrinsics: intrinsics))

        // But the app believes the phone is tilted half a degree steeper than it is.
        let believedPose = truePose.applying(pitchBias: .degrees(-0.5))

        // Uncalibrated, that half degree costs metres at 30 m.
        let uncalibrated = try XCTUnwrap(
            GroundPlaneSolver().solve(pixel: pixel, intrinsics: intrinsics, pose: believedPose)
        )
        XCTAssertLessThan(uncalibrated.distance, 29.0,
                          "a half-degree error should be plainly visible at 30 m")

        let result = try RangeCalibration.calibrate(referencePixel: pixel,
                                                    knownDistance: 30,
                                                    intrinsics: intrinsics,
                                                    pose: believedPose,
                                                    mode: .pitchBias)

        XCTAssertEqual(result.pitchBias.degrees, 0.5, accuracy: 0.005)
        XCTAssertEqual(result.achievedDistance, 30, accuracy: 0.001)
        XCTAssertEqual(abs(result.residual), 0, accuracy: 0.001)
        XCTAssertEqual(result.correctedPose.pitch.degrees, -6, accuracy: 0.005)
    }

    func testCalibrationFixesOtherPointsNotJustTheReferenceOne() throws {
        let intrinsics = Fixtures.intrinsics
        let truePose = CameraPose(height: 1.5, heading: .zero, pitch: .degrees(-6))
        let believedPose = truePose.applying(pitchBias: .degrees(-0.5))

        let reference = Vec3(0, 30, 0)
        let referencePixel = try XCTUnwrap(projectWorldPoint(reference, pose: truePose, intrinsics: intrinsics))

        let result = try RangeCalibration.calibrate(referencePixel: referencePixel,
                                                    knownDistance: 30,
                                                    intrinsics: intrinsics,
                                                    pose: believedPose)

        // A second, unrelated point should now solve correctly too — that is what
        // makes one tap worth doing.
        let other = Vec3(4, 45, 0)
        let otherPixel = try XCTUnwrap(projectWorldPoint(other, pose: truePose, intrinsics: intrinsics))

        let before = try XCTUnwrap(
            GroundPlaneSolver().solve(pixel: otherPixel, intrinsics: intrinsics, pose: believedPose)
        )
        let after = try XCTUnwrap(
            GroundPlaneSolver().solve(pixel: otherPixel, intrinsics: intrinsics, pose: result.correctedPose)
        )

        let truthDistance = (4.0 * 4.0 + 45.0 * 45.0).squareRoot()
        XCTAssertGreaterThan(abs(before.distance - truthDistance), 3.0)
        XCTAssertEqual(after.distance, truthDistance, accuracy: 0.05)
    }

    func testHeightCalibrationRecoversTheLensHeight() throws {
        let intrinsics = Fixtures.intrinsics
        let truePose = CameraPose(height: 1.5, heading: .zero, pitch: .degrees(-6))
        let target = Vec3(0, 30, 0)
        let pixel = try XCTUnwrap(projectWorldPoint(target, pose: truePose, intrinsics: intrinsics))

        // The app was told the phone is 2 m up when it is really 1.5 m up. The ray
        // direction does not depend on height, so the height falls out in closed form.
        let believedPose = truePose.withHeight(2.0)

        let result = try RangeCalibration.calibrate(referencePixel: pixel,
                                                    knownDistance: 30,
                                                    intrinsics: intrinsics,
                                                    pose: believedPose,
                                                    mode: .height)

        XCTAssertEqual(result.height, 1.5, accuracy: 0.001)
        XCTAssertEqual(result.achievedDistance, 30, accuracy: 0.001)
        XCTAssertEqual(result.pitchBias.degrees, 0, accuracy: 1e-12)
    }

    func testCalibrationRejectsAPointAboveTheHorizon() {
        let skyPixel = PixelPoint(x: 960, y: 20)
        XCTAssertThrowsError(
            try RangeCalibration.calibrate(referencePixel: skyPixel,
                                           knownDistance: 30,
                                           intrinsics: Fixtures.intrinsics,
                                           pose: Fixtures.pose,
                                           mode: .height)
        ) { error in
            XCTAssertEqual(error as? RangeCalibration.CalibrationError, .referencePointAboveHorizon)
        }
    }

    func testCalibrationRejectsAnImpossibleDistance() throws {
        let intrinsics = Fixtures.intrinsics
        let pose = Fixtures.pose
        // A pixel low in the frame is close to the camera. Claiming it is 500 m
        // away cannot be reconciled within the pitch search bounds.
        let pixel = PixelPoint(x: 960, y: 1050)
        XCTAssertThrowsError(
            try RangeCalibration.calibrate(referencePixel: pixel,
                                           knownDistance: 500,
                                           intrinsics: intrinsics,
                                           pose: pose,
                                           mode: .pitchBias,
                                           searchBounds: .degrees(2))
        )
    }

    func testCalibrationRejectsNonsenseInput() {
        XCTAssertThrowsError(
            try RangeCalibration.calibrate(referencePixel: PixelPoint(x: 960, y: 900),
                                           knownDistance: 0,
                                           intrinsics: Fixtures.intrinsics,
                                           pose: Fixtures.pose)
        ) { error in
            XCTAssertEqual(error as? RangeCalibration.CalibrationError, .invalidInput)
        }
    }
}
