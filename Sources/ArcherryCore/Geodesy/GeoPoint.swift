import Foundation

/// A geodetic position on the WGS-84 ellipsoid.
public struct GeoPoint: Codable, Equatable, Hashable, Sendable {
    /// Degrees north of the equator.
    public var latitude: Double
    /// Degrees east of the prime meridian.
    public var longitude: Double
    /// Metres above the ellipsoid.
    public var altitude: Double
    /// Horizontal accuracy reported by the fix, metres. Negative means unknown.
    public var horizontalAccuracy: Double

    public init(latitude: Double, longitude: Double, altitude: Double = 0,
                horizontalAccuracy: Double = -1) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.horizontalAccuracy = horizontalAccuracy
    }
}

public enum WGS84 {
    /// Semi-major axis, metres.
    public static let semiMajorAxis = 6_378_137.0
    /// Flattening.
    public static let flattening = 1.0 / 298.257223563
    /// Semi-minor axis, metres.
    public static let semiMinorAxis = semiMajorAxis * (1 - flattening)
    /// First eccentricity squared.
    public static let eccentricitySquared = flattening * (2 - flattening)
}
