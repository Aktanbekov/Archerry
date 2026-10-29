import ArrowEngine
import AVFoundation
import XCTest

/// Stage S of tracker/port_parity.py: the engine on the OpenCV slice of the
/// platform the tests run on (the iOS simulator's, under `xcodebuild test`),
/// decoding each clip and running it through an `ArrowPipeline` as the app
/// does. It writes the same report and trace as `arrow-track --source
/// --pipeline`, for port_parity.py to compare with the Python tracker's.
///
/// port_parity.py passes the clips in ARROW_PARITY_JOBS as
/// `name|path|fps|acquire|sounds` separated by `;` (acquire `beam` or
/// `trajectory`, sounds a sounds file or empty), and the output directory in
/// ARROW_PARITY_OUT. Without them the test is skipped.
final class ParityClipTests: XCTestCase {
    func testParityClips() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let jobs = environment["ARROW_PARITY_JOBS"], let out = environment["ARROW_PARITY_OUT"] else {
            throw XCTSkip("run by tracker/port_parity.py --stage S")
        }
        let outDir = URL(fileURLWithPath: out)
        for job in jobs.split(separator: ";") {
            let parts = job.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 3, let fps = Double(parts[2]) else {
                XCTFail("bad job \(job)")
                continue
            }
            let trajectory = parts.count > 3 && parts[3] == "trajectory"
            let sounds = parts.count > 4 && !parts[4].isEmpty ? try Self.sounds(at: parts[4]) : []
            try await run(name: parts[0], url: URL(fileURLWithPath: parts[1]), fps: fps, trajectory: trajectory,
                          sounds: sounds, outDir: outDir)
        }
    }

    /// A sounds file: {"sounds": [seconds]}.
    static func sounds(at path: String) throws -> [Double] {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path)))
        return (object as? [String: Any])?["sounds"] as? [Double] ?? []
    }

    /// One pass over the clip through an `ArrowPipeline`. The tracker
    /// handed to `before` is the one returned: a trace set on it lasts as
    /// long as it does.
    func pass(_ configuration: ArrowTracker.Configuration, asset: AVAsset,
              before: (ArrowTracker) -> Void = { _ in }) async throws -> (ArrowPipeline, ArrowTracker) {
        let pipeline = try XCTUnwrap(ArrowPipeline(configuration: configuration))
        let tracker = pipeline.tracker
        before(tracker)
        try await VideoFrameReader(asset: asset).forEachFrame { buffer, _ in
            pipeline.push(pixelBuffer: buffer, wait: true)
            return true
        }
        XCTAssertTrue(pipeline.finish())
        return (pipeline, tracker)
    }

    /// What `arrow-track --source <url> --fps <fps> --source-name <file name>
    /// --pipeline --report --trace` does; with `trajectory`, `--acquire
    /// trajectory --finder-sounds <file> --flights-out`.
    func run(name: String, url: URL, fps: Double, trajectory: Bool, sounds: [Double], outDir: URL) async throws {
        let asset = AVURLAsset(url: url)
        let info = try await VideoFrameReader.info(of: asset)
        var configuration = ArrowTracker.Configuration(fps: fps, stabilise: true, videoRange: true,
                                                       rotation: info.rotation,
                                                       acquire: trajectory ? .trajectory : .beam)
        let tag = trajectory ? "TS" : "S"
        let traceURL = outDir.appendingPathComponent("\(name).\(tag).trace")
        FileManager.default.createFile(atPath: traceURL.path, contents: nil)
        let trace = try FileHandle(forWritingTo: traceURL)
        defer { try? trace.close() }

        let started = Date()
        var first: ArrowTracker?
        if trajectory {
            configuration.pass = .candidates
            let (_, candidates) = try await pass(configuration, asset: asset)
            XCTAssertNotNil(candidates.findFlights(sounds: sounds))
            try Data((candidates.flightsJSON() + "\n").utf8)
                .write(to: outDir.appendingPathComponent("\(name).\(tag).flights.json"))
            configuration.pass = .track
            first = candidates
        }
        let (pipeline, tracker) = try await pass(configuration, asset: asset) { tracker in
            if let first { XCTAssertTrue(first.giveFlights(to: tracker)) }
            tracker.setTrace { trace.write(Data(($0 + "\n").utf8)) }
        }
        tracker.setTrace(nil)
        _ = pipeline

        let report = tracker.reportJSON(source: url.lastPathComponent)
        try Data((report + "\n").utf8).write(to: outDir.appendingPathComponent("\(name).\(tag).json"))
        let stats = tracker.stats
        let summary = String(format: "%d frames in %.1fs: per frame prepare %.2f ms, motion %.2f ms, tracking %.2f ms (slowest %.1f ms)\n",
                             stats.frames, Date().timeIntervalSince(started), stats.perFrame(stats.prepareMilliseconds),
                             stats.perFrame(stats.motionMilliseconds), stats.perFrame(stats.trackMilliseconds),
                             stats.slowestTrackMilliseconds)
        try Data(summary.utf8).write(to: outDir.appendingPathComponent("\(name).\(tag).txt"))
    }
}
