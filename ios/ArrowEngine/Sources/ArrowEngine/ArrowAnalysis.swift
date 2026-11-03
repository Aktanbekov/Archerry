import AVFoundation
import Foundation

/// Runs the tracker over a whole video file, as fast as it decodes and the
/// phone's cores allow (`ArrowPipeline`): an uploaded clip, or a recording
/// whose live tracking fell behind.
///
/// With the trajectory finder (the default, as the Python tracker's for a
/// video file) the file is read twice: a first pass gathers every frame's
/// motion blobs, the finder picks whole flights among them with the
/// releases heard in the sound track as hints, and a second pass tracks
/// each flight to its landing, reusing the camera motion the first pass
/// measured.
public enum ArrowAnalysis {
    public struct Result: Sendable {
        /// The shots: the finder's (which already used the sound), or the
        /// beam's after `SoundHint`.
        public var shots: [TrackedShot]
        /// Releases heard in the sound track, in seconds.
        public var sounds: [Double]
        /// Beam: weak shots dropped because no release was heard.
        public var unheard: Int
        public var info: VideoTrackInfo
        /// The tracking pass.
        public var stats: ArrowTracker.Stats
        /// Trajectory: the first pass, which gathered the candidates.
        public var candidateStats: ArrowTracker.Stats?
        /// Trajectory: the flights the finder chose.
        public var flights: Int
        /// The analysed rate: the file's, or half of it above 45 fps.
        public var fps: Double
        /// `motion_tracker.py --report` JSON, for checking a phone result
        /// against the desktop tracker.
        public var report: String
    }

    public enum Failure: Error, LocalizedError {
        case noVideo
        case unreadable
        case engine
        /// The picture moves almost everywhere (a hand-held walk through
        /// brush, a camera swung around), so much that the finder's
        /// candidates would take more memory than the phone has
        /// (`ArrowTracker.candidatesFull`).
        case tooMuchMotion

        public var errorDescription: String? {
            switch self {
            case .noVideo: return "This file has no picture"
            case .unreadable: return "Couldn't read this video"
            case .engine: return "Couldn't analyze this video"
            case .tooMuchMotion: return "Too much movement to find arrows"
            }
        }

        public var recoverySuggestion: String? {
            switch self {
            case .tooMuchMotion: return "Film from a tripod or a steady spot, with the target in view."
            default: return "Try another video."
            }
        }
    }

    /// The tracker's constants were tuned at 30 fps. A faster file is
    /// analysed every other frame, which is also how live recording at
    /// 60 fps is analysed.
    public static func stride(forFrameRate rate: Double) -> Int {
        rate > 45 ? 2 : 1
    }

    /// A larger video is decoded at this size (its shorter side): the
    /// tracker was tested on 1080p, and a 4K frame costs it four times the
    /// work and memory. 1080p and smaller decode as they are.
    public static let maximumShortSide = 1080

    /// Frames waiting to be prepared, per pipeline. A file waits for room
    /// rather than dropping frames, so a deep queue only holds memory.
    public static func queueCapacity(workers: Int) -> Int {
        workers + 4
    }

