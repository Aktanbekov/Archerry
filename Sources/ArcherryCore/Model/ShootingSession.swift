import Foundation

/// The kind of shooting a session is, which sets what the engine can lean on.
public enum RangeKind: String, Codable, Sendable, CaseIterable {
    /// Indoor, short, with a backstop. Arrows are rarely lost; the value is in the
    /// hit map rather than in finding anything.
    case indoor
    /// Marked outdoor range: a known distance to the target and reasonably flat
    /// ground, which is what the ground-plane solve wants.
    case markedOutdoor
    /// Field or 3D course: unknown distances, uneven ground, arrows that vanish
    /// into cover. Ballistics and triangulation carry more of the weight here.
    case field
}

/// One trip to the range.
public struct ShootingSession: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: RangeKind
    public var startedAt: Date
    public var endedAt: Date?

    /// Geodetic origin of the session's local frame — the shooting position.
    /// Everything in `Vec3` form is metres East / North / Up from here.
    public var origin: GeoPoint?

    /// Direction the archer is facing, which makes downrange and cross-range
    /// offsets meaningful.
    public var shootingHeading: Angle?

    /// Distance to the target face, metres, when it is known.
    public var targetDistance: Double?

    /// Camera model for the session's recording.
    public var intrinsics: CameraIntrinsics?

    /// Camera pose per reference frame. Keyed by `ArrowMark.referenceFrameID` so a
    /// mark can always be resolved back through the pose it was taken under, even
    /// after the phone has been picked up and moved.
    public var poses: [String: CameraPose]

    /// The bow and arrow in use, for the ballistic fallback.
    public var arrowProfile: ArrowProfile?

    /// How many arrows were taken to the line. Lets the app say "two still out
    /// there" rather than only listing what it happens to have marked.
    public var arrowsInQuiver: Int?

    public var shots: [Shot]

    /// Filename or asset identifier of the session recording.
    public var recordingIdentifier: String?

    public init(id: UUID = UUID(),
                name: String,
                kind: RangeKind = .markedOutdoor,
                startedAt: Date = Date(),
                endedAt: Date? = nil,
                origin: GeoPoint? = nil,
                shootingHeading: Angle? = nil,
                targetDistance: Double? = nil,
                intrinsics: CameraIntrinsics? = nil,
                poses: [String: CameraPose] = [:],
                arrowProfile: ArrowProfile? = nil,
                arrowsInQuiver: Int? = nil,
                shots: [Shot] = [],
                recordingIdentifier: String? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.origin = origin
        self.shootingHeading = shootingHeading
        self.targetDistance = targetDistance
        self.intrinsics = intrinsics
        self.poses = poses
        self.arrowProfile = arrowProfile
        self.arrowsInQuiver = arrowsInQuiver
        self.shots = shots
        self.recordingIdentifier = recordingIdentifier
    }

    // MARK: - Retrieval tally

    /// Shots whose arrows are still out there.
    public var outstandingShots: [Shot] {
        shots.filter { !$0.isRetrieved }
    }

    public var retrievedCount: Int {
        shots.filter { $0.isRetrieved }.count
    }

    /// Arrows shot but not yet accounted for. Includes any shot that was never
    /// marked, because an unmarked shot is exactly the one worth worrying about.
    public var outstandingCount: Int {
        outstandingShots.count
    }

    /// The plain sentence the retrieval screen leads with.
    public var retrievalSummary: String {
        let total = shots.count
        let found = retrievedCount
        if total == 0 { return "No shots recorded" }
        if found == total {
            return total == 1 ? "Arrow retrieved" : "All \(total) arrows retrieved"
        }
        return "\(found) of \(total) retrieved, \(total - found) still out there"
    }

    /// Local tangent plane for this session, once an origin is known.
    public var tangentPlane: LocalTangentPlane? {
        origin.map { LocalTangentPlane(origin: $0) }
    }

    // MARK: - Building up a session

    /// Append a shot, numbering it automatically.
    @discardableResult
    public mutating func addShot(releaseTime: Double? = nil, impactTime: Double? = nil) -> Shot {
        let shot = Shot(index: shots.count + 1, releaseTime: releaseTime, impactTime: impactTime)
        shots.append(shot)
        return shot
    }

    /// Turn detected audio transients into shots, replacing any existing ones.
    ///
    /// This is the step that makes a ten-arrow session navigable: one recording
    /// goes in, ten numbered shots come out, each with a timestamp the archer can
    /// jump straight to.
    public mutating func populateShots(from detected: [DetectedShot]) {
        shots = detected.enumerated().map { offset, d in
            Shot(index: offset + 1, releaseTime: d.releaseTime, impactTime: d.impactTime)
        }
    }

    /// Solve every unsolved mark against the pose its frame was captured under.
    ///
    /// Safe to re-run: a recalibration changes the poses, and calling this again
    /// re-solves all the marks against the corrected geometry without the archer
    /// having to re-tap anything.
    public mutating func resolveMarks(using solver: GroundPlaneSolver = GroundPlaneSolver()) {
        guard let intrinsics else { return }
        for shotIndex in shots.indices {
            for markIndex in shots[shotIndex].marks.indices {
                let mark = shots[shotIndex].marks[markIndex]
                guard let pose = poses[mark.referenceFrameID] else { continue }
                guard let solution = solver.solve(pixel: mark.pixel,
                                                  intrinsics: intrinsics,
                                                  pose: pose) else {
                    shots[shotIndex].marks[markIndex].solvedPosition = nil
                    shots[shotIndex].marks[markIndex].uncertainty = nil
                    shots[shotIndex].marks[markIndex].isReliable = false
                    continue
                }
                shots[shotIndex].marks[markIndex].apply(solution)
            }
            shots[shotIndex].triangulate(intrinsics: intrinsics, poses: poses)
        }
    }
}
