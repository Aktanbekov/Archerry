import ArrowEngine
import AVFoundation
import CoreMedia
import CoreVideo

/// Writes a session to disk and tracks arrows in it as it is recorded,
/// buffer by buffer, on the capture source's queue. Buffers flow through all
/// the time the camera is up; they are only written and tracked between
/// `begin` and `finish`.
///
/// The sound track is still listened to, but only for hints. The trajectory
/// finder hears each release as it happens and weighs it as an upload's
/// sound track is weighed; with the beam, a weak flight nobody heard is
/// dropped after stop (`SoundHint`). A sound never makes a shot.
final class RecordingPipeline {
    /// What a finished recording holds.
    struct Finished: Sendable {
        var url: URL?
        var duration: TimeInterval
        var shots: [TrackedShot]
        /// Seconds into the recording at which releases were heard.
        var sounds: [TimeInterval]
        /// The live tracker fell behind enough that the file should be
        /// analysed again.
        var needsReanalysis: Bool
        var trackerNote: String
        var report: String
        /// Frames waiting for the tracker, once a second.
        var backlog: [Int] = []
    }

    /// An arrow's flight just completed, seconds and fractions as in the
    /// file. Called on the tracker's queue.
    var onShot: ((TrackedShot) -> Void)?

    private let source: CaptureSource
    private var lastVideoFormat: CMFormatDescription?
    private var lastAudioFormat: CMFormatDescription?

    private var pendingURL: URL?
    private var sensitivity = 0.65
    private var stabilise = true
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var startTime: CMTime?
    private var endTime: CMTime?
    private var detector: ShotSoundDetector?
    private var samples: [Float] = []
    private var sounds: [TimeInterval] = []
    private var tracker: LiveArrowTracker?

    init(source: CaptureSource) {
        self.source = source
    }

    /// Everything the source produces comes through here.
    func handle(_ buffer: CMSampleBuffer) {
        guard let format = CMSampleBufferGetFormatDescription(buffer) else { return }
        let isVideo = CMFormatDescriptionGetMediaType(format) == kCMMediaType_Video
        if isVideo { lastVideoFormat = format } else { lastAudioFormat = format }

        if isVideo, pendingURL != nil, writer == nil {
            startWriting(at: CMSampleBufferGetPresentationTimeStamp(buffer))
        }
        guard let writer, writer.status == .writing, let startTime else { return }

        let time = CMSampleBufferGetPresentationTimeStamp(buffer)
        if isVideo {
            if let videoInput, videoInput.isReadyForMoreMediaData {
                videoInput.append(buffer)
                endTime = CMTimeAdd(time, CMSampleBufferGetDuration(buffer).isValid
                    ? CMSampleBufferGetDuration(buffer) : .zero)
            }
            // After the frame is handed to the writer: the tracker copies
            // what it needs and returns at once.
            if let tracker, let pixels = CMSampleBufferGetImageBuffer(buffer) {
                tracker.offer(pixels, time: CMTimeGetSeconds(CMTimeSubtract(time, startTime)))
            }
        } else if time >= startTime {
            if let audioInput, audioInput.isReadyForMoreMediaData {
                audioInput.append(buffer)
            }
            listen(to: buffer, at: CMTimeGetSeconds(CMTimeSubtract(time, startTime)))
        }
    }

    /// Starts recording to `url` with the next video frame.
    func begin(to url: URL, sensitivity: Double, stabilise: Bool) {
        source.queue.async {
            self.pendingURL = url
            self.sensitivity = sensitivity
            self.stabilise = stabilise
            self.detector = nil
            self.sounds = []
        }
    }

    /// Stops recording, finishes the file and the tracking. The completion
    /// runs on the source's queue.
    func finish(completion: @escaping @Sendable (Finished) -> Void) {
        source.queue.async {
            let url = self.pendingURL
            self.pendingURL = nil
            let sounds = self.sounds
            let tracker = self.tracker
            let writer = self.writer, start = self.startTime, end = self.endTime
            let inputs = [self.videoInput, self.audioInput]
            // Buffers keep coming until the camera stops; from here they are
            // neither written nor tracked.
            self.reset()
            guard let writer, let start, writer.status == .writing else {
                completion(Finished(url: nil, duration: 0, shots: [], sounds: [], needsReanalysis: false,
                                    trackerNote: "", report: "{}"))
                return
            }
            let duration = end.map { CMTimeGetSeconds(CMTimeSubtract($0, start)) } ?? 0
            for input in inputs { input?.markAsFinished() }
            // The tracker catches up on the frames still queued while the
            // writer closes the file.
            let group = DispatchGroup()
            let result = SummaryBox()
            if let tracker {
                group.enter()
                tracker.finish(source: url?.lastPathComponent ?? "live") { summary in
                    result.summary = summary
                    group.leave()
                }
            }
            group.enter()
            writer.finishWriting { group.leave() }
            group.notify(queue: self.source.queue) {
                let ok = writer.status == .completed
                let summary = result.summary
                let tracked = (summary?.shots ?? []).filter { $0.startTime < duration }
                let shots: [TrackedShot]
                if tracker?.acquire == .trajectory {
                    // The finder already weighed the releases heard.
                    shots = tracked.map { shot in
                        var shot = shot
                        shot.heardAt = SoundHint.heard(shot, in: sounds)
                        return shot
                    }
                } else {
                    shots = SoundHint.apply(to: tracked, sounds: sounds)
                }
                var note = summary.map(Self.note) ?? ""
                if shots.count < tracked.count {
                    note += " · \(tracked.count - shots.count) unheard weak dropped"
                }
                completion(Finished(
                    url: ok ? url : nil,
                    duration: duration,
                    shots: shots,
                    sounds: sounds,
                    needsReanalysis: summary?.needsReanalysis ?? true,
                    trackerNote: note,
                    report: summary?.report ?? "{}",
                    backlog: summary?.backlog ?? []
                ))
            }
        }
    }

