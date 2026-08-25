import Foundation

/// Great-circle distance and bearing between geodetic positions.
///
/// Used for the walk-to-it part of retrieval, where the phone has moved far
/// enough from the session origin that it is cleaner to work in coordinates than
/// to trust dead reckoning.
public enum Bearing {

    /// Haversine distance, metres. Uses a mean Earth radius, which is well inside
    /// GPS noise at shooting-range scales.
    public static func distance(from a: GeoPoint, to b: GeoPoint) -> Double {
        let r = 6_371_008.8
        let lat1 = a.latitude * .pi / 180.0
        let lat2 = b.latitude * .pi / 180.0
        let dLat = lat2 - lat1
        let dLon = (b.longitude - a.longitude) * .pi / 180.0

        let sinDLat = sin(dLat / 2)
        let sinDLon = sin(dLon / 2)
        let h = sinDLat * sinDLat + cos(lat1) * cos(lat2) * sinDLon * sinDLon
        return 2 * r * asin(min(1.0, h.squareRoot()))
    }

    /// Initial great-circle bearing from `a` to `b`, clockwise from true north.
    public static func initialBearing(from a: GeoPoint, to b: GeoPoint) -> Angle {
        let lat1 = a.latitude * .pi / 180.0
        let lat2 = b.latitude * .pi / 180.0
        let dLon = (b.longitude - a.longitude) * .pi / 180.0

        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        return Angle(radians: atan2(y, x)).normalizedPositive
    }

    /// Signed turn from `current` heading to `target` heading, in `(-180, 180]`.
    /// Negative means turn left. This is what a "point me at it" arrow needs.
    public static func relativeTurn(from current: Angle, to target: Angle) -> Angle {
        (target - current).normalizedSigned
    }
}
