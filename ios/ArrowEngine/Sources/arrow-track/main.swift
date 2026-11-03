// arrow-track: runs the phone's arrow engine on the Mac.
//
//   arrow-track --source clip.mp4 --report r.json [--trace t.jsonl]
//               [--fps 30] [--stride 2] [--no-stabilise] [--max-frames N]
//   arrow-track --raw-gray W H --fps 30 --report r.json < frames.gray
//   arrow-track --selftest
//   arrow-track --source clip.mp4 --dump-gray frames.gray --max-frames 20
//   arrow-track --source clip.mp4 --highlight reel.mp4
//   arrow-track --source clip.mp4 --sounds --report r.json
//   arrow-track --source clip.mp4 --sounds-only sounds.json
//   arrow-track --source clip.mp4 --pipeline [--workers N] [--capacity N] --report r.json
//   arrow-track --source clip.mp4 --full-size --report r.json
//   arrow-track --source clip.mp4 --acquire beam --report r.json
//   arrow-track --source clip.mp4 --finder-sounds s.json --flights-out f.json
//   arrow-track --raw-gray W H --fps 30 --candidates-out c.bin < frames.gray
//   arrow-track --raw-gray W H --fps 30 --candidates c.bin --report r.json < frames.gray
//   arrow-track --source clip.mp4 --live --report r.json
//   arrow-track --source clip.mp4 --candidate-limit 50000 --report r.json
//
// --source decodes the video exactly as the app does (AVFoundation, video
// range luma, rotation from the track's transform; a video larger than
// 1080p decoded at 1080p, ArrowAnalysis.maximumShortSide). --full-size
// decodes it at its own size instead. --raw-gray reads
// unblurred 8-bit gray frames from stdin instead, which is how
// tracker/port_parity.py feeds the engine the Python tracker's own pixels.
// The report has the format of `motion_tracker.py --report`, so
// tracker/shot_regression.py --report scores it unchanged. --sounds listens
// to the clip's sound track as the app does and applies SoundHint to the
// report: weak shots nobody heard are dropped, and listed under
// "sound_hint". --sounds-only writes just the release times heard, in
// seconds on the file's clock, without running the engine. --pipeline runs the engine as the app does, spread over
// threads (ArrowPipeline), which must give the same report and trace;
// --capacity sets its queue (ArrowAnalysis.queueCapacity by default).
//
// --acquire trajectory (the default, as motion_tracker.py's for a video
// file) finds flights with the trajectory finder: a first pass gathers every
// frame's candidates, the finder runs over them with the releases heard (the
// clip's sound track, or --finder-sounds, a captures/<clip>_sounds.json),
// and a second pass tracks, seeding from the flights. --flights-out writes
// the flights the finder chose. --raw-gray cannot be read twice, so it takes
// the passes as two runs: --candidates-out writes the first pass's
// candidates (and runs the finder), --candidates reads them for the second.
// --live runs the single pass the app records with, the tracking a few
// seconds behind the finder. --acquire beam is the engine's original way.
// --candidate-limit lowers the candidate table's limit (a few million
// blobs), to see what a clip with motion everywhere does: the first pass
// stops and arrow-track exits 3, as the app's analysis fails with
// ArrowAnalysis.Failure.tooMuchMotion; live finds no more flights.
import ArrowEngine
import AVFoundation
import Foundation

