import Foundation

/// Removes the dominant systematic error from ground-plane solving.
///
/// Everything downstream of `GroundPlaneSolver` is only as good as the camera's
/// pitch and lens height, and both are hard to know precisely: the phone sits in
/// a clamp at an unmeasured angle, and "how high is the lens" is a guess. A
/// half-degree pitch error at 50 m is worth about 3 m of downrange error, which
/// dwarfs the per-pixel noise.
///
/// The fix is one tap. The archer taps the base of a target whose distance they
/// already know — every marked range has one — and this solves for the single
/// parameter that makes the geometry agree with that known distance.
public enum RangeCalibration {

    /// Which parameter to absorb the error into.
    public enum Mode: String, Codable, Sendable {
        /// Adjust the camera pitch. The right choice when the lens height was
        /// measured but the mount angle was not — the usual case.
        case pitchBias
        /// Adjust the effective lens height. Useful when the phone is level on a
        /// tripod of unknown height, or the ground slopes gently.
        case height
    }

    public struct Result: Codable, Equatable, Sendable {
        /// Pitch correction to add to the raw pose. Zero in `.height` mode.
        public var pitchBias: Angle
        /// Corrected lens height. Equal to the input height in `.pitchBias` mode.
        public var height: Double
        /// The pose with the correction applied — pass this to `GroundPlaneSolver`.
        public var correctedPose: CameraPose
        /// Distance the corrected pose produces for the reference tap. Should match
        /// the known distance to within a millimetre; a larger value means the solve
        /// hit its bounds.
        public var achievedDistance: Double
        /// Difference between `achievedDistance` and the known distance.
        public var residual: Double

        public init(pitchBias: Angle, height: Double, correctedPose: CameraPose,
                    achievedDistance: Double, residual: Double) {
            self.pitchBias = pitchBias
            self.height = height
            self.correctedPose = correctedPose
            self.achievedDistance = achievedDistance
            self.residual = residual
        }
    }

    public enum CalibrationError: Error, Equatable {
        /// The tapped pixel points at or above the horizon even at maximum
        /// downward correction — the tap was probably not on the ground.
        case referencePointAboveHorizon
        /// No pitch within the search bounds reproduces the known distance. The
        /// known distance is likely wrong, or the lens height is badly off.
        case outOfRange(closestDistance: Double)
        case invalidInput
    }

    /// Solve for the correction that makes `referencePixel` land at `knownDistance`.
    ///
    /// - Parameters:
    ///   - referencePixel: where the archer tapped — the point where the target
    ///     stand meets the ground, not the centre of the face.
    ///   - knownDistance: horizontal distance from the camera to that point, metres.
    ///   - searchBounds: how far the pitch is allowed to move. The default of
    ///     +/-20 degrees is far more than any real mount error, and bounding it
    ///     keeps a mistyped distance from producing a wild pose.
    public static func calibrate(referencePixel: PixelPoint,
                                 knownDistance: Double,
                                 intrinsics: CameraIntrinsics,
                                 pose: CameraPose,
                                 mode: Mode = .pitchBias,
                                 searchBounds: Angle = .degrees(20)) throws -> Result {
        guard knownDistance > 0.01, pose.height > 1e-6 else {
            throw CalibrationError.invalidInput
        }

        switch mode {
        case .height:
            return try calibrateHeight(referencePixel: referencePixel,
                                       knownDistance: knownDistance,
                                       intrinsics: intrinsics,
                                       pose: pose)
        case .pitchBias:
            return try calibratePitch(referencePixel: referencePixel,
                                      knownDistance: knownDistance,
                                      intrinsics: intrinsics,
                                      pose: pose,
                                      searchBounds: searchBounds)
        }
    }

    // MARK: - Height

    private static func calibrateHeight(referencePixel: PixelPoint,
                                        knownDistance: Double,
                                        intrinsics: CameraIntrinsics,
                                        pose: CameraPose) throws -> Result {
        let ray = pose.worldRay(for: referencePixel, intrinsics: intrinsics)
        guard let dir = ray.normalized, dir.z < -1e-9 else {
            throw CalibrationError.referencePointAboveHorizon
        }
        // Changing the height does not move the ray, so the depression angle is
        // fixed and h follows in closed form from d = h / tan(depression).
        let horizontal = (dir.x * dir.x + dir.y * dir.y).squareRoot()
        let depression = atan2(-dir.z, horizontal)
        let h = knownDistance * archerryTan(depression)
        guard h.isFinite, h > 1e-6 else {
            throw CalibrationError.outOfRange(closestDistance: 0)
        }

        let corrected = pose.withHeight(h)
        let solver = GroundPlaneSolver()
        let achieved = solver.solve(pixel: referencePixel, intrinsics: intrinsics, pose: corrected)?.distance ?? 0
        return Result(pitchBias: .zero,
                      height: h,
                      correctedPose: corrected,
                      achievedDistance: achieved,
                      residual: achieved - knownDistance)
    }

    // MARK: - Pitch

    private static func calibratePitch(referencePixel: PixelPoint,
                                       knownDistance: Double,
                                       intrinsics: CameraIntrinsics,
                                       pose: CameraPose,
                                       searchBounds: Angle) throws -> Result {
        let solver = GroundPlaneSolver()

        // Distance is monotonically increasing in pitch bias: tilting the camera up
        // pushes the ray toward the horizon and the intersection further away.
        // Rays above the horizon are treated as infinitely far, which keeps that
        // monotonicity intact and lets a plain bisection do the work.
        func distance(forBias bias: Angle) -> Double {
            let p = pose.applying(pitchBias: bias)
            guard let s = solver.solve(pixel: referencePixel, intrinsics: intrinsics, pose: p) else {
                return .infinity
            }
            return s.distance
        }

        var low = -searchBounds
        var high = searchBounds

        let dLow = distance(forBias: low)
        let dHigh = distance(forBias: high)

        guard dLow.isFinite else {
            // Even pitched fully down the ray misses the ground: it cannot be a
            // ground point under any correction inside the bounds.
            throw CalibrationError.referencePointAboveHorizon
        }
        guard dLow <= knownDistance else {
            throw CalibrationError.outOfRange(closestDistance: dLow)
        }
        guard dHigh >= knownDistance else {
            throw CalibrationError.outOfRange(closestDistance: dHigh)
        }

        // 60 halvings takes a 40-degree bracket well below any meaningful precision.
        for _ in 0..<60 {
            let mid = (low + high) / 2.0
            if distance(forBias: mid) < knownDistance {
                low = mid
            } else {
                high = mid
            }
        }

        let bias = (low + high) / 2.0
        let corrected = pose.applying(pitchBias: bias)
        let achieved = distance(forBias: bias)
        return Result(pitchBias: bias,
                      height: pose.height,
                      correctedPose: corrected,
                      achievedDistance: achieved,
                      residual: achieved - knownDistance)
    }
}
