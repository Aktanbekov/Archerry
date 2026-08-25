import Foundation

/// Converts between geodetic coordinates and the flat local frame the rest of the
/// engine works in.
///
/// Every session pins an origin — the shooting position — and from then on all
/// geometry happens in metres East / North / Up about that origin. Over the few
/// hundred metres a shooting session spans, treating that tangent plane as flat
/// costs well under a centimetre, and it keeps the camera maths free of any
/// spherical trigonometry.
public struct LocalTangentPlane: Codable, Equatable, Sendable {
    /// The geodetic position that maps to `Vec3.zero`.
    public let origin: GeoPoint

    public init(origin: GeoPoint) {
        self.origin = origin
    }

    /// Metres per degree of latitude and of longitude at the origin, from the
    /// local radii of curvature of the ellipsoid.
    private var metresPerDegree: (latitude: Double, longitude: Double) {
        let lat = origin.latitude * .pi / 180.0
        let sinLat = sin(lat)
        let a = WGS84.semiMajorAxis
        let e2 = WGS84.eccentricitySquared
        let denom = 1 - e2 * sinLat * sinLat

        // Meridional radius of curvature.
        let m = a * (1 - e2) / pow(denom, 1.5)
        // Radius of curvature in the prime vertical.
        let n = a / denom.squareRoot()

        let perDegLat = m * .pi / 180.0
        let perDegLon = n * cos(lat) * .pi / 180.0
        return (perDegLat, perDegLon)
    }

    /// Geodetic position to local East / North / Up metres.
    public func toLocal(_ point: GeoPoint) -> Vec3 {
        let scale = metresPerDegree
        let east = (point.longitude - origin.longitude) * scale.longitude
        let north = (point.latitude - origin.latitude) * scale.latitude
        let up = point.altitude - origin.altitude
        return Vec3(east, north, up)
    }

    /// Local East / North / Up metres back to a geodetic position.
    public func toGeodetic(_ local: Vec3) -> GeoPoint {
        let scale = metresPerDegree
        let longitude = origin.longitude + (scale.longitude != 0 ? local.x / scale.longitude : 0)
        let latitude = origin.latitude + (scale.latitude != 0 ? local.y / scale.latitude : 0)
        return GeoPoint(latitude: latitude,
                        longitude: longitude,
                        altitude: origin.altitude + local.z)
    }
}
