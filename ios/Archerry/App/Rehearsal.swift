#if DEBUG
import ArrowEngine
import AVFoundation
import UIKit

/// A recording session played from a file with nobody at the phone, to time
/// the live tracker on a device from the command line. Debug builds only.
///
/// Copy a clip into the app's Documents/Rehearsal folder, then launch with
///
///     xcrun devicectl device process launch --console --device <id> \
///         com.archerry.app -rehearse <clip file name>
///
/// The clip plays in real time as if it were the camera, through the writer
/// and live tracker a recording uses. When it ends, the recording is
/// stopped as the stop button stops it, and the time until its arrows are
/// ready is measured. The clip is then analysed again as an upload is. Both
/// results go to the console and to Documents/Rehearsal/<clip>.result.json,
/// and the app quits.
enum Rehearsal {
    static func startIfRequested() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-rehearse"), index + 1 < arguments.count else { return }
        let folder = URL.documentsDirectory.appendingPathComponent("Rehearsal", isDirectory: true)
        let clip = folder.appendingPathComponent(arguments[index + 1])
        UIApplication.shared.isIdleTimerDisabled = true
        if let index = arguments.firstIndex(of: "-ArrowOpenCVThreads"), index + 1 < arguments.count,
           let threads = Int(arguments[index + 1]) {
            ArrowPipeline.setOpenCVThreads(threads)
        }
        Task.detached(priority: .userInitiated) {
            let result = await run(clip: clip)
            let data = (try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            try? data.write(to: clip.appendingPathExtension("result.json"))
            print("REHEARSAL DONE \(clip.lastPathComponent)")
            exit(0)
        }
    }

    /// The hardware model, such as iPhone15,2.
    private static var machine: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private static func say(_ line: String) {
        print("REHEARSAL \(line)")
    }

    private static func run(clip: URL) async -> [String: Any] {
        guard FileManager.default.fileExists(atPath: clip.path) else {
            say("no clip at \(clip.path)")
            return ["error": "no clip"]
        }
        var result: [String: Any] = [
            "arguments": ProcessInfo.processInfo.arguments.dropFirst().joined(separator: " "),
            "clip": clip.lastPathComponent,
            "device": machine,
            "cores": ProcessInfo.processInfo.activeProcessorCount,
            "workers": ArrowPipeline.defaultWorkers,
            "thermal_start": ProcessInfo.processInfo.thermalState.rawValue,
        ]
        say("live: playing \(clip.lastPathComponent) as the camera")
        let live = await recordLive(clip: clip)
        result["live"] = live
        say("live: \(live["note"] as? String ?? "")")
        say("live: frames waiting each second: \((live["backlog"] as? [Int] ?? []).map(String.init).joined(separator: " "))")
        say(String(format: "live: %d shots, ready %.2f s after stop", (live["shots"] as? [Double])?.count ?? 0,
                   live["ready_seconds"] as? Double ?? -1))

        say("file: analysing \(clip.lastPathComponent) as an upload")
        let started = Date()
        do {
            let analysis = try await ArrowAnalysis.analyse(asset: AVURLAsset(url: clip), sound: nil) { _ in }
            let seconds = Date().timeIntervalSince(started)
            let s = analysis.stats
            let note = String(
                format: "%d frames in %.1f s (%.1f fps) · per frame: prepare %.1f ms, motion %.1f, tracking %.1f · slowest tracking %.0f ms",
                s.frames, seconds, Double(s.frames) / max(seconds, 0.001), s.perFrame(s.prepareMilliseconds),
                s.perFrame(s.motionMilliseconds), s.perFrame(s.trackMilliseconds), s.slowestTrackMilliseconds
            )
            say("file: \(note)")
            say("file: \(analysis.shots.count) shots")
            result["file"] = [
                "note": note,
                "seconds": seconds,
                "shots": analysis.shots.map(\.startTime),
                "report": analysis.report,
            ] as [String: Any]
        } catch {
            say("file: failed \(error)")
            result["file"] = ["error": "\(error)"]
        }
        result["thermal_end"] = ProcessInfo.processInfo.thermalState.rawValue
        return result
    }

    /// The clip through a FileCaptureSource and RecordingPipeline, as a
    /// recording on the simulator runs.
    private static func recordLive(clip: URL) async -> [String: Any] {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("rehearsal-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: output) }
        let source = FileCaptureSource(url: clip)
        let pipeline = RecordingPipeline(source: source)
        source.onSample = { buffer in pipeline.handle(buffer) }
        pipeline.onShot = { shot in say(String(format: "live: arrow at %.2f s", shot.startTime)) }
        let started = Date()
        let (finished, ready): (RecordingPipeline.Finished, Double) = await withCheckedContinuation { continuation in
            source.onEnd = {
                // The stop button: from here the user waits for the arrows.
                let stopped = Date()
                pipeline.finish { finished in
                    continuation.resume(returning: (finished, Date().timeIntervalSince(stopped)))
                }
            }
            pipeline.begin(to: output, sensitivity: AppSettings.shared.detectionSensitivity, stabilise: true)
            source.start()
        }
        source.stop()
        return [
            "seconds": Date().timeIntervalSince(started),
            "duration": finished.duration,
            "note": finished.trackerNote,
            "needs_reanalysis": finished.needsReanalysis,
            "ready_seconds": ready,
            "shots": finished.shots.map(\.startTime),
            "report": finished.report,
            "backlog": finished.backlog,
        ]
    }
}
#endif
