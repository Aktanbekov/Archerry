import Foundation

/// One sampled point along a flight.
public struct TrajectorySample: Codable, Equatable, Sendable {
    /// Seconds since release.
    public var time: Double
    /// Position in the local world frame, metres.
    public var position: Vec3
    /// Velocity in the local world frame, metres per second.
    public var velocity: Vec3

    public init(time: Double, position: Vec3, velocity: Vec3) {
        self.time = time
        self.position = position
        self.velocity = velocity
    }

    public var speed: Double { velocity.length }
}

/// The computed flight of one arrow.
public struct Trajectory: Codable, Equatable, Sendable {
    public var samples: [TrajectorySample]
    /// Where the arrow met the ground plane.
    public var impact: TrajectorySample
    /// Horizontal distance from launch to impact, metres.
    public var horizontalRange: Double
    /// Highest point reached above the launch height, metres.
    public var maximumOrdinate: Double

    public init(samples: [TrajectorySample], impact: TrajectorySample,
                horizontalRange: Double, maximumOrdinate: Double) {
        self.samples = samples
        self.impact = impact
        self.horizontalRange = horizontalRange
        self.maximumOrdinate = maximumOrdinate
    }
}

/// Integrates an arrow's flight to where it hits the ground.
///
/// This is the open-field fallback. When an arrow flies clean over the target and
/// nobody sees it land there is nothing to mark on a frame, but the launch
/// direction is still recoverable — from the aim line, or from the first few
/// frames of flight — and the bow's speed is known from a chronograph. That is
/// enough to bound the search to a patch of ground instead of a field.
///
/// Treat the output as the centre of a search area, not a spot. Launch-angle
/// error dominates: at 60 m of range, one degree of elevation error moves the
/// impact point by several metres.
public struct TrajectorySolver: Sendable {
    /// Gravitational acceleration, metres per second squared.
    public var gravity: Double
    /// Integration step, seconds.
    public var timeStep: Double
    /// Give up after this many seconds of flight.
    public var maximumFlightTime: Double

    public init(gravity: Double = 9.80665,
                timeStep: Double = 0.001,
                maximumFlightTime: Double = 30.0) {
        self.gravity = gravity
        self.timeStep = timeStep
        self.maximumFlightTime = maximumFlightTime
    }

