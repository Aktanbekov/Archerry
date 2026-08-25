import Foundation

/// A unit quaternion, used to carry the device attitude that CoreMotion reports.
///
/// Stored as `w + xi + yj + zk`, matching `CMQuaternion`'s field layout, so the
/// iOS layer can hand one straight across.
public struct Quat: Codable, Equatable, Hashable, Sendable {
    public var w: Double
    public var x: Double
    public var y: Double
    public var z: Double

    public init(w: Double, x: Double, y: Double, z: Double) {
        self.w = w
        self.x = x
        self.y = y
        self.z = z
    }

    public static let identity = Quat(w: 1, x: 0, y: 0, z: 0)

    /// Rotation of `angle` about a (not necessarily unit) `axis`.
    public init(axis: Vec3, angle: Angle) {
        guard let a = axis.normalized else {
            self = .identity
            return
        }
        let half = angle.radians / 2
        let s = sin(half)
        self.init(w: cos(half), x: a.x * s, y: a.y * s, z: a.z * s)
    }

    public var length: Double {
        (w * w + x * x + y * y + z * z).squareRoot()
    }

    public var normalized: Quat {
        let l = length
        guard l > 1e-12 else { return .identity }
        return Quat(w: w / l, x: x / l, y: y / l, z: z / l)
    }

    public var conjugate: Quat {
        Quat(w: w, x: -x, y: -y, z: -z)
    }

    /// Rotate a vector by this quaternion.
    public func rotate(_ v: Vec3) -> Vec3 {
        let q = normalized
        let u = Vec3(q.x, q.y, q.z)
        let s = q.w
        // v' = 2(u.v)u + (s^2 - u.u)v + 2s(u x v)
        return u * (2 * u.dot(v))
            + v * (s * s - u.dot(u))
            + u.cross(v) * (2 * s)
    }

    public static func * (a: Quat, b: Quat) -> Quat {
        Quat(
            w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
            x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
            y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
            z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w
        )
    }
}
