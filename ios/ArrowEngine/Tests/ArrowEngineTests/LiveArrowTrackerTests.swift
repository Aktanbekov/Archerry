import ArrowEngine
import CoreVideo
import XCTest

/// The live tracker is fed camera buffers as they arrive and must end with
/// what one `ArrowTracker` finds in the frames it analysed.
final class LiveArrowTrackerTests: XCTestCase {
    /// A video-range 4:2:0 buffer, as the camera delivers, holding `luma`.
    static func buffer(_ luma: [UInt8], width: Int, height: Int) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &made)
        let buffer = try XCTUnwrap(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        luma.withUnsafeBufferPointer { source in
            for row in 0..<height { memcpy(y + row * yStride, source.baseAddress! + row * width, width) }
        }
        let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!
        memset(chroma, 128, CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * CVPixelBufferGetHeightOfPlane(buffer, 1))
        return buffer
    }

    static func finish(_ live: LiveArrowTracker) async -> LiveArrowTracker.Summary {
        await withCheckedContinuation { continuation in
            live.finish(source: "live") { continuation.resume(returning: $0) }
        }
    }

    func testAt30fpsEveryFrameIsAnalysed() async throws {
        let frames = PipelineTests.frames(count: 80)
        let buffers = try frames.map { try Self.buffer($0, width: PipelineTests.width, height: PipelineTests.height) }
        let tracker = try XCTUnwrap(ArrowTracker(configuration: .init(fps: 30, rotation: 0)))
        for buffer in buffers { tracker.push(pixelBuffer: buffer) }
        tracker.finish()
        XCTAssertFalse(tracker.shots.isEmpty, "the synthetic streak should be tracked")

        let live = LiveArrowTracker(rate: 30, rotation: 0, acquire: .beam)
        let reported = Shots()
        live.onShot = { reported.add($0) }
        for (index, buffer) in buffers.enumerated() { live.offer(buffer, time: 2.0 + Double(index) / 30) }
        let summary = await Self.finish(live)
        // A camera keeps delivering after stop; those frames are not analysed.
        live.offer(buffers[0], time: 10)

        XCTAssertEqual(summary.report, tracker.reportJSON(source: "live"))
        XCTAssertEqual(summary.offeredSlots, frames.count)
        XCTAssertEqual(summary.droppedSlots, 0)
        XCTAssertFalse(summary.needsReanalysis)
        XCTAssertEqual(summary.stats.frames, frames.count)
        XCTAssertEqual(summary.shots.map(\.number), tracker.shots.map(\.number))
        // Times are seconds into the recording, frames 1-based.
        let first = try XCTUnwrap(tracker.shots.first)
        XCTAssertEqual(try XCTUnwrap(summary.shots.first).startTime, 2.0 + Double(first.startFrame - 1) / 30,
                       accuracy: 1e-9)
        // Every shot was handed over while recording or at the end.
        XCTAssertEqual(reported.values.map(\.number), summary.shots.map(\.number))
    }

    func testAt60fpsEveryOtherFrameIsAnalysed() async throws {
        let frames = PipelineTests.frames(count: 120)
        let buffers = try frames.map { try Self.buffer($0, width: PipelineTests.width, height: PipelineTests.height) }
        let tracker = try XCTUnwrap(ArrowTracker(configuration: .init(fps: 30, rotation: 0)))
        for buffer in buffers.enumerated().filter({ $0.offset % 2 == 0 }).map(\.element) {
            tracker.push(pixelBuffer: buffer)
        }
        tracker.finish()

        let live = LiveArrowTracker(rate: 30, rotation: 0, acquire: .beam)
        for (index, buffer) in buffers.enumerated() { live.offer(buffer, time: Double(index) / 60) }
        let summary = await Self.finish(live)
        XCTAssertEqual(summary.report, tracker.reportJSON(source: "live"))
        XCTAssertEqual(summary.offeredSlots, frames.count / 2)
        XCTAssertEqual(summary.droppedSlots, 0)
    }

    /// With the trajectory finder, the live tracker's single pass (the
    /// finder deciding as frames arrive, the tracking behind it) must end
    /// with what an upload's two passes find in the same frames.
    func testTrajectoryLiveMatchesTwoPasses() async throws {
        let frames = PipelineTests.frames(count: 80, streak: 12)
        let buffers = try frames.map { try Self.buffer($0, width: PipelineTests.width, height: PipelineTests.height) }
        var configuration = ArrowTracker.Configuration(fps: 30, rotation: 0, acquire: .trajectory, pass: .candidates)
        let candidates = try XCTUnwrap(ArrowTracker(configuration: configuration))
        for buffer in buffers { candidates.push(pixelBuffer: buffer) }
        candidates.finish()
        XCTAssertEqual(candidates.findFlights(sounds: []), 1, "the synthetic streak is one flight")
        configuration.pass = .track
        let tracker = try XCTUnwrap(ArrowTracker(configuration: configuration))
        XCTAssertTrue(candidates.giveFlights(to: tracker))
        for buffer in buffers { tracker.push(pixelBuffer: buffer) }
        tracker.finish()
        XCTAssertEqual(tracker.shotCount, 1)

        let live = LiveArrowTracker(rate: 30, rotation: 0)
        XCTAssertEqual(live.acquire, .trajectory)
        let reported = Shots()
        live.onShot = { reported.add($0) }
        for (index, buffer) in buffers.enumerated() { live.offer(buffer, time: Double(index) / 30) }
        let summary = await Self.finish(live)
        XCTAssertEqual(summary.report, tracker.reportJSON(source: "live"))
        XCTAssertEqual(reported.values.map(\.number), summary.shots.map(\.number))
    }
}

private final class Shots: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [TrackedShot] = []
    func add(_ shot: TrackedShot) { lock.withLock { stored.append(shot) } }
    var values: [TrackedShot] { lock.withLock { stored } }
}
