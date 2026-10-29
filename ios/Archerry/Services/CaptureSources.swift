import AVFoundation
import CoreMedia
import QuartzCore

/// Recording quality offered on the camera screen.
enum CaptureQuality: String, CaseIterable {
    case hd = "HD"
    case uhd = "4K"
}

/// Where frames come from while a session is framed and recorded.
///
/// On a phone that is the camera. Where there is no camera (the simulator) a
/// video file can stand in, played back in real time, so the rest of the
/// pipeline — writer, shot detection, highlights — runs exactly as it would.
protocol CaptureSource: AnyObject {
    /// Every video and audio buffer, delivered on `queue`.
    var onSample: ((CMSampleBuffer) -> Void)? { get set }
    /// Called on `queue` when a file source reaches its end. Never called by
    /// the camera.
    var onEnd: (() -> Void)? { get set }
    var queue: DispatchQueue { get }
    /// Shows the live picture, filling its bounds.
    var previewLayer: CALayer { get }
    /// Rotation that makes the recorded file play upright.
    var recordingTransform: CGAffineTransform { get }
    /// Writer settings for the buffers this source delivers.
    func writerSettings(
        video: CMFormatDescription?,
        audio: CMFormatDescription?
    ) -> (video: [String: Any]?, audio: [String: Any]?)
    /// The part of each frame, as fractions of it, that `rect` of the
    /// preview shows. Main thread.
    func frameRegion(forPreviewRect rect: CGRect) -> CGRect?
    /// Where on the preview a landing is. Main thread.
    func previewPoint(for landing: ArrowLanding) -> CGPoint?
    func start()
    func stop()
}

// MARK: - Camera

