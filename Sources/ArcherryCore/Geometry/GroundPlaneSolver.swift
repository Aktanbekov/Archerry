import Foundation

/// Where a marked pixel lands on the ground, and how much to trust it.
public struct GroundSolution: Codable, Equatable, Sendable {
    /// Position in the local world frame (`+x` East, `+y` North), on the ground plane `z = 0`.
    public var worldPoint: Vec3
    /// Horizontal distance from the camera, metres.
    public var distance: Double
    /// Compass bearing from the camera to the point.
    public var bearing: Angle
    /// How far below horizontal the ray was pointing. Small values mean a grazing
    /// ray, which is where this method loses its grip.
    public var depression: Angle
    /// 1-sigma search region on the ground.
    public var uncertainty: UncertaintyEllipse
    /// `false` when the ray is grazing enough that the downrange estimate is worth
    /// little — the bearing is still good, so the caller should fall back to
    /// "walk out on this line" or ask for a second mark and triangulate.
    public var isReliable: Bool

    public init(worldPoint: Vec3, distance: Double, bearing: Angle, depression: Angle,
                uncertainty: UncertaintyEllipse, isReliable: Bool) {
        self.worldPoint = worldPoint
        self.distance = distance
        self.bearing = bearing
        self.depression = depression
        self.uncertainty = uncertainty
        self.isReliable = isReliable
    }
}

/// Downrange / cross-range offsets relative to a shooting direction.
public struct RangeOffset: Codable, Equatable, Sendable {
    /// Metres along the shooting direction. Positive is downrange.
    public var downrange: Double
    /// Metres perpendicular to it. Positive is to the right when facing downrange.
    public var crossrange: Double

    public init(downrange: Double, crossrange: Double) {
        self.downrange = downrange
        self.crossrange = crossrange
    }
}

/// Intersects camera rays with the ground plane.
///
/// This is the workhorse for the known-distance range case: the archer marks the
/// arrow on a still frame, and this turns that tap into a position on the ground.
///
/// The accuracy is strongly anisotropic. Writing `h` for the lens height, `d` for
/// the ground distance and `e` for the angular error of the mark:
///
/// - cross-range error is `d * e` — about 5 cm at 50 m for a one-pixel error
/// - downrange error is `(d^2 + h^2)/h * e` — about 1.7 m under the same conditions
///
/// The ratio of the two is `(d^2 + h^2)/(h*d)`, which never drops below 2, so the
/// downrange direction is always the weak one. Two things improve it a lot:
/// mounting the camera higher (the error falls roughly as `1/h`), and taking a
/// second mark from a few metres to the side and running `Triangulation`.
public struct GroundPlaneSolver: Sendable {

    public struct Configuration: Codable, Equatable, Sendable {
        /// 1-sigma angular error of a mark, expressed in pixels of the frame. Covers
        /// the user's tap precision, residual lens distortion and attitude noise.
        /// 1.5 px is a reasonable default for a deliberate tap on a still frame.
        public var markErrorPixels: Double

        /// 1-sigma error in the camera's pitch. Dominated by how well the lens
        /// height and device attitude are known; `RangeCalibration` shrinks it.
        public var pitchErrorDegrees: Double

        /// A solution is flagged unreliable once its downrange 1-sigma error
        /// exceeds this fraction of the distance itself.
        public var reliabilityThreshold: Double

        public init(markErrorPixels: Double = 1.5,
                    pitchErrorDegrees: Double = 0.3,
                    reliabilityThreshold: Double = 0.35) {
            self.markErrorPixels = markErrorPixels
            self.pitchErrorDegrees = pitchErrorDegrees
            self.reliabilityThreshold = reliabilityThreshold
        }

        public static let `default` = Configuration()
    }

    public var configuration: Configuration

    public init(configuration: Configuration = .default) {
        self.configuration = configuration
    }

