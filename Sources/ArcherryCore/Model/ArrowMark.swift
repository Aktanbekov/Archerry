import Foundation

/// Where an arrow was seen, and whether it has been picked up.
///
/// The pixel position on a named reference frame is the primary record and the
/// world position is derived from it. That ordering is deliberate: people find
/// things from a photograph far more easily than from a coordinate, so the app's
/// main answer to "where is my arrow" is a still of the range with a pin on it.
/// The solved position is what powers the distance readout and the walk-to-it
/// compass on top of that.
public struct ArrowMark: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID

    /// Identifier of the still the archer marked, so the app can show that exact
    /// frame again with the pin on it.
    public var referenceFrameID: String
    /// Seconds into the session recording that the still was taken from.
    public var referenceFrameTime: Double
    /// Where on that still the arrow is.
    public var pixel: PixelPoint

    /// How the mark was made.
    public var source: Source

    /// Solved ground position in the session's local frame, when one could be
    /// computed. Nil for a mark above the horizon, or when the pose was unknown.
    public var solvedPosition: Vec3?
    /// Search region around `solvedPosition`.
    public var uncertainty: UncertaintyEllipse?
    /// Whether the solve was trustworthy enough to navigate to directly.
    public var isReliable: Bool

    /// Set once the archer has the arrow back in the quiver.
    public var isRetrieved: Bool

    /// Free-text note, e.g. "past the target, in the long grass".
    public var note: String?

    public var createdAt: Date

    public init(id: UUID = UUID(),
                referenceFrameID: String,
                referenceFrameTime: Double,
                pixel: PixelPoint,
                source: Source = .manual,
                solvedPosition: Vec3? = nil,
                uncertainty: UncertaintyEllipse? = nil,
                isReliable: Bool = false,
                isRetrieved: Bool = false,
                note: String? = nil,
                createdAt: Date = Date()) {
        self.id = id
        self.referenceFrameID = referenceFrameID
        self.referenceFrameTime = referenceFrameTime
        self.pixel = pixel
        self.source = source
        self.solvedPosition = solvedPosition
        self.uncertainty = uncertainty
        self.isReliable = isReliable
        self.isRetrieved = isRetrieved
        self.note = note
        self.createdAt = createdAt
    }

    public enum Source: String, Codable, Sendable {
        /// The archer tapped it on a still.
        case manual
        /// Found by the frame-difference pipeline.
        case detected
        /// Started as a detection and was then corrected by hand.
        case corrected
        /// Extrapolated from the launch direction, with no sighting of the landing.
        case predicted
    }

    /// Fold in a ground-plane solution.
    public mutating func apply(_ solution: GroundSolution) {
        solvedPosition = solution.worldPoint
        uncertainty = solution.uncertainty
        isReliable = solution.isReliable
    }

    /// Fold in a triangulated fix, which supersedes any single-frame solve.
    public mutating func apply(_ fix: TriangulationFix) {
        solvedPosition = fix.point
        uncertainty = fix.uncertainty
        isReliable = true
    }
}