/// The back camera and microphone, through data outputs rather than a movie
/// file output, so the audio can be listened to while it is recorded.
/// Confined to its queues, so it can cross into their closures.
final class CameraCaptureSource: NSObject, CaptureSource, @unchecked Sendable,
    AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {

    var onSample: ((CMSampleBuffer) -> Void)?
    var onEnd: (() -> Void)?
    /// Buffers arrive here; configuration runs on `sessionQueue` so a slow
    /// reconfiguration never stalls them.
    let queue = DispatchQueue(label: "archerry.capture.buffers")
    private let sessionQueue = DispatchQueue(label: "archerry.capture.session")

    private let session = AVCaptureSession()
    private let preview: AVCaptureVideoPreviewLayer
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let device: AVCaptureDevice

    /// Zoom factor at which the wide lens is in use, so that 1× means what it
    /// means in the Camera app on phones whose widest lens is the ultra-wide.
    let wideZoomFactor: CGFloat
    /// Zoom steps offered by the zoom button, in the Camera app's terms.
    let zoomPresets: [Double]
    let maxZoom: Double

    var previewLayer: CALayer { preview }
    /// Buffers come off the sensor in landscape; the phone is held upright.
    var recordingTransform: CGAffineTransform { CGAffineTransform(rotationAngle: .pi / 2) }

    static var isAvailable: Bool { backCamera() != nil }

    init?(includeAudio: Bool) {
        guard let device = Self.backCamera() else { return nil }
        self.device = device
        preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill

        let lenses = device.constituentDevices.map(\.deviceType)
        let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat($0.doubleValue) }
        let hasUltraWide = lenses.contains(.builtInUltraWideCamera)
        let wide = hasUltraWide ? (switchOvers.first ?? 1) : 1
        var presets: [Double] = hasUltraWide ? [0.5, 1, 2] : [1, 2]
        if lenses.contains(.builtInTelephotoCamera), let tele = switchOvers.last {
            let display = Double(tele / wide)
            if display > 2.2 { presets.append(display.rounded()) }
        }
        let highest = Double(min(device.maxAvailableVideoZoomFactor, wide * 15) / wide)
        wideZoomFactor = wide
        maxZoom = highest
        zoomPresets = presets.filter { $0 <= highest }
        super.init()

        sessionQueue.async { self.configure(includeAudio: includeAudio) }
    }

    private static func backCamera() -> AVCaptureDevice? {
        let preferred: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera
        ]
        for type in preferred {
            if let device = AVCaptureDevice.default(type, for: .video, position: .back) {
                return device
            }
        }
        return nil
    }

    private func configure(includeAudio: Bool) {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
            session.addInput(input)
        }
        if includeAudio,
           let microphone = AVCaptureDevice.default(for: .audio),
           let input = try? AVCaptureDeviceInput(device: microphone),
           session.canAddInput(input) {
            session.addInput(input)
        }

        // Recording must not drop frames to keep up with a preview.
        videoOutput.alwaysDiscardsLateVideoFrames = false
        videoOutput.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
        audioOutput.setSampleBufferDelegate(self, queue: queue)
        if includeAudio, session.canAddOutput(audioOutput) { session.addOutput(audioOutput) }

        applyQuality(.hd)
        if let connection = preview.connection, connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        setZoom(1)
    }

    func start() {
        sessionQueue.async {
            if !self.session.isRunning { self.session.startRunning() }
        }
    }

    func stop() {
        sessionQueue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    /// HD records 1080p at 60 fps where the camera can: the tracker was
    /// tuned on 60 fps footage, where an arrow moves half as far per frame.
    /// 4K runs at 30.
    func setQuality(_ quality: CaptureQuality) {
        sessionQueue.async {
            self.session.beginConfiguration()
            self.applyQuality(quality)
            self.session.commitConfiguration()
        }
    }

    private func applyQuality(_ quality: CaptureQuality) {
        let preset: AVCaptureSession.Preset = quality == .uhd ? .hd4K3840x2160 : .hd1920x1080
        session.sessionPreset = session.canSetSessionPreset(preset) ? preset : .high
        guard quality == .hd else { return }
        let fast = device.formats.first { format in
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return size.width == 1920 && size.height == 1080 &&
                format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 60 }
        }
        guard let fast, (try? device.lockForConfiguration()) != nil else { return }
        device.activeFormat = fast
        device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 60)
        device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 60)
        device.unlockForConfiguration()
    }

    /// Zoom in the Camera app's terms: 1 is the wide lens.
    func setZoom(_ display: Double) {
        sessionQueue.async {
            guard (try? self.device.lockForConfiguration()) != nil else { return }
            let factor = CGFloat(display) * self.wideZoomFactor
            self.device.videoZoomFactor = min(
                max(factor, self.device.minAvailableVideoZoomFactor),
                self.device.maxAvailableVideoZoomFactor
            )
            self.device.unlockForConfiguration()
        }
    }

    func writerSettings(
        video: CMFormatDescription?,
        audio: CMFormatDescription?
    ) -> (video: [String: Any]?, audio: [String: Any]?) {
        (
            videoOutput.recommendedVideoSettingsForAssetWriter(writingTo: .mov),
            audio == nil ? nil : audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov)
        )
    }

    func frameRegion(forPreviewRect rect: CGRect) -> CGRect? {
        // Frames arrive as the sensor sees them, which is also the space
        // the preview converts into.
        let region = preview.metadataOutputRectConverted(fromLayerRect: rect)
        return region.isEmpty ? nil : region
    }

    func previewPoint(for landing: ArrowLanding) -> CGPoint? {
        // A landing is in the picture as recorded, a quarter turn from the
        // sensor's frames (`recordingTransform`): turn it back.
        preview.layerPointConverted(fromCaptureDevicePoint: CGPoint(x: landing.y, y: 1 - landing.x))
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        onSample?(sampleBuffer)
    }
}

// MARK: - File

/// Plays a video file as if it were the camera: decoded buffers are handed
/// over when their presentation time comes round on the wall clock.
/// Confined to `queue`, so it can cross into its closures.
final class FileCaptureSource: CaptureSource, @unchecked Sendable {
    var onSample: ((CMSampleBuffer) -> Void)?
    var onEnd: (() -> Void)?
    let queue = DispatchQueue(label: "archerry.capture.file")

    private let url: URL
    private let display = AVSampleBufferDisplayLayer()
    private var reader: AVAssetReader?
    private var videoOutput: AVAssetReaderTrackOutput?
    private var audioOutput: AVAssetReaderTrackOutput?
    private var nextVideo: CMSampleBuffer?
    private var nextAudio: CMSampleBuffer?
    private var timer: DispatchSourceTimer?
    private var clockStart: CFTimeInterval = 0
    private var firstTime: CMTime?
    private var transform: CGAffineTransform = .identity
    /// The frames' size, once known; read on the main thread.
    private let sizeLock = NSLock()
    private var frameSize: CGSize?

    var previewLayer: CALayer { display }
    var recordingTransform: CGAffineTransform { transform }

    init(url: URL) {
        self.url = url
        display.videoGravity = .resizeAspectFill
    }