    /// Analyse `asset`, reporting progress from 0 to 1. Cancellable. With a
    /// `sound` configuration, the sound track is listened to: the finder
    /// weighs it, or (beam) `SoundHint` is applied; nil hears nothing.
    public static func analyse(
        asset: AVAsset,
        stabilise: Bool = true,
        sound: ShotSoundDetector.Configuration? = ShotSoundDetector.Configuration(),
        acquire: ArrowTracker.Acquire = .trajectory,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> Result {
        let info: VideoTrackInfo
        do {
            info = try await VideoFrameReader.info(of: asset)
        } catch VideoFrameReader.Failure.noVideo {
            throw Failure.noVideo
        } catch {
            throw Failure.unreadable
        }
        let rate = info.nominalFrameRate > 0 ? info.nominalFrameRate : 30
        let stride = stride(forFrameRate: rate)
        let decodedSize = info.reducedSize(shortSideAtMost: maximumShortSide)
        let fps = rate / Double(stride)
        let trajectory = acquire == .trajectory
        let configuration = ArrowTracker.Configuration(fps: fps, stabilise: stabilise, videoRange: true,
                                                       rotation: info.rotation, acquire: acquire)

        // A sound track that cannot be read only loses the hint. The finder
        // hears it to the millisecond, as captures/<clip>_sounds.json keeps
        // it for the Python tracker.
        var sounds: [Double] = []
        if let sound {
            do {
                sounds = try await ShotSoundDetector.sounds(in: asset, configuration: sound)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                sounds = []
            }
        }
        if trajectory { sounds = sounds.map { ($0 * 1000).rounded() / 1000 } }

        let expected = max(1, info.duration * rate)
        let passes = trajectory ? 2.0 : 1.0
        /// One pass over the file; `before` runs before its first frame.
        func pass(_ configuration: ArrowTracker.Configuration, number: Int,
                  before: (ArrowTracker) -> Void = { _ in }) async throws -> (ArrowPipeline, [Double]) {
            let workers = ArrowPipeline.defaultWorkers
            guard let pipeline = ArrowPipeline(configuration: configuration, workers: workers,
                                               capacity: queueCapacity(workers: workers)) else { throw Failure.engine }
            before(pipeline.tracker)
            var decoded = 0
            var frameTimes: [Double] = []
            var reported = 0.0
            do {
                try await VideoFrameReader(asset: asset, size: decodedSize).forEachFrame { buffer, time in
                    try Task.checkCancellation()
                    defer { decoded += 1 }
                    guard decoded % stride == 0 else { return true }
                    // Nothing more can be gathered; the rest of the file
                    // would only be decoded for nothing.
                    if configuration.pass == .candidates && pipeline.tracker.candidatesFull { return false }
                    frameTimes.append(time.seconds)
                    pipeline.push(pixelBuffer: buffer, wait: true)
                    let done = (Double(number - 1) + min(1, Double(decoded + 1) / expected)) / passes
                    if done - reported >= 0.01 {
                        reported = done
                        progress(done)
                    }
                    return true
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw Failure.unreadable
            }
            guard pipeline.finish() else { throw Failure.engine }
            return (pipeline, frameTimes)
        }

        var candidates: ArrowPipeline?
        var candidateStats: ArrowTracker.Stats?
        var flights = 0
        if trajectory {
            var first = configuration
            first.pass = .candidates
            let (gathered, _) = try await pass(first, number: 1)
            if gathered.tracker.candidatesFull { throw Failure.tooMuchMotion }
            guard let found = gathered.tracker.findFlights(sounds: sounds) else { throw Failure.engine }
            flights = found
            candidates = gathered
        }
        let (pipeline, frameTimes) = try await pass(configuration, number: trajectory ? 2 : 1) { tracker in
            // The flights and camera motion are copied over, so the first
            // pass's frames and buffers can go before the second decodes.
            candidates?.tracker.giveFlights(to: tracker)
            candidateStats = candidates?.tracker.stats
            candidates = nil
        }
        let tracker = pipeline.tracker
        let size = decodedSize.map { VideoTrackInfo.upright($0, rotation: info.rotation) } ?? info.uprightSize
        let tracked = tracker.shots.map { TrackedShot($0, frameTimes: frameTimes, size: size) }
        // The finder has already weighed the sound, by the same rule as
        // SoundHint with the flight's score as its strength; only the beam's
        // shots are judged by SoundHint afterwards.
        let shots: [TrackedShot]
        if trajectory {
            shots = tracked.map { shot in
                var shot = shot
                shot.heardAt = SoundHint.heard(shot, in: sounds)
                return shot
            }
        } else {
            shots = sound == nil ? tracked : SoundHint.apply(to: tracked, sounds: sounds)
        }
        progress(1)
        return Result(
            shots: shots,
            sounds: sounds,
            unheard: tracked.count - shots.count,
            info: info,
            stats: tracker.stats,
            candidateStats: candidateStats,
            flights: flights,
            fps: fps,
            report: tracker.reportJSON(source: (asset as? AVURLAsset)?.url.lastPathComponent ?? "video")
        )
    }
}
