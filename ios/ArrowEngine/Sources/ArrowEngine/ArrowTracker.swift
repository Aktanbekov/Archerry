import CArrowEngine
import CoreVideo
import Foundation

/// The Python player's arrow tracker (tracker/motion_tracker.py), running
/// natively: the same detection and tracking, ported to C++ on the same
/// OpenCV. Frames go in one at a time, in order; shots come out as their
/// flights end.
///
/// Not thread-safe. Use one tracker from one thread or serial queue.
public final class ArrowTracker {
    public struct Configuration: Sendable {
        /// Frames per second as analysed. A 60 fps source analysed every
        /// other frame is 30: every timing constant derives from this.
        public var fps: Double
        /// Estimate camera motion between frames. Off assumes a fixed camera.
        public var stabilise: Bool
        /// The luma is video range (16-235), as 420v buffers are.
        public var videoRange: Bool
        /// Clockwise degrees (0, 90, 180, 270) that turn the buffers upright.
        public var rotation: Int
        /// How flights are found (`motion_tracker.py --acquire`).
        public var acquire: Acquire
        /// With `.trajectory`, what this engine does with its frames.
        public var pass: Pass

        public init(fps: Double, stabilise: Bool = true, videoRange: Bool = true, rotation: Int = 0,
                    acquire: Acquire = .beam, pass: Pass = .track) {
            self.fps = fps
            self.stabilise = stabilise
            self.videoRange = videoRange
            self.rotation = rotation
            self.acquire = acquire
            self.pass = pass
        }

        var engineConfig: AEConfig {
            AEConfig(fps: fps, stabilise: stabilise ? 1 : 0, video_range: videoRange ? 1 : 0,
                     rotation: Int32(rotation), acquire: acquire == .trajectory ? 1 : 0,
                     pass: Int32(pass.rawValue))
        }
    }

    /// How flights are found.
    public enum Acquire: Sendable {
        /// Frame by frame: three blobs that line up lock a track, and a
        /// second beam watches for landings (the engine's original way).
        case beam
        /// The trajectory finder looks at every frame's motion blobs over
        /// several seconds and finds whole flights, each of which seeds a
        /// track for the landing search: the Python tracker's default for
        /// video files since 2026-10-29.
        case trajectory
    }

    /// With `.trajectory`, an upload takes two passes over the file and a
    /// live recording one.
    public enum Pass: Int, Sendable {
        /// Track, seeding from flights given by `giveFlights(to:)` (an
        /// upload's second pass).
        case track = 0
        /// Only gather each frame's candidates, for `findFlights(sounds:)`
        /// (an upload's first pass).
        case candidates = 1
        /// Both in one pass, the tracking a few seconds behind the newest
        /// frame while the finder decides (live).
        case live = 2
    }

    public struct Stats: Sendable {
        public var frames: Int
        public var duplicates: Int
        public var skipped: Int
        /// Time spent on frames, on whichever thread.
        public var totalMilliseconds: Double
        public var stabiliserMilliseconds: Double
        public var slowestMilliseconds: Double
        /// Of the total: preparing frames (several at once in a pipeline),
        /// camera motion between frames, and tracking (both in order).
        public var prepareMilliseconds: Double
        public var motionMilliseconds: Double
        public var trackMilliseconds: Double
        public var slowestTrackMilliseconds: Double
        public var width: Int
        public var height: Int
        /// Of tracking: gathering candidates, and (live) the finder.
        public var candidatesMilliseconds: Double
        public var finderMilliseconds: Double
        /// Live: the most frames that waited for the finder.
        public var mostDelayed: Int
        /// The candidate table filled up (`candidatesFull`).
        public var candidatesFull: Bool