    /// Handed from the tracker's queue to the group's notification, which
    /// runs after it.
    private final class SummaryBox: @unchecked Sendable {
        var summary: LiveArrowTracker.Summary?
    }

    private static func note(_ summary: LiveArrowTracker.Summary) -> String {
        let s = summary.stats
        return String(
            format: "live: %d frames · per frame: prepare %.1f ms (in parallel), motion %.1f, tracking %.1f (candidates %.1f, finder %.1f) · slowest tracking %.0f ms · queued at most %d, waiting for the finder at most %d · dropped %d of %d, longest run %d · ready %.2f s after stop",
            s.frames, s.perFrame(s.prepareMilliseconds), s.perFrame(s.motionMilliseconds),
            s.perFrame(s.trackMilliseconds), s.perFrame(s.candidatesMilliseconds), s.perFrame(s.finderMilliseconds),
            s.slowestTrackMilliseconds, summary.mostQueued, s.mostDelayed,
            summary.droppedSlots, summary.offeredSlots, summary.longestDropRun, summary.finishSeconds
        ) + (summary.failed ? " · FAILED" : "")
    }

    private func reset() {
        writer = nil
        videoInput = nil
        audioInput = nil
        startTime = nil
        endTime = nil
        detector = nil
        tracker = nil
    }

    private func startWriting(at time: CMTime) {
        guard let url = pendingURL,
              let writer = try? AVAssetWriter(outputURL: url, fileType: .mov)
        else {
            pendingURL = nil
            return
        }
        let settings = source.writerSettings(video: lastVideoFormat, audio: lastAudioFormat)

        let video = AVAssetWriterInput(mediaType: .video, outputSettings: settings.video)
        video.expectsMediaDataInRealTime = true
        video.transform = source.recordingTransform
        guard writer.canAdd(video) else {
            pendingURL = nil
            return
        }
        writer.add(video)

        if let audioSettings = settings.audio {
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            audio.expectsMediaDataInRealTime = true
            if writer.canAdd(audio) {
                writer.add(audio)
                audioInput = audio
            }
        }

        guard writer.startWriting() else {
            pendingURL = nil
            return
        }
        writer.startSession(atSourceTime: time)
        self.writer = writer
        videoInput = video
        startTime = time
        endTime = time

        var workers = ArrowPipeline.defaultWorkers
        var capacity: Int?
        #if DEBUG
        // For timing on a device: launch with -ArrowWorkers 3 -ArrowCapacity 120.
        if UserDefaults.standard.integer(forKey: "ArrowWorkers") > 0 {
            workers = UserDefaults.standard.integer(forKey: "ArrowWorkers")
        }
        if UserDefaults.standard.integer(forKey: "ArrowCapacity") > 0 {
            capacity = UserDefaults.standard.integer(forKey: "ArrowCapacity")
        }
        #endif
        let tracker = LiveArrowTracker(
            rate: 30, stabilise: stabilise,
            rotation: VideoTrackInfo.rotation(of: source.recordingTransform),
            capacity: capacity, workers: workers
        )
        tracker.onShot = { [weak self] shot in self?.onShot?(shot) }
        self.tracker = tracker
    }

    // MARK: - Listening

    /// Releases heard, kept as hints for the tracker's results.
    private func listen(to buffer: CMSampleBuffer, at time: TimeInterval) {
        guard let sampleRate = AudioSamples.mono(from: buffer, into: &samples) else { return }
        if detector == nil {
            detector = ShotSoundDetector(sampleRate: sampleRate, configuration: .sensitivity(sensitivity))
        }
        let heard = samples.withUnsafeBufferPointer { detector?.process($0, at: time) ?? [] }
        sounds += heard
        for release in heard { tracker?.heard(at: release) }
    }
}
