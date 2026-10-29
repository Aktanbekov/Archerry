import ArrowEngine
import Foundation

/// A shooting session: the video on disk and every arrow the tracker
/// followed in it — recorded in the app, or picked from the photo library.
struct RecordedSession: Identifiable, Hashable {
    enum Origin: Hashable {
        /// Filmed in the app; the file is the app's own.
        case recorded
        /// A video from the photo library, read in place.
        case library
    }

    let id: UUID
    let date: Date
    let origin: Origin
    let videoURL: URL
    /// Length of the recording, seconds.
    let duration: TimeInterval
    /// Every arrow seen in flight, in order. Seconds are on the video's own
    /// timeline; positions are fractions of the upright picture.
    let shots: [TrackedShot]

    init(
        id: UUID = UUID(),
        date: Date,
        origin: Origin = .recorded,
        videoURL: URL,
        duration: TimeInterval,
        shots: [TrackedShot]
    ) {
        self.id = id
        self.date = date
        self.origin = origin
        self.videoURL = videoURL
        self.duration = duration
        self.shots = shots
    }
}

/// Where an arrow landed, as a fraction of the picture as it plays: 0 to 1
/// across from the left and down from the top.
struct ArrowLanding: Hashable {
    var x: Double
    var y: Double

    init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    init(_ shot: TrackedShot) {
        self.init(x: shot.landingX, y: shot.landingY)
    }
}
