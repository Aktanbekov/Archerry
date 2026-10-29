import CArrowEngine
import CoreVideo
import Foundation

/// The arrow tracker spread over threads of its own, so that a phone keeps
/// up with its camera and the shots are ready when recording stops.
///
/// Frames are copied into a queue and returned from at once. Worker threads
/// prepare them, several at a time (gray, blur, the stabiliser's features);
/// one thread then measures the camera's motion between consecutive frames
/// and another tracks, both in frame order. The shots are exactly those an
/// `ArrowTracker` given the same frames finds.
///
/// Push from one thread (or serial queue) at a time.
public final class ArrowPipeline: @unchecked Sendable {
    public let configuration: ArrowTracker.Configuration
    private let pipeline: OpaquePointer
    private var callback: CallbackBox?

    /// Threads that prepare frames: the work that can run several frames at
    /// once. Two on a six-core phone, leaving its two fast cores free enough
    /// for the motion and tracking threads, which must keep up, and the
    /// camera; the slow cores prepare 30 frames a second between them.
    public static var defaultWorkers: Int {
        max(1, min(3, ProcessInfo.processInfo.activeProcessorCount - 4))
    }

    /// How many threads OpenCV may split one operation over, process-wide
    /// (0 or 1: none). Results do not depend on it. Returns the old count.
    @discardableResult
    public static func setOpenCVThreads(_ threads: Int) -> Int {
        Int(ae_set_opencv_threads(Int32(threads)))
    }

    /// `capacity` frames may wait to be prepared, copied (3 MB each at
    /// 1080p); a backlog only builds while tracking is slower than the
    /// frames arrive.
    public init?(configuration: ArrowTracker.Configuration, workers: Int = ArrowPipeline.defaultWorkers,
                 capacity: Int = 32) {
        var config = configuration.engineConfig
        guard let pipeline = ae_pipeline_create(&config, Int32(workers), Int32(capacity)) else { return nil }
        self.pipeline = pipeline
        self.configuration = configuration
    }

    deinit {
        ae_pipeline_destroy(pipeline)
    }

    /// Called on the tracking thread each time a frame completes shots, with
    /// a view of the engine to read them from. The view is valid only during
    /// the call. Set before pushing.
    public func setOnShots(_ handler: ((ArrowTracker) -> Void)?) {
        guard let handler else {
            ae_pipeline_set_callback(pipeline, nil, nil)
            callback = nil
            return
        }
        let box = CallbackBox(configuration: configuration, handler: handler)
        callback = box
        ae_pipeline_set_callback(pipeline, { engine, _, context in
            guard let engine, let context else { return }
            let box = Unmanaged<CallbackBox>.fromOpaque(context).takeUnretainedValue()
            box.handler(ArrowTracker(borrowing: engine, configuration: box.configuration, owner: nil))
        }, Unmanaged.passUnretained(box).toOpaque())
    }

    /// Copies the next frame, an 8-bit biplanar 4:2:0 buffer as the camera
    /// and the decoder deliver them, into the queue. `skippedBefore` frames
    /// were never pushed since the last one. When the queue is full this
    /// waits for room if `wait`, and otherwise returns false without
    /// queueing the frame.
    @discardableResult
    public func push(pixelBuffer: CVPixelBuffer, skippedBefore: Int = 0, wait: Bool) -> Bool {
        guard CVPixelBufferGetPlaneCount(pixelBuffer) >= 1 else { return false }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return false }
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let luma = base.assumingMemoryBound(to: UInt8.self)
        if configuration.videoRange, ArrowTracker.isBiplanar8(pixelBuffer),
           let chroma = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) {
            return push(luma: luma, lumaBytesPerRow: lumaStride,
                        chroma: chroma.assumingMemoryBound(to: UInt8.self),
                        chromaBytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1),
                        width: width, height: height, skippedBefore: skippedBefore, wait: wait)
        }
        return push(luma: luma, width: width, height: height, bytesPerRow: lumaStride,
                    skippedBefore: skippedBefore, wait: wait)
    }

    /// Raw luma, as `ArrowTracker.push(luma:width:height:bytesPerRow:)`.
    @discardableResult
    public func push(luma: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int,
                     skippedBefore: Int = 0, wait: Bool) -> Bool {
        ae_pipeline_push(pipeline, luma, Int32(width), Int32(height), bytesPerRow,
                         Int32(skippedBefore), wait ? 1 : 0) == 1
    }

    /// Raw biplanar planes, as `ArrowTracker.push(luma:lumaBytesPerRow:...)`.
    @discardableResult
    public func push(luma: UnsafePointer<UInt8>, lumaBytesPerRow: Int,
                     chroma: UnsafePointer<UInt8>, chromaBytesPerRow: Int,
                     width: Int, height: Int, skippedBefore: Int = 0, wait: Bool) -> Bool {
        ae_pipeline_push_ycbcr(pipeline, luma, lumaBytesPerRow, chroma, chromaBytesPerRow,
                               Int32(width), Int32(height), Int32(skippedBefore), wait ? 1 : 0) == 1
    }

    /// Waits until every queued frame is tracked, then finishes the clip as
    /// `ArrowTracker.finish()` does. False if a frame could not be analysed.
    @discardableResult
    public func finish() -> Bool {
        ae_pipeline_finish(pipeline) >= 0
    }

    /// The engine, for shots, the report and stats once `finish()` has
    /// returned. Do not push to it.
    public var tracker: ArrowTracker {
        ArrowTracker(borrowing: ae_pipeline_engine(pipeline), configuration: configuration, owner: self)
    }

    /// Frames pushed and not yet tracked, and the most there have been.
    public var queued: (now: Int, most: Int) {
        var most: Int32 = 0
        let now = ae_pipeline_queued(pipeline, &most)
        return (Int(now), Int(most))
    }
}

private final class CallbackBox {
    let configuration: ArrowTracker.Configuration
    let handler: (ArrowTracker) -> Void
    init(configuration: ArrowTracker.Configuration, handler: @escaping (ArrowTracker) -> Void) {
        self.configuration = configuration
        self.handler = handler
    }
}
