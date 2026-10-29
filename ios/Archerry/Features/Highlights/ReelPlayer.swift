import ArrowEngine
import AVFoundation
import Observation
import SwiftUI

/// Plays a highlight reel on a loop and keeps track of which shot is on
/// screen, so the shot strip can follow it.
@Observable
@MainActor
final class ReelPlayback {
    let player = AVPlayer()
    var isMuted = true {
        didSet { player.isMuted = isMuted }
    }
    private(set) var isPaused = false
    /// The shot being shown; nil during the closing summary.
    private(set) var currentShot: Int?

    @ObservationIgnored private(set) var reel: HighlightReel?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?

    init() {
        player.isMuted = true
        player.actionAtItemEnd = .pause
    }

    func load(_ reel: HighlightReel) {
        stopObserving()
        self.reel = reel
        player.replaceCurrentItem(with: reel.playerItem())
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 10), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, let reel = self.reel else { return }
                let shot = reel.shotNumber(at: time.seconds)
                if shot != self.currentShot { self.currentShot = shot }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.player.seek(to: .zero)
                if !self.isPaused { self.player.play() }
            }
        }
        currentShot = reel.segments.first?.shotNumber
        if !isPaused { player.play() }
    }

    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        isPaused = false
        player.play()
    }

    func togglePause() {
        isPaused.toggle()
        if isPaused { player.pause() } else { player.play() }
    }

    func pause() {
        isPaused = true
        player.pause()
    }

    func stop() {
        player.pause()
        stopObserving()
    }

    private func stopObserving() {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
    }
}

/// The reel's picture, fitted inside its frame, with its marks drawn over
/// it. The player shows the reel without its compositor (see
/// `HighlightReel.playerItem()`), so the marks are drawn here, by the same
/// code the export uses, at the player's current time.
struct ReelPlayerView: UIViewRepresentable {
    let playback: ReelPlayback

    func makeUIView(context: Context) -> ReelView {
        let view = ReelView()
        view.playback = playback
        return view
    }

    func updateUIView(_ view: ReelView, context: Context) {
        view.playback = playback
    }
}

final class ReelView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    private var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    private let marks = MarksView()
    private var displayLink: CADisplayLink?

    var playback: ReelPlayback? {
        didSet {
            guard playback !== oldValue else { return }
            playerLayer.player = playback?.player
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        playerLayer.videoGravity = .resizeAspect
        addSubview(marks)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        displayLink?.invalidate()
        displayLink = nil
        guard window != nil else { return }
        // The link holds its target strongly; it is invalidated when the
        // view leaves the window.
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func tick() {
        let rect = playerLayer.videoRect
        if marks.frame != rect { marks.frame = rect }
        guard let playback, let reel = playback.reel, !rect.isEmpty else {
            marks.isHidden = true
            return
        }
        marks.isHidden = false
        let time = playback.player.currentTime().seconds
        guard time.isFinite, time != marks.time || reel !== marks.reel else { return }
        marks.reel = reel
        marks.time = time
        marks.setNeedsDisplay()
    }
}

/// Draws the reel's marks for one moment, scaled from picture pixels.
private final class MarksView: UIView {
    var reel: HighlightReel?
    var time = 0.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ rect: CGRect) {
        guard let reel, let cg = UIGraphicsGetCurrentContext(),
              reel.renderSize.width > 0, reel.renderSize.height > 0
        else { return }
        cg.scaleBy(x: bounds.width / reel.renderSize.width, y: bounds.height / reel.renderSize.height)
        reel.drawOverlay(in: cg, at: time)
    }
}
