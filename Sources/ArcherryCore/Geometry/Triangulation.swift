import Foundation

/// A position fixed by crossing two bearings.
public struct TriangulationFix: Codable, Equatable, Sendable {
    /// Best estimate, the midpoint of the two rays' closest approach.
    public var point: Vec3
    /// How close the two rays actually came to meeting, metres. Rays that should
    /// intersect but do not are the signal that one of the marks is wrong, so this
    /// is the number to threshold on before trusting the fix.
    public var residual: Double
    /// Angle between the two rays. Near zero means the two viewpoints were too
    /// close together to add information.
    public var crossingAngle: Angle
    /// Distance from each camera along its own ray.
    public var range1: Double
    public var range2: Double
    /// Combined search region.
    public var uncertainty: UncertaintyEllipse

    public init(point: Vec3, residual: Double, crossingAngle: Angle,
                range1: Double, range2: Double, uncertainty: UncertaintyEllipse) {
        self.point = point
        self.residual = residual
        self.crossingAngle = crossingAngle
        self.range1 = range1
        self.range2 = range2
        self.uncertainty = uncertainty
    }
}

/// Crosses two sightings of the same arrow taken from different positions.
///
/// A single mark localises an arrow precisely across the line of sight and poorly
/// along it. Two marks taken from positions a few metres apart cross two of the
/// *precise* directions, so the fix inherits the good axis from both and the weak
/// downrange axis drops out. In practice: mark the arrow, walk ten paces to the
/// side, mark it again on a second frame. That is worth far more than any amount
/// of refinement to a single-frame solve.
public enum Triangulation {

    public enum TriangulationError: Error, Equatable {
        /// The two lines of sight are too close to parallel to cross usefully.
        /// Move further to the side and take the second mark again.
        case insufficientBaseline(crossingAngle: Angle)
        /// The crossing point falls behind one of the cameras.
        case pointBehindCamera
        case invalidInput
    }

    /// Smallest crossing angle worth accepting. Below about 5 degrees the fix
    /// degenerates back toward the single-mark case.
    public static let minimumCrossingAngle = Angle.degrees(5)

    /// Cross two world-frame rays.
    ///
    /// - Parameters:
    ///   - origin1/direction1: first camera position and line of sight.
    ///   - origin2/direction2: second camera position and line of sight.
    ///   - angularError: 1-sigma angular error of each sighting, in radians. Used
    ///     to size the resulting search region.
    public static func fix(origin1: Vec3, direction1: Vec3,
                           origin2: Vec3, direction2: Vec3,
                           angularError: Double = 0.002,
                           minimumCrossingAngle: Angle = Triangulation.minimumCrossingAngle) throws -> TriangulationFix {
        guard let d1 = direction1.normalized, let d2 = direction2.normalized else {
            throw TriangulationError.invalidInput
        }

        let crossing = d1.angle(to: d2)
        // Treat rays that are near-parallel in either sense as degenerate.
        let effectiveCrossing = Angle(radians: min(crossing.radians, Double.pi - crossing.radians))
        guard effectiveCrossing >= minimumCrossingAngle else {
            throw TriangulationError.insufficientBaseline(crossingAngle: effectiveCrossing)
        }

        // Closest approach of two skew lines.
        let w = origin1 - origin2
        let b = d1.dot(d2)
        let d = d1.dot(w)
        let e = d2.dot(w)
        let denom = 1.0 - b * b
        guard abs(denom) > 1e-12 else {
            throw TriangulationError.insufficientBaseline(crossingAngle: effectiveCrossing)
        }

        let s = (b * e - d) / denom
        let t = (e - b * d) / denom

        guard s > 0, t > 0 else {
            throw TriangulationError.pointBehindCamera
        }

        let p1 = origin1 + d1 * s
        let p2 = origin2 + d2 * t
        let midpoint = (p1 + p2) * 0.5
        let residual = p1.distance(to: p2)

        // Each sighting pins the point to within about `range * angularError`
        // across its own line of sight. Crossing them at angle `theta` leaves an
        // along-track slack that grows as 1/sin(theta).
        let sinTheta = max(effectiveCrossing.sin, 1e-6)
        let across1 = s * angularError
        let across2 = t * angularError
        let semiMinor = min(across1, across2)
        let semiMajor = ((across1 * across1 + across2 * across2).squareRoot()) / sinTheta

        // Long axis lies along the bisector of the two lines of sight.
        let bisector = (d1 + d2).normalized ?? d1
        let bearing = CameraPose.bearing(of: bisector)
        let ellipse = UncertaintyEllipse(semiMajor: semiMajor,
                                         semiMinor: semiMinor,
                                         majorAxisBearing: bearing)

        return TriangulationFix(point: midpoint,
                                residual: residual,
                                crossingAngle: effectiveCrossing,
                                range1: s,
                                range2: t,
                                uncertainty: ellipse)
    }

    /// Cross two marks made on two frames, resolving each pixel through its own
    /// camera pose. This is the entry point the app uses.
    public static func fix(pixel1: PixelPoint, intrinsics1: CameraIntrinsics, pose1: CameraPose,
                           pixel2: PixelPoint, intrinsics2: CameraIntrinsics, pose2: CameraPose,
                           angularError: Double = 0.002) throws -> TriangulationFix {
        let r1 = pose1.worldRay(for: pixel1, intrinsics: intrinsics1)
        let r2 = pose2.worldRay(for: pixel2, intrinsics: intrinsics2)
        return try fix(origin1: pose1.position, direction1: r1,
                       origin2: pose2.position, direction2: r2,
                       angularError: angularError)
    }
}
