import Foundation

/// A 3-component vector.
///
/// Hand-rolled rather than `simd` so the package builds and tests on Linux CI
/// as well as on Apple platforms.
public struct Vec3: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double

    public init(_ x: Double, _ y: Double, _ z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }

    public init(x: Double, y: Double, z: Double) {
        self.init(x, y, z)
    }

    public static let zero = Vec3(0, 0, 0)

    public var lengthSquared: Double { x * x + y * y + z * z }
    public var length: Double { lengthSquared.squareRoot() }

    /// Unit vector in the same direction, or `nil` for a zero-length vector.
    public var normalized: Vec3? {
        let l = length
        guard l > 1e-12 else { return nil }
        return self / l
    }

    public func dot(_ other: Vec3) -> Double {
        x * other.x + y * other.y + z * other.z
    }

    public func cross(_ other: Vec3) -> Vec3 {
        Vec3(
            y * other.z - z * other.y,
            z * other.x - x * other.z,
            x * other.y - y * other.x
        )
    }

    public func distance(to other: Vec3) -> Double {
        (self - other).length
    }

    /// Angle between two vectors, clamped against floating point overshoot.
    public func angle(to other: Vec3) -> Angle {
        let denom = length * other.length
        guard denom > 1e-12 else { return .zero }
        let c = min(1.0, max(-1.0, dot(other) / denom))
        return Angle(radians: acos(c))
    }

    public static func + (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x + b.x, a.y + b.y, a.z + b.z) }
    public static func - (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x - b.x, a.y - b.y, a.z - b.z) }
    public static prefix func - (a: Vec3) -> Vec3 { Vec3(-a.x, -a.y, -a.z) }
    public static func * (a: Vec3, s: Double) -> Vec3 { Vec3(a.x * s, a.y * s, a.z * s) }
    public static func * (s: Double, a: Vec3) -> Vec3 { a * s }
    public static func / (a: Vec3, s: Double) -> Vec3 { Vec3(a.x / s, a.y / s, a.z / s) }
    public static func += (a: inout Vec3, b: Vec3) { a = a + b }
    public static func -= (a: inout Vec3, b: Vec3) { a = a - b }
}

extension Vec3: CustomStringConvertible {
    public var description: String {
        String(format: "(%.4f, %.4f, %.4f)", x, y, z)
    }
}