    /// Integrate a flight from a launch position and direction until the arrow
    /// reaches `groundHeight`.
    ///
    /// - Parameters:
    ///   - launchPosition: world-frame launch point. `z` is height above ground.
    ///   - direction: world-frame launch direction; need not be normalised.
    ///   - profile: speed and drag.
    ///   - groundHeight: the `z` the arrow is considered to have landed at.
    ///   - sampleInterval: how often to record a sample for display. The
    ///     integration step is independent of this.
    public func solve(launchPosition: Vec3,
                      direction: Vec3,
                      profile: ArrowProfile,
                      groundHeight: Double = 0,
                      sampleInterval: Double = 0.02) -> Trajectory? {
        guard let dir = direction.normalized, profile.launchSpeed > 0 else { return nil }
        guard launchPosition.z > groundHeight else { return nil }

        var position = launchPosition
        var velocity = dir * profile.launchSpeed
        var time = 0.0

        var samples: [TrajectorySample] = [
            TrajectorySample(time: 0, position: position, velocity: velocity)
        ]
        var nextSampleTime = sampleInterval
        var maxHeight = position.z

        let k = profile.dragCoefficient
        let g = gravity

        // Acceleration: quadratic drag opposing the velocity, plus gravity.
        // Writing drag as -k*|v|*v makes k the same coefficient that gives the
        // exponential speed decay with distance in `ArrowProfile`.
        func acceleration(_ v: Vec3) -> Vec3 {
            let speed = v.length
            return v * (-k * speed) + Vec3(0, 0, -g)
        }

        while time < maximumFlightTime {
            let previousPosition = position
            let previousVelocity = velocity
            let previousTime = time

            // Classic RK4 on the coupled position/velocity system.
            let h = timeStep
            let k1v = acceleration(velocity)
            let k1p = velocity

            let k2v = acceleration(velocity + k1v * (h / 2))
            let k2p = velocity + k1v * (h / 2)

            let k3v = acceleration(velocity + k2v * (h / 2))
            let k3p = velocity + k2v * (h / 2)

            let k4v = acceleration(velocity + k3v * h)
            let k4p = velocity + k3v * h

            velocity = velocity + (k1v + k2v * 2 + k3v * 2 + k4v) * (h / 6)
            position = position + (k1p + k2p * 2 + k3p * 2 + k4p) * (h / 6)
            time += h

            maxHeight = max(maxHeight, position.z)

            if position.z <= groundHeight {
                // Linear interpolation back to the crossing is plenty here: the
                // step is a millisecond and the arrow is not accelerating hard.
                let dz = previousPosition.z - position.z
                let fraction = dz > 1e-12 ? (previousPosition.z - groundHeight) / dz : 0
                let impactTime = previousTime + h * fraction
                let impactPosition = previousPosition + (position - previousPosition) * fraction
                let impactVelocity = previousVelocity + (velocity - previousVelocity) * fraction
                let impact = TrajectorySample(
                    time: impactTime,
                    position: Vec3(impactPosition.x, impactPosition.y, groundHeight),
                    velocity: impactVelocity
                )
                samples.append(impact)

                let dx = impact.position.x - launchPosition.x
                let dy = impact.position.y - launchPosition.y
                return Trajectory(
                    samples: samples,
                    impact: impact,
                    horizontalRange: (dx * dx + dy * dy).squareRoot(),
                    maximumOrdinate: maxHeight - launchPosition.z
                )
            }

            if time >= nextSampleTime {
                samples.append(TrajectorySample(time: time, position: position, velocity: velocity))
                nextSampleTime += sampleInterval
            }
        }

        return nil
    }

    /// Convenience for the field case: launch from a known height at a compass
    /// bearing and elevation.
    public func solve(launchHeight: Double,
                      heading: Angle,
                      elevation: Angle,
                      profile: ArrowProfile,
                      origin: Vec3 = .zero) -> Trajectory? {
        let ce = elevation.cos
        let direction = Vec3(heading.sin * ce, heading.cos * ce, elevation.sin)
        let start = Vec3(origin.x, origin.y, launchHeight)
        return solve(launchPosition: start, direction: direction, profile: profile)
    }

    /// Search region for an arrow whose flight was never seen to end.
    ///
    /// Runs the nominal trajectory plus the four corner cases from the caller's
    /// stated uncertainty in launch elevation and bearing, and returns an ellipse
    /// that spans them. Elevation error stretches the region downrange; bearing
    /// error stretches it sideways.
    public func searchRegion(launchHeight: Double,
                             heading: Angle,
                             elevation: Angle,
                             profile: ArrowProfile,
                             elevationUncertainty: Angle = .degrees(3),
                             headingUncertainty: Angle = .degrees(3),
                             origin: Vec3 = .zero) -> (centre: Vec3, region: UncertaintyEllipse)? {
        guard let nominal = solve(launchHeight: launchHeight, heading: heading,
                                  elevation: elevation, profile: profile, origin: origin) else {
            return nil
        }

        guard let shortest = solve(launchHeight: launchHeight, heading: heading,
                                   elevation: elevation - elevationUncertainty,
                                   profile: profile, origin: origin),
              let longest = solve(launchHeight: launchHeight, heading: heading,
                                  elevation: elevation + elevationUncertainty,
                                  profile: profile, origin: origin) else {
            return nil
        }

        let downrangeSpread = abs(longest.horizontalRange - shortest.horizontalRange) / 2
        let crossrangeSpread = nominal.horizontalRange * headingUncertainty.radians

        let region = UncertaintyEllipse(semiMajor: max(downrangeSpread, crossrangeSpread),
                                        semiMinor: min(downrangeSpread, crossrangeSpread),
                                        majorAxisBearing: downrangeSpread >= crossrangeSpread
                                            ? heading
                                            : heading + .degrees(90))
        return (centre: nominal.impact.position, region: region)
    }
}
