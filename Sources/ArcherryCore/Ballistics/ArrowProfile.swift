import Foundation

/// The flight characteristics of an arrow, as far as a trajectory model needs them.
///
/// Arrow drag is well described by a plain quadratic law: the retardation
/// coefficient `k` in `dv/dx = -k * v` gives an exponential speed decay with
/// distance, `v(x) = v0 * exp(-k*x)`. Archers quote the same thing as "fps lost
/// per yard", which `init(launchSpeed:fpsLostPerYard:)` converts.
public struct ArrowProfile: Codable, Equatable, Sendable {
    /// Speed as the arrow leaves the bow, metres per second.
    public var launchSpeed: Double

    /// Retardation coefficient, per metre. Zero gives a drag-free parabola.
    public var dragCoefficient: Double

    public init(launchSpeed: Double, dragCoefficient: Double) {
        self.launchSpeed = launchSpeed
        self.dragCoefficient = dragCoefficient
    }

    /// Build from the units archers actually use: chronograph speed in feet per
    /// second, and the rule-of-thumb speed loss per yard.
    public init(launchSpeedFPS: Double, fpsLostPerYard: Double = 1.5) {
        let speed = launchSpeedFPS * 0.3048
        // k = (fps lost per metre) / (fps at the muzzle)
        let k = launchSpeedFPS > 0 ? (fpsLostPerYard / 0.9144) / launchSpeedFPS : 0
        self.init(launchSpeed: speed, dragCoefficient: k)
    }

    /// Speed after travelling `distance` metres.
    public func speed(after distance: Double) -> Double {
        launchSpeed * exp(-dragCoefficient * distance)
    }

    /// A fast compound setup: roughly 300 fps.
    public static let compound = ArrowProfile(launchSpeedFPS: 300, fpsLostPerYard: 1.5)
    /// An Olympic recurve: roughly 180 fps.
    public static let recurve = ArrowProfile(launchSpeedFPS: 180, fpsLostPerYard: 1.2)
    /// A traditional longbow: roughly 150 fps with heavier, draggier arrows.
    public static let traditional = ArrowProfile(launchSpeedFPS: 150, fpsLostPerYard: 2.0)
    /// No drag at all. Only useful for checking the integrator against the
    /// closed-form parabola.
    public static let dragFree = ArrowProfile(launchSpeed: 90, dragCoefficient: 0)
}