struct Options {
    var source: String?
    var rawGray: (width: Int, height: Int)?
    var sourceName: String?
    var report: String?
    var trace: String?
    var dumpGray: String?
    var highlight: String?
    var fps: Double?
    var stride = 1
    var stabilise = true
    var maxFrames = 0
    var selfTest = false
    var sounds = false
    var soundsOnly: String?
    var pipeline = false
    var workers = ArrowPipeline.defaultWorkers
    var acquire = ArrowTracker.Acquire.trajectory
    var candidatesOut: String?
    var candidatesIn: String?
    var finderSounds: String?
    var flightsOut: String?
    var live = false
    var fullSize = false
    var capacity: Int?
    var candidateLimit: Int?
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

func parse() -> Options {
    var options = Options()
    var args = Array(CommandLine.arguments.dropFirst())
    func next(_ flag: String) -> String {
        guard !args.isEmpty else { fail("\(flag) needs a value") }
        return args.removeFirst()
    }
    while !args.isEmpty {
        let arg = args.removeFirst()
        switch arg {
        case "--source": options.source = next(arg)
        case "--raw-gray":
            guard let w = Int(next(arg)), let h = Int(next(arg)) else { fail("--raw-gray W H") }
            options.rawGray = (w, h)
        case "--source-name": options.sourceName = next(arg)
        case "--report": options.report = next(arg)
        case "--trace": options.trace = next(arg)
        case "--dump-gray": options.dumpGray = next(arg)
        case "--highlight": options.highlight = next(arg)
        case "--fps": options.fps = Double(next(arg))
        case "--stride": options.stride = max(1, Int(next(arg)) ?? 1)
        case "--no-stabilise": options.stabilise = false
        case "--max-frames": options.maxFrames = Int(next(arg)) ?? 0
        case "--selftest": options.selfTest = true
        case "--sounds": options.sounds = true
        case "--sounds-only": options.soundsOnly = next(arg)
        case "--pipeline": options.pipeline = true
        case "--workers": options.workers = max(1, Int(next(arg)) ?? 1)
        case "--acquire":
            switch next(arg) {
            case "beam": options.acquire = .beam
            case "trajectory": options.acquire = .trajectory
            default: fail("--acquire beam|trajectory")
            }
        case "--candidates-out": options.candidatesOut = next(arg)
        case "--candidates": options.candidatesIn = next(arg)
        case "--finder-sounds": options.finderSounds = next(arg)
        case "--flights-out": options.flightsOut = next(arg)
        case "--live": options.live = true
        case "--full-size": options.fullSize = true
        case "--capacity": options.capacity = max(1, Int(next(arg)) ?? 1)
        case "--candidate-limit": options.candidateLimit = max(0, Int(next(arg)) ?? 0)
        default: fail("unknown argument \(arg)")
        }
    }
    return options
}

final class LineWriter {
    private let handle: FileHandle
    init?(path: String) {
        FileManager.default.createFile(atPath: path, contents: nil)
        guard let handle = FileHandle(forWritingAtPath: path) else { return nil }
        self.handle = handle
    }
    func write(_ line: String) { handle.write(Data((line + "\n").utf8)) }
    func close() { try? handle.close() }
}

/// The engine on one thread (ArrowTracker), or spread over threads as the
/// app runs it (ArrowPipeline).
final class Engine {
    let tracker: ArrowTracker
    private let pipeline: ArrowPipeline?

    init(configuration: ArrowTracker.Configuration, pipeline workers: Int?) {
        if let workers {
            let capacity = options.capacity ?? ArrowAnalysis.queueCapacity(workers: workers)
            guard let pipeline = ArrowPipeline(configuration: configuration, workers: workers, capacity: capacity) else {
                fail("could not create the engine")
            }
            self.pipeline = pipeline
            tracker = pipeline.tracker
        } else {
            guard let tracker = ArrowTracker(configuration: configuration) else { fail("could not create the engine") }
            self.tracker = tracker
            pipeline = nil
        }
        if let limit = options.candidateLimit { tracker.setCandidateLimit(limit) }
    }

    func push(pixelBuffer: CVPixelBuffer) {
        if let pipeline { pipeline.push(pixelBuffer: pixelBuffer, wait: true) } else { tracker.push(pixelBuffer: pixelBuffer) }
    }

    func push(luma: UnsafePointer<UInt8>, width: Int, height: Int) {
        if let pipeline {
            pipeline.push(luma: luma, width: width, height: height, bytesPerRow: width, wait: true)
        } else {
            tracker.push(luma: luma, width: width, height: height, bytesPerRow: width)
        }
    }

