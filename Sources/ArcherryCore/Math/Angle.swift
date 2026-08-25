import Foundation

// Free wrappers around the libm trig functions.
//
// `Angle` exposes `sin`/`cos`/`tan` as properties, which shadows the global
// functions of the same name inside the type's scope. Routing through these
// distinctly named wrappers keeps the calls unambiguous, and avoids a
// `Foundation.sin(...)` qualification that does not resolve on Linux (where
// libm lives in the `Glibc` module rather than `Foundation`).
@inline(__always) func archerrySin(_ x: Double) -> Double { sin(x) }
@inline(__always) func archerryCos(_ x: Double) -> Double { cos(x) }
@inline(__always) func archerryTan(_ x: Double) -> Double { tan(x) }

/// An angle carried with its unit attached.
///
/// Mixing degrees and radians is the single most common source of silent errors
/// in camera-geometry code, so every angular quantity in ArcherryCore is an
/// `Angle` rather than a bare `Double`.
public struct Angle: Codable, Equatable, Hashable, Sendable {
    public var radians: Double

    public init(radians: Double) {
        self.radians = radians
    }

    public static func radians(_ value: Double) -> Angle {
        Angle(radians: value)
    }

    public static func degrees(_ value: Double) -> Angle {
        Angle(radians: value * .pi / 180.0)
    }

    public var degrees: Double {
        radians * 180.0 / .pi
    }

    public static let zero = Angle(radians: 0)

    public var sin: Double { archerrySin(radians) }
    public var cos: Double { archerryCos(radians) }
    public var tan: Double { archerryTan(radians) }

    /// Wrapped into `(-pi, pi]`. Use for differences between two headings.
    public var normalizedSigned: Angle {
        var r = radians.truncatingRemainder(dividingBy: 2 * .pi)
        if r > .pi { r -= 2 * .pi }
        if r <= -.pi { r += 2 * .pi }
        return Angle(radians: r)
    }

    /// Wrapped into `[0, 2pi)`. Use for compass headings.
    public var normalizedPositive: Angle {
        var r = radians.truncatingRemainder(dividingBy: 2 * .pi)
        if r < 0 { r += 2 * .pi }
        return Angle(radians: r)
    }

    public static func + (a: Angle, b: Angle) -> Angle { Angle(radians: a.radians + b.radians) }
    public static func - (a: Angle, b: Angle) -> Angle { Angle(radians: a.radians - b.radians) }
    public static prefix func - (a: Angle) -> Angle { Angle(radians: -a.radians) }
    public static func * (a: Angle, s: Double) -> Angle { Angle(radians: a.radians * s) }
    public static func * (s: Double, a: Angle) -> Angle { Angle(radians: a.radians * s) }
    public static func / (a: Angle, s: Double) -> Angle { Angle(radians: a.radians / s) }

    public static func < (a: Angle, b: Angle) -> Bool { a.radians < b.radians }
}

extension Angle: Comparable {}

extension Angle: CustomStringConvertible {
    public var description: String {
        String(format: "%.3f deg", degrees)
    }
}