        public init(frames: Int = 0, duplicates: Int = 0, skipped: Int = 0, totalMilliseconds: Double = 0,
                    stabiliserMilliseconds: Double = 0, slowestMilliseconds: Double = 0,
                    prepareMilliseconds: Double = 0, motionMilliseconds: Double = 0,
                    trackMilliseconds: Double = 0, slowestTrackMilliseconds: Double = 0,
                    width: Int = 0, height: Int = 0, candidatesMilliseconds: Double = 0,
                    finderMilliseconds: Double = 0, mostDelayed: Int = 0, candidatesFull: Bool = false) {
            self.candidatesMilliseconds = candidatesMilliseconds
            self.finderMilliseconds = finderMilliseconds
            self.mostDelayed = mostDelayed
            self.candidatesFull = candidatesFull
            self.frames = frames
            self.duplicates = duplicates
            self.skipped = skipped
            self.totalMilliseconds = totalMilliseconds
            self.stabiliserMilliseconds = stabiliserMilliseconds
            self.slowestMilliseconds = slowestMilliseconds
            self.prepareMilliseconds = prepareMilliseconds
            self.motionMilliseconds = motionMilliseconds
            self.trackMilliseconds = trackMilliseconds
            self.slowestTrackMilliseconds = slowestTrackMilliseconds
            self.width = width
            self.height = height
        }

        public var millisecondsPerFrame: Double {
            frames > 0 ? totalMilliseconds / Double(frames) : 0
        }

        /// Per frame, each stage: the slowest of motion and tracking bounds
        /// how many frames a second a pipeline can take.
        public func perFrame(_ milliseconds: Double) -> Double {
            frames > 0 ? milliseconds / Double(frames) : 0
        }
    }

    public let configuration: Configuration
    private let engine: OpaquePointer
    /// What owns `engine` when this tracker does not (an ArrowPipeline).
    private let owner: AnyObject?
    private let ownsEngine: Bool
    private var traceBox: TraceBox?

    public init?(configuration: Configuration) {
        var config = configuration.engineConfig
        guard let engine = ae_create(&config) else { return nil }
        self.engine = engine
        self.configuration = configuration
        owner = nil
        ownsEngine = true
    }

    /// A view of an engine something else owns, kept alive by `owner`.
    init(borrowing engine: OpaquePointer, configuration: Configuration, owner: AnyObject?) {
        self.engine = engine
        self.configuration = configuration
        self.owner = owner
        ownsEngine = false
    }

    deinit {
        if ownsEngine || traceBox != nil { ae_set_trace(engine, nil, nil) }
        if ownsEngine { ae_destroy(engine) }
    }

    /// Analyse the next frame from raw luma. Returns the number of shots
    /// completed so far.
    @discardableResult
    public func push(luma: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int) -> Int {
        Int(ae_push(engine, luma, Int32(width), Int32(height), bytesPerRow))
    }

    /// Analyse the next frame from raw biplanar 4:2:0 planes: luma, then
    /// interleaved Cb/Cr at half resolution. Converted exactly as the
    /// desktop tracker's decoder converts the same video.
    @discardableResult
    public func push(luma: UnsafePointer<UInt8>, lumaBytesPerRow: Int,
                     chroma: UnsafePointer<UInt8>, chromaBytesPerRow: Int,
                     width: Int, height: Int) -> Int {
        Int(ae_push_ycbcr(engine, luma, lumaBytesPerRow, chroma, chromaBytesPerRow, Int32(width), Int32(height)))
    }

