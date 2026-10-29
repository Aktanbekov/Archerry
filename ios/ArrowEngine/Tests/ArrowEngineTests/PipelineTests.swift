import ArrowEngine
import XCTest

/// `ArrowPipeline` spreads the engine over threads; it must give exactly
/// what one `ArrowTracker` gives the same frames, trace and report alike.
final class PipelineTests: XCTestCase {
    static let width = 540, height = 960

    /// A textured scene on a shaking camera, with one bright streak flying
    /// in from the top left from frame 20 and landing at frame 30. The
    /// streak is `streak` pixels long; at 28 it overlaps where it was a
    /// frame before, which the trajectory finder takes for the place an
    /// object has just left.
    static func frames(count: Int, streak: Int = 28) -> [[UInt8]] {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func random(_ range: ClosedRange<Int>) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return range.lowerBound + Int((seed >> 33) % UInt64(range.count))
        }
        let margin = 16
        let worldWidth = width + 2 * margin, worldHeight = height + 2 * margin
        var world = [UInt8](repeating: 60, count: worldWidth * worldHeight)
        for _ in 0..<500 {
            let w = random(8...40), h = random(8...40)
            let x = random(0...(worldWidth - w)), y = random(0...(worldHeight - h))
            let level = UInt8(random(30...200))
            for row in y..<(y + h) {
                for col in x..<(x + w) { world[row * worldWidth + col] = level }
            }
        }
        var frames: [[UInt8]] = []
        var dx = 0, dy = 0
        for index in 0..<count {
            dx = max(-margin + 2, min(margin - 2, dx + random(-2...2)))
            dy = max(-margin + 2, min(margin - 2, dy + random(-2...2)))
            var frame = [UInt8](repeating: 0, count: width * height)
            for row in 0..<height {
                let source = (row + margin + dy) * worldWidth + margin + dx
                for col in 0..<width { frame[row * width + col] = world[source + col] }
            }
            if index >= 20 {
                // Head of the streak in world coordinates, then on screen.
                let step = min(index, 30) - 20
                let headX = 100 + 14 * step - dx, headY = 150 + 18 * step - dy
                for t in 0..<streak {
                    let x = headX - t * 14 / 23, y = headY - t * 18 / 23
                    for (ox, oy) in [(0, 0), (1, 0), (0, 1)] {
                        let px = x + ox, py = y + oy
                        if px >= 0, px < width, py >= 0, py < height { frame[py * width + px] = 255 }
                    }
                }
            }
            frames.append(frame)
        }
        return frames
    }

    static let configuration = ArrowTracker.Configuration(fps: 30, stabilise: true, videoRange: false)

    /// The single-threaded engine's trace and report for `frames`.
    static func reference(_ frames: [[UInt8]]) throws -> (trace: [String], report: String) {
        let tracker = try XCTUnwrap(ArrowTracker(configuration: configuration))
        var trace: [String] = []
        tracker.setTrace { trace.append($0) }
        for frame in frames {
            frame.withUnsafeBufferPointer {
                _ = tracker.push(luma: $0.baseAddress!, width: width, height: height, bytesPerRow: width)
            }
        }
        tracker.finish()
        tracker.setTrace(nil)
        return (trace, tracker.reportJSON(source: "synthetic"))
    }

    func testPipelineMatchesOneThread() throws {
        let frames = Self.frames(count: 80)
        let expected = try Self.reference(frames)
        XCTAssertEqual(expected.trace.count, frames.count)
        for workers in [1, 3] {
            // A queue of two, so pushing has to wait for room.
            let pipeline = try XCTUnwrap(ArrowPipeline(configuration: Self.configuration, workers: workers, capacity: 2))
            let tracker = pipeline.tracker
            // Written on the tracking thread; read once finish() has joined it.
            var trace: [String] = []
            tracker.setTrace { trace.append($0) }
            for frame in frames {
                let queued = frame.withUnsafeBufferPointer {
                    pipeline.push(luma: $0.baseAddress!, width: Self.width, height: Self.height,
                                  bytesPerRow: Self.width, wait: true)
                }
                XCTAssertTrue(queued)
            }
            XCTAssertTrue(pipeline.finish())
            XCTAssertEqual(trace, expected.trace, "\(workers) workers")
            XCTAssertEqual(tracker.reportJSON(source: "synthetic"), expected.report, "\(workers) workers")
            XCTAssertEqual(pipeline.queued.now, 0)
        }
    }

    func testShotsAreHandedOverAsTheyComplete() throws {
        let frames = Self.frames(count: 80)
        let pipeline = try XCTUnwrap(ArrowPipeline(configuration: Self.configuration, workers: 2))
        let reported = ReportedShots()
        pipeline.setOnShots { tracker in reported.add(tracker.shots.map(\.startFrame)) }
        for frame in frames {
            frame.withUnsafeBufferPointer {
                _ = pipeline.push(luma: $0.baseAddress!, width: Self.width, height: Self.height,
                                  bytesPerRow: Self.width, wait: true)
            }
        }
        XCTAssertTrue(pipeline.finish())
        let shots = pipeline.tracker.shots
        XCTAssertFalse(shots.isEmpty, "the synthetic streak should be tracked")
        // Shots completed by a frame are reported; one still in flight at the
        // end is completed by finish() and read afterwards.
        XCTAssertEqual(reported.values.last ?? [], Array(shots.map(\.startFrame).prefix(reported.values.last?.count ?? 0)))
    }

    func testSkippedFramesAdvanceTheClock() throws {
        let frames = Self.frames(count: 12)
        let pipeline = try XCTUnwrap(ArrowPipeline(configuration: Self.configuration, workers: 2))
        for (index, frame) in frames.enumerated() {
            frame.withUnsafeBufferPointer {
                _ = pipeline.push(luma: $0.baseAddress!, width: Self.width, height: Self.height,
                                  bytesPerRow: Self.width, skippedBefore: index == 5 ? 3 : 0, wait: true)
            }
        }
        XCTAssertTrue(pipeline.finish())
        let stats = pipeline.tracker.stats
        XCTAssertEqual(stats.frames, 12)
        XCTAssertEqual(stats.skipped, 3)
    }

    func testAFullQueueRefusesFramesWithoutWaiting() throws {
        let frames = Self.frames(count: 40)
        let pipeline = try XCTUnwrap(ArrowPipeline(configuration: Self.configuration, workers: 1, capacity: 1))
        var refused = 0
        for frame in frames {
            let queued = frame.withUnsafeBufferPointer {
                pipeline.push(luma: $0.baseAddress!, width: Self.width, height: Self.height,
                              bytesPerRow: Self.width, wait: false)
            }
            if !queued { refused += 1 }
        }
        XCTAssertTrue(pipeline.finish())
        XCTAssertGreaterThan(refused, 0, "frames pushed faster than tracked should overflow a queue of one")
        XCTAssertEqual(pipeline.tracker.stats.frames, frames.count - refused)
    }
}

/// Values appended from the tracking thread.
private final class ReportedShots: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [[Int]] = []
    func add(_ value: [Int]) { lock.withLock { stored.append(value) } }
    var values: [[Int]] { lock.withLock { stored } }
}