    func finish() {
        if let pipeline {
            guard pipeline.finish() else { fail("a frame could not be analysed") }
            let queued = pipeline.queued
            print("pipeline: \(ArrowPipeline.defaultWorkers) default workers, at most \(queued.most) frames queued")
        } else {
            tracker.finish()
        }
    }
}

let options = parse()

if options.selfTest {
    let (failures, summary) = ArrowTracker.selfTest()
    print("OpenCV \(ArrowTracker.openCVVersion), port of motion_tracker.py \(ArrowTracker.portOf)")
    print(summary, terminator: "")
    exit(failures == 0 ? 0 : 1)
}

if let path = options.soundsOnly {
    guard let source = options.source else { fail("--sounds-only needs --source") }
    let sounds: [Double]
    do { sounds = try await ShotSoundDetector.sounds(in: AVURLAsset(url: URL(fileURLWithPath: source))) } catch {
        fail("cannot read the sound: \(error)")
    }
    let json: [String: Any] = [
        "source": options.sourceName ?? source,
        "detector": "ShotSoundDetector, default configuration",
        "sounds": sounds.map { ($0 * 1000).rounded() / 1000 },
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) else {
        fail("cannot write the sounds")
    }
    do { try data.write(to: URL(fileURLWithPath: path)) } catch { fail("cannot write \(path): \(error)") }
    print("sounds: \(sounds.count) heard in \(source)")
    exit(0)
}

var traceWriter: LineWriter?
if let path = options.trace {
    guard let writer = LineWriter(path: path) else { fail("cannot write \(path)") }
    traceWriter = writer
}

/// Release times in seconds: a sounds file (a list, or {"sounds": [...]}).
func readSounds(_ path: String) -> [Double] {
    guard let data = FileManager.default.contents(atPath: path),
          let json = try? JSONSerialization.jsonObject(with: data) else { fail("cannot read \(path)") }
    if let list = json as? [Double] { return list }
    if let object = json as? [String: Any], let list = object["sounds"] as? [Double] { return list }
    fail("\(path) holds no sounds")
}

func write(_ text: String, to path: String) {
    do { try Data((text + "\n").utf8).write(to: URL(fileURLWithPath: path)) } catch { fail("cannot write \(path): \(error)") }
}

/// After a first pass: run the finder and write what was asked for. The
/// engine then holds the flights for the second pass.
func findFlights(_ candidates: ArrowTracker, sounds: [Double]) {
    if let path = options.candidatesOut, !candidates.saveCandidates(to: path) { fail("cannot write \(path)") }
    if candidates.candidatesFull {
        FileHandle.standardError.write(Data("too much motion: the candidate table is full (ArrowAnalysis.Failure.tooMuchMotion)\n".utf8))
        exit(3)
    }
    guard let count = candidates.findFlights(sounds: sounds) else { fail("the finder failed") }
    print("trajectory finder: \(count) flights, \(sounds.count) sounds")
    if let path = options.flightsOut { write(candidates.flightsJSON(), to: path) }
}

let started = Date()
var tracker: ArrowTracker!
var sourceName = "stdin"
var frameTimes: [Double] = []
var sourceAsset: AVURLAsset?
var uprightSize = CGSize.zero

let trajectory = options.acquire == .trajectory
if let (width, height) = options.rawGray {
    guard let fps = options.fps else { fail("--raw-gray needs --fps") }
    sourceName = options.sourceName ?? "stdin"
    let sounds = options.finderSounds.map(readSounds) ?? []
    var base = ArrowTracker.Configuration(fps: fps, stabilise: options.stabilise, videoRange: false, rotation: 0,
                                          acquire: options.acquire)
    // The first pass, or a second fed the first's candidates from a file.
    var first: ArrowTracker?
    if trajectory && !options.live {
        if let path = options.candidatesIn {
            guard let loaded = ArrowTracker(configuration: { var c = base; c.pass = .candidates; return c }()),
                  loaded.loadCandidates(from: path) else { fail("cannot read \(path)") }
            findFlights(loaded, sounds: sounds)
            first = loaded
        } else if options.candidatesOut == nil {
            fail("--raw-gray with --acquire trajectory takes two runs: --candidates-out, then --candidates")
        } else {
            base.pass = .candidates
        }
    }
    if options.live { base.pass = .live }
    let engine = Engine(configuration: base, pipeline: options.pipeline ? options.workers : nil)
    tracker = engine.tracker
    if let first, !first.giveFlights(to: tracker) { fail("cannot give the flights") }
    if let traceWriter, base.pass != .candidates { tracker.setTrace { traceWriter.write($0) } }
    if base.pass == .live { for t in sounds { tracker.addSound(at: t) } }
    let frameBytes = width * height
    let input = FileHandle.standardInput
    var frames = 0
    while options.maxFrames == 0 || frames < options.maxFrames {
        var data = Data()
        while data.count < frameBytes {
            guard let chunk = try? input.read(upToCount: frameBytes - data.count), !chunk.isEmpty else { break }
            data.append(chunk)
        }
        guard data.count == frameBytes else { break }
        data.withUnsafeBytes { raw in
            engine.push(luma: raw.bindMemory(to: UInt8.self).baseAddress!, width: width, height: height)
        }
        frames += 1
    }
    engine.finish()
    if base.pass == .candidates {
        findFlights(tracker, sounds: sounds)
        print(String(format: "first pass: %d frames in %.1fs", frames, Date().timeIntervalSince(started)))
        exit(0)
    }
} else if let source = options.source {
    let asset = AVURLAsset(url: URL(fileURLWithPath: source))
    let info: VideoTrackInfo
    do { info = try await VideoFrameReader.info(of: asset) } catch { fail("cannot read \(source): \(error)") }
    sourceAsset = asset
    let decodedSize = options.fullSize ? nil : info.reducedSize(shortSideAtMost: ArrowAnalysis.maximumShortSide)
    uprightSize = decodedSize.map { VideoTrackInfo.upright($0, rotation: info.rotation) } ?? info.uprightSize
    sourceName = options.sourceName ?? source
    let fps = options.fps ?? (info.nominalFrameRate / Double(options.stride))
    var base = ArrowTracker.Configuration(fps: fps, stabilise: options.stabilise, videoRange: true,
                                          rotation: info.rotation, acquire: options.acquire)
    var sounds: [Double] = []
    if trajectory {
        if let path = options.finderSounds {
            sounds = readSounds(path)
        } else {
            // As the app hears them, to the millisecond as the sounds files
            // keep them.
            do { sounds = try await ShotSoundDetector.sounds(in: asset) } catch { fail("cannot read the sound: \(error)") }
            sounds = sounds.map { ($0 * 1000).rounded() / 1000 }
        }
    }

    /// One pass over the file; returns the engine.
    func pass(_ configuration: ArrowTracker.Configuration, before: (ArrowTracker) -> Void) async -> ArrowTracker {
        let engine = Engine(configuration: configuration, pipeline: options.pipeline ? options.workers : nil)
        before(engine.tracker)
        var decoded = 0
        var pushed = 0
        var grayWriter: FileHandle?
        if let path = options.dumpGray, configuration.pass != .candidates {
            FileManager.default.createFile(atPath: path, contents: nil)
            grayWriter = FileHandle(forWritingAtPath: path)
        }
        frameTimes = []
        do {
            try await VideoFrameReader(asset: asset, size: decodedSize).forEachFrame { buffer, time in
                defer { decoded += 1 }
                guard decoded % options.stride == 0 else { return true }
                // As ArrowAnalysis: a full table takes nothing more.
                if configuration.pass == .candidates && engine.tracker.candidatesFull { return false }
                frameTimes.append(time.seconds)
                engine.push(pixelBuffer: buffer)
                if let grayWriter, let frame = engine.tracker.lastFrame() { grayWriter.write(Data(frame.luma)) }
                pushed += 1
                return options.maxFrames == 0 || pushed < options.maxFrames
            }
        } catch {
            fail("decoding failed: \(error)")
        }
        engine.finish()
        return engine.tracker
    }

    if trajectory && !options.live {
        base.pass = .candidates
        var first: ArrowTracker? = await pass(base) { _ in }
        print(String(format: "first pass: %d frames in %.1fs", first!.stats.frames, Date().timeIntervalSince(started)))
        findFlights(first!, sounds: sounds)
        base.pass = .track
        tracker = await pass(base) { second in
            // As the app does, the first pass goes before the second decodes.
            guard first?.giveFlights(to: second) == true else { fail("cannot give the flights") }
            first = nil
            if let traceWriter { second.setTrace { traceWriter.write($0) } }
        }
    } else {
        if options.live { base.pass = .live }
        tracker = await pass(base) { engine in
            if let traceWriter { engine.setTrace { traceWriter.write($0) } }
            if options.live { for t in sounds { engine.addSound(at: t) } }
        }
        if options.live, let path = options.flightsOut { write(tracker.flightsJSON(), to: path) }
    }
} else {
    fail("give --source FILE, --raw-gray W H, or --selftest")
}

traceWriter?.close()
var report = tracker.reportJSON(source: sourceName)
var shots = tracker.shots.map { TrackedShot($0, frameTimes: frameTimes, size: uprightSize) }

if options.sounds {
    guard let asset = sourceAsset else { fail("--sounds needs --source") }
    let sounds: [Double]
    do { sounds = try await ShotSoundDetector.sounds(in: asset) } catch { fail("cannot read the sound: \(error)") }
    let kept = Set(SoundHint.kept(shots, sounds: sounds).map(\.number))
    let dropped = shots.filter { !kept.contains($0.number) }
    guard var json = (try? JSONSerialization.jsonObject(with: Data(report.utf8))) as? [String: Any],
          let reported = json["shots"] as? [[String: Any]]
    else { fail("cannot read the engine's report") }
    json["shots"] = reported.filter { kept.contains(($0["shot"] as? Int) ?? -1) }
    json["sound_hint"] = [
        "sounds": sounds.map { ($0 * 1000).rounded() / 1000 },
        "window": [-SoundHint.before, SoundHint.after],
        "applies": SoundHint.applies(to: shots, sounds: sounds),
        "dropped_shots": dropped.map(\.number),
    ] as [String: Any]
    guard let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]),
          let text = String(data: data, encoding: .utf8)
    else { fail("cannot write the report") }
    report = text
    print(String(format: "sounds: %d heard, %@; dropped %d weak shots nobody heard: %@", sounds.count,
                 SoundHint.applies(to: shots, sounds: sounds) ? "a strong shot was heard" : "no strong shot was heard, so none dropped",
                 dropped.count,
                 dropped.map { String(format: "%d (%.2fs)", $0.number, $0.startTime) }.joined(separator: ", ")))
    shots = SoundHint.apply(to: shots, sounds: sounds)
}

