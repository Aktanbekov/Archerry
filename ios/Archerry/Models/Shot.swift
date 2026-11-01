import Foundation
import CoreGraphics

/// A single analysed arrow.
struct Shot: Identifiable, Hashable {
    let id: UUID
    var date: Date
    /// Horizontal offset from centre in centimetres. Positive = right.
    var xOffset: Double
    /// Vertical offset from centre in centimetres. Positive = high.
    var yOffset: Double
    /// Time from release to impact, seconds.
    var flightTime: Double
    /// Arrow speed in metres per second.
    var speed: Double
    /// Detection confidence, 0...1.
    var confidence: Double
    /// Trajectory-fit confidence, 0...1.
    var trajectoryConfidence: Double

    init(
        id: UUID = UUID(),
        date: Date,
        xOffset: Double,
        yOffset: Double,
        flightTime: Double,
        speed: Double,
        confidence: Double,
        trajectoryConfidence: Double
    ) {
        self.id = id
        self.date = date
        self.xOffset = xOffset
        self.yOffset = yOffset
        self.flightTime = flightTime
        self.speed = speed
        self.confidence = confidence
        self.trajectoryConfidence = trajectoryConfidence
    }

    /// Radial distance from the centre of the face, centimetres.
    var distanceFromCenter: Double {
        (xOffset * xOffset + yOffset * yOffset).squareRoot()
    }

    /// Impact point in unit target space, where (0,0) is dead centre and
    /// ±1 is the outer edge of the face the archer configured.
    var unitPoint: CGPoint {
        let radius = Self.faceRadiusCM
        return CGPoint(x: xOffset / radius, y: -yOffset / radius)
    }

    var ring: TargetRing {
        TargetFace.ring(forDistanceCM: distanceFromCenter, faceRadiusCM: Self.faceRadiusCM)
    }

    /// A 40 cm face.
    static let faceRadiusCM = 20.0

    var speedMPH: Double { speed * 2.2369362921 }
}

/// The five colour bands of a World Archery face.
enum TargetRing: String, CaseIterable, Identifiable {
    case gold = "Gold"
    case red = "Red"
    case blue = "Blue"
    case black = "Black"
    case white = "White"

    var id: String { rawValue }
}

enum TargetFace {
    /// Number of scoring rings from centre to edge.
    static let ringCount = 10

    /// The colour band an impact falls in, given the face in use.
    static func ring(forDistanceCM distance: Double, faceRadiusCM: Double) -> TargetRing {
        let bandWidth = faceRadiusCM / 5
        guard bandWidth > 0 else { return .white }
        let band = min(Int(distance / bandWidth), 4)
        return TargetRing.allCases[band]
    }
}