    func start() {
        let url = url
        Task {
            let asset = AVURLAsset(url: url)
            let video = try? await asset.loadTracks(withMediaType: .video).first
            let transform = (try? await video?.load(.preferredTransform)) ?? .identity
            if let size = try? await video?.load(.naturalSize) {
                self.sizeLock.withLock { self.frameSize = size }
            }
            let tracks = Tracks(
                asset: asset,
                video: video,
                audio: try? await asset.loadTracks(withMediaType: .audio).first
            )
            self.queue.async { self.open(tracks, transform: transform) }
        }
    }

    /// Handed from the loading task to `queue` and only used there.
    private struct Tracks: @unchecked Sendable {
        let asset: AVAsset
        let video: AVAssetTrack?
        let audio: AVAssetTrack?
    }

    func stop() {
        queue.async {
            self.timer?.cancel()
            self.timer = nil
            self.reader?.cancelReading()
            self.reader = nil
        }
    }

    private func open(_ tracks: Tracks, transform: CGAffineTransform) {
        guard let video = tracks.video, let reader = try? AVAssetReader(asset: tracks.asset) else { return }
        self.transform = transform
        let videoOutput = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        reader.add(videoOutput)
        var audioOutput: AVAssetReaderTrackOutput?
        if let audio = tracks.audio {
            let output = AVAssetReaderTrackOutput(track: audio, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ])
            reader.add(output)
            audioOutput = output
        }
        guard reader.startReading() else { return }
        self.reader = reader
        self.videoOutput = videoOutput
        self.audioOutput = audioOutput
        nextVideo = videoOutput.copyNextSampleBuffer()
        nextAudio = audioOutput?.copyNextSampleBuffer()
        firstTime = nextVideo.map(CMSampleBufferGetPresentationTimeStamp)
        clockStart = CACurrentMediaTime()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(4))
        timer.setEventHandler { [weak self] in self?.pump() }
        timer.resume()
        self.timer = timer
    }

    private func pump() {
        guard let firstTime else { return }
        let now = CMTimeAdd(firstTime, CMTime(seconds: CACurrentMediaTime() - clockStart, preferredTimescale: 600))
        while let buffer = nextVideo, CMSampleBufferGetPresentationTimeStamp(buffer) <= now {
            show(buffer)
            onSample?(buffer)
            nextVideo = videoOutput?.copyNextSampleBuffer()
        }
        while let buffer = nextAudio, CMSampleBufferGetPresentationTimeStamp(buffer) <= now {
            onSample?(buffer)
            nextAudio = audioOutput?.copyNextSampleBuffer()
        }
        if nextVideo == nil && nextAudio == nil {
            timer?.cancel()
            timer = nil
            onEnd?()
        }
    }

    private func show(_ buffer: CMSampleBuffer) {
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                first,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        let renderer = display.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(buffer)
    }

    // The display layer shows the frames as decoded, filling its bounds.
    // A file with a turn in it is shown unturned, so its landings are
    // marked off; this source only stands in on the simulator.
    func frameRegion(forPreviewRect rect: CGRect) -> CGRect? {
        guard let shown = shownFrame() else { return nil }
        return CGRect(
            x: (rect.minX - shown.minX) / shown.width, y: (rect.minY - shown.minY) / shown.height,
            width: rect.width / shown.width, height: rect.height / shown.height
        )
    }

    func previewPoint(for landing: ArrowLanding) -> CGPoint? {
        guard let shown = shownFrame() else { return nil }
        return CGPoint(x: shown.minX + landing.x * shown.width, y: shown.minY + landing.y * shown.height)
    }

    private func shownFrame() -> CGRect? {
        guard let size = sizeLock.withLock({ frameSize }), size.width > 0, size.height > 0 else { return nil }
        let bounds = display.bounds
        let scale = max(bounds.width / size.width, bounds.height / size.height)
        let width = size.width * scale, height = size.height * scale
        return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    func writerSettings(
        video: CMFormatDescription?,
        audio: CMFormatDescription?
    ) -> (video: [String: Any]?, audio: [String: Any]?) {
        var videoSettings: [String: Any]?
        if let video {
            let size = CMVideoFormatDescriptionGetDimensions(video)
            videoSettings = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(size.width),
                AVVideoHeightKey: Int(size.height),
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: Int(size.width) * Int(size.height) * 6
                ]
            ]
        }
        var audioSettings: [String: Any]?
        if let audio, let format = CMAudioFormatDescriptionGetStreamBasicDescription(audio)?.pointee {
            audioSettings = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: format.mSampleRate,
                AVNumberOfChannelsKey: Int(format.mChannelsPerFrame),
                AVEncoderBitRateKey: 128_000
            ]
        }
        return (videoSettings, audioSettings)
    }
}
