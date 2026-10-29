import CoreVideo
import Foundation
import os

/// The tracker running alongside a recording, so its arrows are ready when
/// the recording stops. Frames are offered from the capture queue as they
/// arrive; one in each 1/30 s slot is copied into an `ArrowPipeline`, which
/// analyses it on threads of its own, so recording never waits for it.
///
/// Frames queue while the tracker is busy (as it is for a moment after each
/// landing) and are caught up on later. Only if the queue fills is a frame
/// dropped. A clip whose live analysis dropped too much should be analysed
/// again from the file once recording stops (`needsReanalysis`).
///
/// With the trajectory finder (the default), the finder decides a flight
/// about 3 s after it starts, so an arrow is reported that much later than
/// it lands, and frames wait in the engine meanwhile (about 2 MB each at
/// 1080p). Releases heard (`heard(at:)`) are its hints, as an upload's
/// sound track is.
public final class LiveArrowTracker: @unchecked Sendable {
    public struct Summary: Sendable {
        public var shots: [TrackedShot]
        public var stats: ArrowTracker.Stats
        public var offeredSlots: Int
        public var droppedSlots: Int
        public var longestDropRun: Int
        /// The longest the queue grew, in frames.
        public var mostQueued: Int
        /// Frames waiting, sampled once a second of recording.
        public var backlog: [Int]
        /// Seconds between the last frame and the analysis being complete.
        public var finishSeconds: Double
        /// A frame could not be analysed at all.
        public var failed: Bool
        public var report: String

        /// Two dropped frames in a row can break the three-in-a-row chain
        /// acquisition needs; occasional single drops cannot.
        public var needsReanalysis: Bool {
            failed || longestDropRun >= 2 || Double(droppedSlots) > 0.01 * Double(max(offeredSlots, 1))
        }
    }

    public let rate: Double
    public let acquire: ArrowTracker.Acquire
    private let stabilise: Bool
    private let rotation: Int
    private let capacity: Int?
    private let memoryBudget: Int
    private let workers: Int
    private let finishQueue = DispatchQueue(label: "archerry.capture.tracker.finish", qos: .userInitiated)

    /// Called on the tracker's thread each time an arrow's flight is complete.
    public var onShot: ((TrackedShot) -> Void)?

    // Capture-queue state.
    private var pipeline: ArrowPipeline?
    private var finished = false
    private var firstTime: Double?
    private var lastSlot = -1
    private var lastPushedSlot = -1
    private var offered = 0
    private var dropped = 0
    private var dropRun = 0
    private var longestRun = 0
    private var backlog: [Int] = []
    /// Releases heard before the first frame started the pipeline.
    private var earlySounds: [Double] = []

    /// When each analysed frame (1-based engine index - 1) was recorded,
    /// skipped frames included. Appended on the capture queue, read on the
    /// tracker's thread.
    private let timeline = OSAllocatedUnfairLock(initialState: Timeline())

    private struct Timeline {
        var frameTimes: [Double] = []
        var uprightSize = CGSize.zero
        var reportedShots = 0
    }

    /// `rate` is the analysis rate; `rotation` the clockwise degrees that
    /// turn the camera's buffers upright. Frames waiting to be analysed are
    /// copies (3 MB each at 1080p): `capacity` of them, or by default as many
    /// as fit in `memoryBudget` bytes. 300 MB holds 3 s of 1080p, enough to
    /// catch up after each landing, which the tracker inspects slowly.
    public init(rate: Double = 30, stabilise: Bool = true, rotation: Int, capacity: Int? = nil,
                memoryBudget: Int = 300 << 20, workers: Int = ArrowPipeline.defaultWorkers,
                acquire: ArrowTracker.Acquire = .trajectory) {
        self.rate = rate
        self.acquire = acquire
        self.stabilise = stabilise
        self.rotation = rotation
        self.capacity = capacity
        self.memoryBudget = memoryBudget
        self.workers = workers
    }

