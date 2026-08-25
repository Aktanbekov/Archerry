import Foundation

/// The ground-plane region an arrow is likely to be in, as a 1-sigma ellipse.
///
/// For a single mark from a single camera position this ellipse is always long
/// and thin, with the long axis pointing away from the camera. That is not a
/// modelling artefact — it is the geometry — and it is what the retrieval UI
/// should reflect: walk out along the bearing, then sweep back and forth over
/// the long axis rather than hunting around a point.
public struct UncertaintyEllipse: Codable, Equatable, Sendable {
    /// 1-sigma extent along the long axis, metres.
    public var semiMajor: Double
    /// 1-sigma extent along the short axis, metres.
    public var semiMinor: Double
    /// Compass bearing of the long axis.
    public var majorAxisBearing: Angle

    public init(semiMajor: Double, semiMinor: Double, majorAxisBearing: Angle) {
        // Keep the invariant that major >= minor, swapping the axis by 90 degrees
        // if the caller passes them the other way round.
        if semiMajor >= semiMinor {
            self.semiMajor = semiMajor
            self.semiMinor = semiMinor
            self.majorAxisBearing = majorAxisBearing.normalizedPositive
        } else {
            self.semiMajor = semiMinor
            self.semiMinor = semiMajor
            self.majorAxisBearing = (majorAxisBearing + .degrees(90)).normalizedPositive
        }
    }

    /// A circular ellipse of the given radius.
    public static func circle(radius: Double) -> UncertaintyEllipse {
        UncertaintyEllipse(semiMajor: radius, semiMinor: radius, majorAxisBearing: .zero)
    }

    /// How elongated the region is. Above roughly 3 the retrieval UI should
    /// suggest sweeping a line rather than searching a spot.
    public var elongation: Double {
        semiMinor > 1e-9 ? semiMajor / semiMinor : .infinity
    }

    /// Area of the 1-sigma ellipse, square metres.
    public var area: Double {
        .pi * semiMajor * semiMinor
    }

    /// Radius of the circle that covers the same area — handy for a single
    /// "search within about N metres" number.
    public var equivalentRadius: Double {
        (semiMajor * semiMinor).squareRoot()
    }

    /// Scale both axes, e.g. by 2 for a roughly 86% containment region.
    public func scaled(by factor: Double) -> UncertaintyEllipse {
        UncertaintyEllipse(semiMajor: semiMajor * factor,
                           semiMinor: semiMinor * factor,
                           majorAxisBearing: majorAxisBearing)
    }
}
