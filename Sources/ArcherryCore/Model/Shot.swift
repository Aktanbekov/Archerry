import Foundation

/// One arrow loosed.
public struct Shot: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID

    /// Position in the session, from 1.
    public var index: Int

    /// Seconds into the session recording when the bow was released. Normally
    /// filled in by `OnsetDetector`, which is what chapters a long recording into
    /// individual shots without anyone having to scrub through it.
    public var releaseTime: Double?
    /// Seconds into the recording when the arrow was heard to land.
    public var impactTime: Double?

    /// Where the arrow ended up. Usually one mark; two when the archer took a
    /// second sighting from another position so the two could be crossed.
    public var marks: [ArrowMark]

    /// Position fixed by crossing two marks, when that was done.
    public var triangulatedPosition: Vec3?
    public var triangulatedUncertainty: UncertaintyEllipse?

    public var note: String?
    public var createdAt: Date

    public init(id: UUID = UUID(),
                index: Int,
                releaseTime: Double? = nil,
                impactTime: Double? = nil,
                marks: [ArrowMark] = [],
                triangulatedPosition: Vec3? = nil,
                triangulatedUncertainty: UncertaintyEllipse? = nil,
                note: String? = nil,
                createdAt: Date = Date()) {
        self.id = id
        self.index = index
        self.releaseTime = releaseTime
        self.impactTime = impactTime
        self.marks = marks
        self.triangulatedPosition = triangulatedPosition
        self.triangulatedUncertainty = triangulatedUncertainty
        self.note = note
        self.createdAt = createdAt
    }

    /// Seconds of flight, when both ends were heard.
    public var flightTime: Double? {
        guard let releaseTime, let impactTime else { return nil }
        return impactTime - releaseTime
    }

    /// An arrow counts as retrieved once every mark on it has been ticked off.
    /// An unmarked shot is not retrieved — it is the one still missing.
    public var isRetrieved: Bool {
        !marks.isEmpty && marks.allSatisfy { $0.isRetrieved }
    }

    /// Best available position: a crossed fix if there is one, otherwise the most
    /// recent reliable single-frame solve, otherwise any solve at all.
    public var bestPosition: Vec3? {
        if let triangulatedPosition { return triangulatedPosition }
        if let reliable = marks.last(where: { $0.isReliable && $0.solvedPosition != nil }) {
            return reliable.solvedPosition
        }
        return marks.last(where: { $0.solvedPosition != nil })?.solvedPosition
    }

    /// Search region matching `bestPosition`.
    public var bestUncertainty: UncertaintyEllipse? {
        if triangulatedPosition != nil, let triangulatedUncertainty { return triangulatedUncertainty }
        if let reliable = marks.last(where: { $0.isReliable && $0.uncertainty != nil }) {
            return reliable.uncertainty
        }
        return marks.last(where: { $0.uncertainty != nil })?.uncertainty
    }

    /// Cross the two most recent marks, if there are two taken from far enough
    /// apart, and store the result.
    ///
    /// - Parameter poses: the camera pose each mark was taken from, keyed by the
    ///   mark's reference frame identifier.
    @discardableResult
    public mutating func triangulate(intrinsics: CameraIntrinsics,
                                     poses: [String: CameraPose],
                                     angularError: Double = 0.002) -> TriangulationFix? {
        let usable = marks.compactMap { mark -> (ArrowMark, CameraPose)? in
            guard let pose = poses[mark.referenceFrameID] else { return nil }
            return (mark, pose)
        }
        guard usable.count >= 2 else { return nil }

        let first = usable[usable.count - 2]
        let second = usable[usable.count - 1]

        guard let fix = try? Triangulation.fix(pixel1: first.0.pixel,
                                               intrinsics1: intrinsics,
                                               pose1: first.1,
                                               pixel2: second.0.pixel,
                                               intrinsics2: intrinsics,
                                               pose2: second.1,
                                               angularError: angularError) else {
            return nil
        }

        triangulatedPosition = fix.point
        triangulatedUncertainty = fix.uncertainty
        return fix
    }
}