    /// Analyse the next frame from an 8-bit biplanar 4:2:0 buffer, as the
    /// camera and the decoder deliver them. Returns the number of shots
    /// completed so far, or -1 if the buffer has no 8-bit luma plane.
    @discardableResult
    public func push(pixelBuffer: CVPixelBuffer) -> Int {
        guard CVPixelBufferGetPlaneCount(pixelBuffer) >= 1 else { return -1 }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return -1 }
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let luma = base.assumingMemoryBound(to: UInt8.self)
        if configuration.videoRange, Self.isBiplanar8(pixelBuffer),
           let chroma = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) {
            return push(luma: luma, lumaBytesPerRow: lumaStride,
                        chroma: chroma.assumingMemoryBound(to: UInt8.self),
                        chromaBytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1),
                        width: width, height: height)
        }
        return push(luma: luma, width: width, height: height, bytesPerRow: lumaStride)
    }

    static func isBiplanar8(_ buffer: CVPixelBuffer) -> Bool {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        return CVPixelBufferGetPlaneCount(buffer) >= 2 &&
            (format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
             format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
    }

    /// Advance the clock over frames that were not analysed.
    public func skip(_ frames: Int) {
        guard frames > 0 else { return }
        ae_skip(engine, Int32(frames))
    }

    /// End of the clip: a flight still being followed becomes a shot if it
    /// is credible. Returns the number of shots.
    @discardableResult
    public func finish() -> Int {
        Int(ae_finish(engine))
    }

    public var shotCount: Int { Int(ae_shot_count(engine)) }

    public func shot(at index: Int) -> EngineShot? {
        var raw = AEShot()
        guard ae_shot(engine, Int32(index), &raw) == 0 else { return nil }
        let count = Int(raw.path_count)
        var frames = [Int32](repeating: 0, count: count)
        var xy = [Double](repeating: 0, count: count * 2)
        _ = ae_shot_path(engine, Int32(index), &frames, &xy, Int32(count))
        let path = (0..<count).map {
            EngineShot.PathPoint(frame: Int(frames[$0]), x: xy[2 * $0], y: xy[2 * $0 + 1])
        }
        return EngineShot(
            number: Int(raw.shot),
            startFrame: Int(raw.start_frame),
            lastVisibleFrame: Int(raw.last_visible_frame),
            impactFrame: Int(raw.impact_frame),
            confirmedFrame: Int(raw.confirmed_frame),
            landingX: raw.landing_x,
            landingY: raw.landing_y,
            persistent: raw.persistent != 0,
            weakAcquisition: raw.weak_acquisition != 0,
            visiblePoints: Int(raw.visible_points),
            peakSpeed: raw.peak_speed,
            scene: Int(raw.scene),
            path: path
        )
    }

    public var shots: [EngineShot] {
        (0..<shotCount).compactMap { shot(at: $0) }
    }

    /// The clip so far, in the format of `motion_tracker.py --report`.
    public func reportJSON(source: String) -> String {
        let length = ae_report_json(engine, source, nil, 0)
        var buffer = [CChar](repeating: 0, count: length + 1)
        _ = ae_report_json(engine, source, &buffer, buffer.count)
        return String(cString: buffer)
    }

    public var stats: Stats {
        var raw = AEStats()
        ae_stats(engine, &raw)
        return Stats(
            frames: Int(raw.frames),
            duplicates: Int(raw.duplicates),
            skipped: Int(raw.skipped),
            totalMilliseconds: raw.total_ms,
            stabiliserMilliseconds: raw.stabiliser_ms,
            slowestMilliseconds: raw.max_ms,
            prepareMilliseconds: raw.prepare_ms,
            motionMilliseconds: raw.motion_ms,
            trackMilliseconds: raw.track_ms,
            slowestTrackMilliseconds: raw.max_track_ms,
            width: Int(raw.width),
            height: Int(raw.height),
            candidatesMilliseconds: raw.candidates_ms,
            finderMilliseconds: raw.finder_ms,
            mostDelayed: Int(raw.most_delayed),
            candidatesFull: raw.candidates_full != 0
        )
    }

    /// The candidate table (`.candidates` or `.live` pass) holds as many
    /// blobs as the engine allows, a few million: a clip with that much
    /// motion everywhere, such as a hand-held walk through brush, would
    /// otherwise take more memory than the phone has. From then on the table
    /// takes nothing more, so a first pass cannot find flights
    /// (`findFlights` returns nil) and a live pass finds no new ones. Safe to
    /// read from any thread while frames are pushed.
    public var candidatesFull: Bool { ae_candidates_full(engine) != 0 }

    /// Sets the candidate table's limit, in blobs, before the first frame.
    /// For tests.
    public func setCandidateLimit(_ blobs: Int) {
        ae_set_candidate_limit(engine, max(0, blobs))
    }

    /// Runs the trajectory finder over the candidates this engine gathered
    /// (`.candidates` pass, after `finish()`) or loaded. `sounds` are release
    /// times in seconds from the first frame. Returns the number of flights,
    /// or nil (also when `candidatesFull`).
    public func findFlights(sounds: [Double]) -> Int? {
        let found = sounds.withUnsafeBufferPointer { ae_find_flights(engine, $0.baseAddress, Int32($0.count)) }
        return found < 0 ? nil : Int(found)
    }

    /// Gives the flights this engine found to `tracker`, a `.trajectory`
    /// engine in the `.track` pass that has not been given a frame yet, with
    /// the camera motion this pass measured: the tracking pass reuses it
    /// instead of running the stabiliser again, so it must be given the
    /// same frames.
    @discardableResult
    public func giveFlights(to tracker: ArrowTracker) -> Bool {
        ae_give_flights(engine, tracker.engine) >= 0
    }

    /// The flights found (or, live, committed): frames, points and scores,
    /// as JSON.
    public func flightsJSON() -> String {
        let length = ae_flights_json(engine, nil, 0)
        var buffer = [CChar](repeating: 0, count: length + 1)
        _ = ae_flights_json(engine, &buffer, buffer.count)
        return String(cString: buffer)
    }

    /// Writes the gathered candidates to a file, or reads such a file into a
    /// `.candidates` engine that has not been given a frame.
    public func saveCandidates(to path: String) -> Bool { ae_save_candidates(engine, path) == 0 }
    public func loadCandidates(from path: String) -> Bool { ae_load_candidates(engine, path) == 0 }

    /// A release heard, in seconds from the first frame, for the live
    /// finder. Any thread.
    public func addSound(at seconds: Double) {
        ae_add_sound(engine, seconds)
    }

    /// The last frame pushed, as the engine received it: upright, full-range
    /// luma before blurring, row by row.
    public func lastFrame() -> (width: Int, height: Int, luma: [UInt8])? {
        let stats = self.stats
        guard stats.width > 0, stats.height > 0 else { return nil }
        var luma = [UInt8](repeating: 0, count: stats.width * stats.height)
        var width: Int32 = 0, height: Int32 = 0
        guard ae_last_frame(engine, &luma, luma.count, &width, &height) == 0 else { return nil }
        return (Int(width), Int(height), luma)
    }

    /// Receive one JSON line per analysed frame, in the format of
    /// `motion_tracker.py --trace`. Pass nil to stop.
    public func setTrace(_ handler: ((String) -> Void)?) {
        guard let handler else {
            ae_set_trace(engine, nil, nil)
            traceBox = nil
            return
        }
        let box = TraceBox(handler: handler)
        traceBox = box
        ae_set_trace(engine, { line, context in
            guard let line, let context else { return }
            Unmanaged<TraceBox>.fromOpaque(context).takeUnretainedValue().handler(String(cString: line))
        }, Unmanaged.passUnretained(box).toOpaque())
    }

    public static var openCVVersion: String { String(cString: ae_opencv_version()) }
    /// The `git hash-object` of the Python tracker this engine mirrors.
    public static var portOf: String { String(cString: ae_port_of()) }

    /// The engine's built-in checks, ported from the Python unit tests.
    public static func selfTest() -> (failures: Int, summary: String) {
        var buffer = [CChar](repeating: 0, count: 8192)
        let failures = ae_selftest(&buffer, buffer.count)
        return (Int(failures), String(cString: buffer))
    }
}

private final class TraceBox {
    let handler: (String) -> Void
    init(handler: @escaping (String) -> Void) { self.handler = handler }
}

/// A shot as the engine reports it: frames are 1-based analysed-frame
/// indices, coordinates are upright pixels of the analysed frames.
public struct EngineShot: Sendable, Equatable {
    public struct PathPoint: Sendable, Equatable {
        public var frame: Int
        public var x: Double
        public var y: Double
    }

    public var number: Int
    public var startFrame: Int
    public var lastVisibleFrame: Int
    public var impactFrame: Int
    public var confirmedFrame: Int
    public var landingX: Double
    public var landingY: Double
    /// The landing was seen to stay; otherwise it is projected from the
    /// end of the flight.
    public var persistent: Bool
    public var weakAcquisition: Bool
    public var visiblePoints: Int
    public var peakSpeed: Double
    public var scene: Int
    public var path: [PathPoint]
}
