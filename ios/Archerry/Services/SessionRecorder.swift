import ArrowEngine
import AVFoundation
import CoreMotion
import Observation
import UIKit

/// Drives the camera screens: brings the camera up, records a session while
/// the tracker follows every arrow's flight, and hands back the finished
/// recording with the arrows found in it.
@Observable
@MainActor
final class SessionRecorder {
    enum Phase: Equatable {
        case idle
        case starting
        case ready
        case recording
        case finishing
        /// Why the camera cannot be used.
        case unavailable(Unavailable)
    }

    enum Unavailable: Equatable {
        case cameraDenied
        case noCamera
    }

    private(set) var phase: Phase = .idle
    private(set) var microphoneDenied = false
    private(set) var usesDemoVideo = false
    private(set) var recordingStarted: Date?
    /// Arrows the tracker has followed so far in this recording.
    private(set) var shots: [TrackedShot] = []
    /// The last arrow's landing, so the camera can mark it for a moment.
    private(set) var latestLanding: ArrowLanding?
    private(set) var zoom: Double = 1
    private(set) var zoomPresets: [Double] = [1]
    private(set) var maxZoom: Double = 1
    private(set) var quality: CaptureQuality = .hd
    /// nil where the phone cannot tell (no motion sensors).
    private(set) var isSteady: Bool?

    /// Set by the camera screen so a file source that runs out finishes the
    /// recording rather than freezing on its last frame.
    var onSourceEnded: (() -> Void)?
    /// Whether the phone stands on a tripod. The tracker estimates camera
    /// motion either way, as the desktop tracker does.
    var onTripod = true

    private(set) var source: CaptureSource?
    private var pipeline: RecordingPipeline?
    private let motion = CMMotionManager()
    private var recentRotation: [Double] = []
    private var recordingURL: URL?

    var previewLayer: CALayer? { source?.previewLayer }
    var canZoom: Bool { source is CameraCaptureSource }

    /// A clip to rehearse with on the simulator, which has no camera: set
    /// ARCHERRY_DEMO_VIDEO to a video path in the run scheme's environment.
    static var demoVideoURL: URL? {
        #if targetEnvironment(simulator)
        if let path = ProcessInfo.processInfo.environment["ARCHERRY_DEMO_VIDEO"],
           FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        #endif
        return nil
    }

    // MARK: - Lifecycle

    func prepare() async {
        guard phase == .idle else { return }
        phase = .starting

        let source: CaptureSource
        if let demo = Self.demoVideoURL {
            source = FileCaptureSource(url: demo)
            usesDemoVideo = true
        } else {
            guard CameraCaptureSource.isAvailable else {
                phase = .unavailable(.noCamera)
                return
            }
            guard await Self.requestAccess(to: .video) else {
                phase = .unavailable(.cameraDenied)
                return
            }
            let microphone = await Self.requestAccess(to: .audio)
            microphoneDenied = !microphone
            guard let camera = CameraCaptureSource(includeAudio: microphone) else {
                phase = .unavailable(.noCamera)
                return
            }
            zoomPresets = camera.zoomPresets
            maxZoom = camera.maxZoom
            source = camera
        }

        // These run on the capture queue, not the main actor.
        let pipeline = RecordingPipeline(source: source)
        source.onSample = { @Sendable [pipeline] buffer in pipeline.handle(buffer) }
        pipeline.onShot = { @Sendable [weak self] shot in
            Task { @MainActor in self?.tracked(shot) }
        }
        source.onEnd = { @Sendable [weak self] in
            Task { @MainActor in self?.sourceEnded() }
        }
        self.source = source
        self.pipeline = pipeline
        source.start()
        startMotion()
        phase = .ready
    }

    func shutdown() {
        source?.stop()
        motion.stopDeviceMotionUpdates()
        source = nil
        pipeline = nil
        phase = .idle
    }

    // MARK: - Recording

    func startRecording() {
        guard phase == .ready, let pipeline else { return }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(UUID().uuidString).mov")
        recordingURL = url
        shots = []
        latestLanding = nil
        recordingStarted = Date()
        pipeline.begin(to: url, sensitivity: AppSettings.shared.detectionSensitivity, stabilise: true)
        phase = .recording
    }

    /// Where on the preview a landing is.
    func previewPoint(for landing: ArrowLanding) -> CGPoint? {
        source?.previewPoint(for: landing)
    }

    /// A finished recording: the session, and whether the live tracker
    /// fell behind so the file should be analysed again before showing it.
    struct Recording {
        var session: RecordedSession
        var needsReanalysis: Bool
        var trackerNote: String
        var report: String
    }

    /// Stops recording. Returns the recording, or nil if nothing was written.
    func stopRecording() async -> Recording? {
        guard phase == .recording, let pipeline else { return nil }
        phase = .finishing
        let started = recordingStarted ?? Date()
        let finished = await withCheckedContinuation { continuation in
            pipeline.finish { finished in continuation.resume(returning: finished) }
        }
        recordingStarted = nil
        guard let url = finished.url else {
            phase = .ready
            return nil
        }
        #if DEBUG
        print("SessionRecorder: \(finished.trackerNote)")
        #endif
        return Recording(
            session: RecordedSession(
                date: started,
                videoURL: url,
                duration: finished.duration,
                shots: finished.shots
            ),
            needsReanalysis: finished.needsReanalysis,
            trackerNote: finished.trackerNote,
            report: finished.report
        )
    }

    /// An arrow's flight just completed.
    private func tracked(_ shot: TrackedShot) {
        guard phase == .recording || phase == .finishing else { return }
        shots.append(shot)
        latestLanding = ArrowLanding(shot)
        if phase == .recording {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
    }

    private func sourceEnded() {
        if phase == .recording {
            onSourceEnded?()
        } else if phase == .ready {
            source?.start()
        }
    }

    // MARK: - Camera controls

    func setZoom(_ value: Double) {
        guard let camera = source as? CameraCaptureSource else { return }
        let lowest = zoomPresets.first ?? 1
        zoom = min(max(value, lowest), maxZoom)
        camera.setZoom(zoom)
    }

    func cycleZoom() {
        guard !zoomPresets.isEmpty else { return }
        let next = zoomPresets.first { $0 > zoom + 0.05 } ?? zoomPresets[0]
        setZoom(next)
    }

    func cycleQuality() {
        guard phase == .ready, let camera = source as? CameraCaptureSource else { return }
        quality = quality == .hd ? .uhd : .hd
        camera.setQuality(quality)
        camera.setZoom(zoom)
    }

    // MARK: - Steadiness

    /// A camera that moves smears the arrow and shifts the target between
    /// frames, so the screen says when the phone has settled.
    private func startMotion() {
        guard motion.isDeviceMotionAvailable else {
            isSteady = nil
            return
        }
        motion.deviceMotionUpdateInterval = 0.1
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self, let data else { return }
            let rate = data.rotationRate
            let magnitude = (rate.x * rate.x + rate.y * rate.y + rate.z * rate.z).squareRoot()
            self.recentRotation.append(magnitude)
            if self.recentRotation.count > 10 { self.recentRotation.removeFirst() }
            self.isSteady = (self.recentRotation.max() ?? 0) < 0.08
        }
    }

    private static func requestAccess(to type: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: type)
        default: return false
        }
    }
}