    /// Solve a marked pixel to a ground position.
    ///
    /// Returns `nil` when the ray points at or above the horizon, which means the
    /// mark is on something above the ground rather than on the ground itself.
    /// Callers must handle that case: it is what happens when the user taps the
    /// sky, or the arrow is stuck in a target face rather than in the dirt.
    public func solve(pixel: PixelPoint,
                      intrinsics: CameraIntrinsics,
                      pose: CameraPose) -> GroundSolution? {
        let ray = pose.worldRay(for: pixel, intrinsics: intrinsics)
        return solve(worldRay: ray, intrinsics: intrinsics, pose: pose)
    }

    /// Solve a world-frame ray to a ground position.
    public func solve(worldRay ray: Vec3,
                      intrinsics: CameraIntrinsics,
                      pose: CameraPose) -> GroundSolution? {
        let h = pose.height
        guard h > 1e-6 else { return nil }
        guard let dir = ray.normalized else { return nil }
        // Pointing up or dead level: never meets the ground.
        guard dir.z < -1e-9 else { return nil }

        let t = h / (-dir.z)
        let point = Vec3(pose.position.x + dir.x * t,
                         pose.position.y + dir.y * t,
                         0)

        let dx = point.x - pose.position.x
        let dy = point.y - pose.position.y
        let d = (dx * dx + dy * dy).squareRoot()
        let bearing = Angle(radians: atan2(dx, dy)).normalizedPositive
        let depression = Angle(radians: atan2(h, d))

        // Propagate angular error. The two partials are derived from d = h/tan(theta):
        //   dd/dtheta = -(d^2 + h^2)/h    (downrange, along the bearing)
        //   lateral   =  d                (cross-range)
        let angularError = totalAngularError(intrinsics: intrinsics)
        let downrangeSigma = ((d * d + h * h) / h) * angularError
        let crossrangeSigma = d * angularError

        let ellipse = UncertaintyEllipse(semiMajor: downrangeSigma,
                                         semiMinor: crossrangeSigma,
                                         majorAxisBearing: bearing)

        let reliable = d > 1e-6 && downrangeSigma <= configuration.reliabilityThreshold * d

        return GroundSolution(worldPoint: point,
                              distance: d,
                              bearing: bearing,
                              depression: depression,
                              uncertainty: ellipse,
                              isReliable: reliable)
    }

    /// Combined 1-sigma angular error of a mark, in radians.
    public func totalAngularError(intrinsics: CameraIntrinsics) -> Double {
        let pixelTerm = configuration.markErrorPixels * intrinsics.verticalInstantaneousFieldOfView.radians
        let pitchTerm = Angle.degrees(configuration.pitchErrorDegrees).radians
        return (pixelTerm * pixelTerm + pitchTerm * pitchTerm).squareRoot()
    }

    /// The distance beyond which solutions stop being reliable for this setup.
    ///
    /// Solving `(d^2 + h^2)/h * e = k*d` for `d` gives the far root of
    /// `e*d^2 - k*h*d + e*h^2 = 0`. Useful to show the archer up front: "from this
    /// camera height, marks past about N metres need a second angle".
    public func reliableDistanceLimit(intrinsics: CameraIntrinsics, height h: Double) -> Double {
        let e = totalAngularError(intrinsics: intrinsics)
        let k = configuration.reliabilityThreshold
        guard e > 1e-12, h > 1e-9 else { return .infinity }
        let disc = (k * h) * (k * h) - 4 * e * e * h * h
        guard disc > 0 else { return 0 }
        return (k * h + disc.squareRoot()) / (2 * e)
    }
}

public extension GroundSolution {
    /// Re-express this position as downrange / cross-range offsets from a shooting
    /// position facing along `shootingHeading` — the form an archer actually thinks
    /// in ("four metres long, three metres right").
    func offset(fromShootingPosition origin: Vec3, shootingHeading: Angle) -> RangeOffset {
        let dx = worldPoint.x - origin.x
        let dy = worldPoint.y - origin.y
        // Unit vector downrange, and the one 90 degrees clockwise from it.
        let fx = shootingHeading.sin
        let fy = shootingHeading.cos
        let rx = shootingHeading.cos
        let ry = -shootingHeading.sin
        return RangeOffset(downrange: dx * fx + dy * fy,
                           crossrange: dx * rx + dy * ry)
    }
}