if let path = options.report {
    do {
        try Data((report + "\n").utf8).write(to: URL(fileURLWithPath: path))
    } catch {
        fail("cannot write \(path): \(error)")
    }
}
let stats = tracker.stats
let seconds = Date().timeIntervalSince(started)
print(String(format: "%d frames (%d duplicate, %d skipped) %dx%d in %.1fs: %.2f ms/frame engine, %.2f ms stabiliser, slowest %.1f ms",
             stats.frames, stats.duplicates, stats.skipped, stats.width, stats.height, seconds,
             stats.millisecondsPerFrame,
             stats.frames > 0 ? stats.stabiliserMilliseconds / Double(stats.frames) : 0,
             stats.slowestMilliseconds))
print(String(format: "per frame: prepare %.2f ms, motion %.2f ms, tracking %.2f ms (slowest %.1f ms)",
             stats.perFrame(stats.prepareMilliseconds), stats.perFrame(stats.motionMilliseconds),
             stats.perFrame(stats.trackMilliseconds), stats.slowestTrackMilliseconds))
if options.live {
    print(String(format: "live: candidates %.2f ms, finder %.2f ms per frame; at most %d frames waited for the finder%@",
                 stats.perFrame(stats.candidatesMilliseconds), stats.perFrame(stats.finderMilliseconds),
                 stats.mostDelayed, stats.candidatesFull ? "; the candidate table filled up" : ""))
}
for shot in tracker.shots {
    print(String(format: "shot %d: frames %d-%d, %@ landing (%.1f, %.1f)%@",
                 shot.number, shot.startFrame, shot.impactFrame,
                 shot.persistent ? "persistent" : "estimated", shot.landingX, shot.landingY,
                 shot.weakAcquisition ? ", weak acquisition" : ""))
}

if let path = options.highlight {
    guard let asset = sourceAsset else { fail("--highlight needs --source") }
    do {
        guard let reel = try await HighlightReel.make(asset: asset, shots: shots) else {
            fail("no shots, so no highlight reel")
        }
        try await reel.export(to: URL(fileURLWithPath: path))
        let parts = reel.segments.map { s in
            String(format: "%@ %.1f-%.1fs", s.shotNumber.map { "shot \($0)" } ?? "summary", s.start, s.start + s.duration)
        }
        print(String(format: "highlight reel %.1fs: ", reel.duration) + parts.joined(separator: ", "))
    } catch {
        fail("highlight reel failed: \(error)")
    }
}