    /// Offer the next camera frame. `time` is seconds into the recording.
    /// Call from one queue only; returns after copying the frame, if it is
    /// analysed at all.
    public func offer(_ pixelBuffer: CVPixelBuffer, time: Double) {
        guard !finished else { return }
        if firstTime == nil { firstTime = time }
        // Slots are 1/30 s wide; the quarter-slot offset keeps a 60 fps
        // stream's even frames in their own slots despite timestamp jitter.
        let slot = Int(((time - (firstTime ?? time)) * rate + 0.25).rounded(.down))
        guard slot > lastSlot else { return }
        lastSlot = slot
        offered += 1
        guard let pipeline = pipeline ?? start(with: pixelBuffer) else {
            drop()
            return
        }
        if slot / Int(rate) >= backlog.count { backlog.append(pipeline.queued.now) }

        // A slot the camera itself skipped is missing from the file too, so
        // it is not counted as a drop; the tracker's clock still skips it.
        let skipped = lastPushedSlot < 0 ? 0 : slot - lastPushedSlot - 1
        guard pipeline.push(pixelBuffer: pixelBuffer, skippedBefore: skipped, wait: false) else {
            drop()
            return
        }
        dropRun = 0
        let base = firstTime ?? 0
        let previous = lastPushedSlot
        timeline.withLock { line in
            if previous >= 0 {
                for s in (previous + 1)..<slot { line.frameTimes.append(base + Double(s) / rate) }
            }
            line.frameTimes.append(time)
        }
        lastPushedSlot = slot
    }

    /// A release heard, `time` seconds into the recording, as `offer`'s.
    /// Call from the queue that offers frames.
    public func heard(at time: Double) {
        guard !finished, acquire == .trajectory else { return }
        guard let pipeline, let firstTime else {
            earlySounds.append(time)
            return
        }
        pipeline.tracker.addSound(at: time - firstTime)
    }

    private func drop() {
        dropped += 1
        dropRun += 1
        longestRun = max(longestRun, dropRun)
    }

    private func start(with pixelBuffer: CVPixelBuffer) -> ArrowPipeline? {
        let width = CVPixelBufferGetWidth(pixelBuffer), height = CVPixelBufferGetHeight(pixelBuffer)
        let frameBytes = max(1, width * height * 3 / 2)
        guard let pipeline = ArrowPipeline(
            configuration: .init(fps: rate, stabilise: stabilise, videoRange: true, rotation: rotation,
                                 acquire: acquire, pass: acquire == .trajectory ? .live : .track),
            workers: workers, capacity: capacity ?? max(8, memoryBudget / frameBytes)
        ) else { return nil }
        if let firstTime {
            for time in earlySounds { pipeline.tracker.addSound(at: time - firstTime) }
        }
        earlySounds = []
        let upright = rotation % 180 == 0 ? CGSize(width: width, height: height) : CGSize(width: height, height: width)
        timeline.withLock { $0.uprightSize = upright }
        pipeline.setOnShots { [weak self] tracker in self?.report(tracker) }
        self.pipeline = pipeline
        return pipeline
    }

    /// On the tracker's thread: hands over shots completed since last time.
    private func report(_ tracker: ArrowTracker) {
        let count = tracker.shotCount
        let shots = timeline.withLock { line -> [TrackedShot] in
            guard count > line.reportedShots else { return [] }
            defer { line.reportedShots = count }
            return (line.reportedShots..<count).compactMap { index in
                tracker.shot(at: index).map { TrackedShot($0, frameTimes: line.frameTimes, size: line.uprightSize) }
            }
        }
        for shot in shots { onShot?(shot) }
    }

    /// Call after the last frame has been offered, from the queue that
    /// offered frames. Catches up on any frames still queued, finishes the
    /// analysis and hands back every shot, on a queue of its own.
    public func finish(source: String = "live", completion: @escaping @Sendable (Summary) -> Void) {
        let offered = self.offered, dropped = self.dropped, longest = self.longestRun, backlog = self.backlog
        let pipeline = self.pipeline
        self.pipeline = nil
        finished = true
        finishQueue.async { [self] in
            let started = Date()
            let ok = pipeline?.finish() ?? true
            let waited = Date().timeIntervalSince(started)
            let tracker = pipeline?.tracker
            // A flight still in the air at the end counts if it is credible.
            if let tracker { report(tracker) }
            let shots = timeline.withLock { line in
                tracker?.shots.map { TrackedShot($0, frameTimes: line.frameTimes, size: line.uprightSize) } ?? []
            }
            completion(Summary(
                shots: shots,
                stats: tracker?.stats ?? ArrowTracker.Stats(),
                offeredSlots: offered,
                droppedSlots: dropped,
                longestDropRun: longest,
                mostQueued: pipeline?.queued.most ?? 0,
                backlog: backlog,
                finishSeconds: waited,
                failed: !ok,
                report: tracker?.reportJSON(source: source) ?? "{}"
            ))
        }
    }
}
