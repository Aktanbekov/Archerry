import Foundation

/// One arrow the tracker followed, in the app's terms: seconds on the
/// video's own timeline and fractions of the upright picture (0 to 1 across
/// from the left and down from the top).
public struct TrackedShot: Codable, Hashable, Sendable, Identifiable {
    /// Where the arrow was seen in one frame of its flight.
    public struct PathPoint: Codable, Hashable, Sendable {
        public var time: Double
        public var x: Double
        public var y: Double

        public init(time: Double, x: Double, y: Double) {
            self.time = time
            self.x = x
            self.y = y
        }
    }

    public var number: Int
    /// The first frame the arrow was seen in flight.
    public var startTime: Double
    /// The last frame it was seen moving.
    public var lastSeenTime: Double
    /// The first frame it was gone: it had reached where it landed.
    public var impactTime: Double
    public var landingX: Double
    public var landingY: Double
    /// The arrow was seen to stay where it landed. Otherwise the landing is
    /// projected from the end of its flight, which is all a camera behind
    /// the archer usually sees of an arrow end-on in the target.
    public var landingSeen: Bool
    /// One of the first frames of the flight was faint, so the tracker
    /// asked for a longer flight before believing it.
    public var weakAcquisition: Bool
    public var path: [PathPoint]
    /// When a release was heard just before the flight, if one was.
    public var heardAt: Double?

    public var id: Int { number }

    public init(number: Int, startTime: Double, lastSeenTime: Double, impactTime: Double,
                landingX: Double, landingY: Double, landingSeen: Bool, weakAcquisition: Bool,
                path: [PathPoint], heardAt: Double? = nil) {
        self.number = number
        self.startTime = startTime
        self.lastSeenTime = lastSeenTime
        self.impactTime = impactTime
        self.landingX = landingX
        self.landingY = landingY
        self.landingSeen = landingSeen
        self.weakAcquisition = weakAcquisition
        self.path = path
        self.heardAt = heardAt
    }

    /// Converts an engine shot. `frameTimes[i]` is the presentation time of
    /// analysed frame i + 1; `size` is the upright picture in pixels.
    public init(_ shot: EngineShot, frameTimes: [Double], size: CGSize) {
        func time(_ frame: Int) -> Double {
            guard !frameTimes.isEmpty else { return 0 }
            return frameTimes[min(max(frame - 1, 0), frameTimes.count - 1)]
        }
        let width = max(Double(size.width), 1), height = max(Double(size.height), 1)
        self.init(
            number: shot.number,
            startTime: time(shot.startFrame),
            lastSeenTime: time(shot.lastVisibleFrame),
            impactTime: time(shot.impactFrame),
            landingX: shot.landingX / width,
            landingY: shot.landingY / height,
            landingSeen: shot.persistent,
            weakAcquisition: shot.weakAcquisition,
            path: shot.path.map { PathPoint(time: time($0.frame), x: $0.x / width, y: $0.y / height) }
        )
    }
}
