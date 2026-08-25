import Foundation

/// How to go about finding one arrow.
public enum SearchPattern: String, Codable, Sendable {
    /// The position is tight enough to walk to. Look within a couple of metres.
    case spot
    /// The position is precise across the line of sight but vague along it. Walk
    /// out on the bearing and sweep back and forth over the long axis. This is the
    /// normal case for a single mark at any real distance, and saying so plainly
    /// beats showing a confident dot in the wrong place.
    case sweepLine
    /// Little better than a direction. Worth taking a second mark from a few
    /// metres to the side and crossing them before walking anywhere.
    case wideArea
}

/// Turn-by-turn for walking to one arrow.
public struct RetrievalDirections: Codable, Equatable, Sendable {
    /// Metres from where the archer is standing now.
    public var distance: Double
    /// Compass bearing to the arrow.
    public var bearing: Angle
    /// Signed turn from the direction the archer is currently facing. Negative is
    /// a left turn.
    public var relativeTurn: Angle
    /// How to search once they get there.
    public var pattern: SearchPattern
    /// Radius of the circle covering the same area as the search region, metres.
    public var searchRadius: Double
    /// Extent to sweep along the long axis, metres. Only meaningful for `.sweepLine`.
    public var sweepLength: Double
    /// Bearing of the sweep axis.
    public var sweepBearing: Angle

    public init(distance: Double, bearing: Angle, relativeTurn: Angle,
                pattern: SearchPattern, searchRadius: Double,
                sweepLength: Double, sweepBearing: Angle) {
        self.distance = distance
        self.bearing = bearing
        self.relativeTurn = relativeTurn
        self.pattern = pattern
        self.searchRadius = searchRadius
        self.sweepLength = sweepLength
        self.sweepBearing = sweepBearing
    }

    /// One line for the top of the retrieval screen.
    public var instruction: String {
        // Built by interpolation rather than String(format:) with %@, which does
        // not bridge a Swift String reliably off Apple platforms.
        func whole(_ value: Double) -> String {
            String(Int(value.rounded()))
        }

        let turn = relativeTurn.degrees
        let direction: String
        if abs(turn) < 10 {
            direction = "straight ahead"
        } else if turn > 0 {
            direction = "\(whole(turn)) deg right"
        } else {
            direction = "\(whole(-turn)) deg left"
        }

        let lead = "\(whole(distance)) m \(direction)"
        switch pattern {
        case .spot:
            return lead + ", then look within \(whole(max(1, searchRadius))) m"
        case .sweepLine:
            return lead + ", then sweep \(whole(sweepLength)) m along the line"
        case .wideArea:
            return lead + ", roughly. Mark it again from the side to narrow it down"
        }
    }
}

/// Works out how to walk to a marked arrow.
///
/// The shape of the uncertainty, not just its size, decides the advice. A single
/// mark localises an arrow well sideways and badly in depth, so the honest
/// instruction is usually "walk out on this bearing and sweep", not "go to this
/// point" — and telling the archer that is more useful than a precise-looking dot
/// that is ten metres out.
public enum RetrievalGuidance {

    /// Above this elongation the region is a line rather than a patch.
    public static let sweepElongationThreshold = 3.0
    /// Above this radius even a round region is too big to call a spot.
    public static let wideAreaRadiusThreshold = 8.0

    /// Directions from a position in the session's local frame.
    ///
    /// - Parameters:
    ///   - observer: where the archer is now, in local metres.
    ///   - facing: the heading they are currently facing.
    ///   - target: the arrow's estimated position, in local metres.
    ///   - uncertainty: the search region, if one is known.
    public static func directions(from observer: Vec3,
                                  facing: Angle,
                                  to target: Vec3,
                                  uncertainty: UncertaintyEllipse?) -> RetrievalDirections {
        let dx = target.x - observer.x
        let dy = target.y - observer.y
        let distance = (dx * dx + dy * dy).squareRoot()
        let bearing = Angle(radians: atan2(dx, dy)).normalizedPositive
        let turn = Bearing.relativeTurn(from: facing, to: bearing)

        let ellipse = uncertainty ?? .circle(radius: 2)
        // Two sigma covers about 86% of a 2-D normal, which is the right amount of
        // ground to promise to walk over.
        let region = ellipse.scaled(by: 2)

        let pattern: SearchPattern
        if region.elongation >= sweepElongationThreshold {
            pattern = region.semiMajor > wideAreaRadiusThreshold * 3 ? .wideArea : .sweepLine
        } else if region.equivalentRadius > wideAreaRadiusThreshold {
            pattern = .wideArea
        } else {
            pattern = .spot
        }

        return RetrievalDirections(distance: distance,
                                   bearing: bearing,
                                   relativeTurn: turn,
                                   pattern: pattern,
                                   searchRadius: region.equivalentRadius,
                                   sweepLength: 2 * region.semiMajor,
                                   sweepBearing: region.majorAxisBearing)
    }

    /// Directions from a GPS fix, for when the archer has walked far enough that
    /// the local frame needs re-anchoring.
    public static func directions(from observer: GeoPoint,
                                  facing: Angle,
                                  to target: GeoPoint,
                                  uncertainty: UncertaintyEllipse?) -> RetrievalDirections {
        let plane = LocalTangentPlane(origin: observer)
        return directions(from: .zero,
                          facing: facing,
                          to: plane.toLocal(target),
                          uncertainty: uncertainty)
    }

    /// Directions to every outstanding arrow in a session, nearest first, so the
    /// archer picks them up in a sensible order instead of criss-crossing the field.
    public static func route(for session: ShootingSession,
                             from observer: Vec3,
                             facing: Angle) -> [(shot: Shot, directions: RetrievalDirections)] {
        session.outstandingShots
            .compactMap { shot -> (shot: Shot, directions: RetrievalDirections)? in
                guard let position = shot.bestPosition else { return nil }
                let d = directions(from: observer,
                                   facing: facing,
                                   to: position,
                                   uncertainty: shot.bestUncertainty)
                return (shot: shot, directions: d)
            }
            .sorted { $0.directions.distance < $1.directions.distance }
    }
}
