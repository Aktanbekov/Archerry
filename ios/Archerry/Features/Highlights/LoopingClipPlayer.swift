import AVFoundation
import SwiftUI

/// Plays one stretch of a video on a loop, with no controls — the way a
/// highlight reel shows a single moment over and over.
struct LoopingClipPlayer: UIViewRepresentable {
    let url: URL
    let range: ClosedRange<TimeInterval>
    var isMuted = true
    var isPlaying = true

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = context.coordinator.player
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        let coordinator = context.coordinator
        coordinator.load(url: url, range: range)
        coordinator.player.isMuted = isMuted
        if isPlaying {
            coordinator.player.play()
        } else {
            coordinator.player.pause()
        }
    }

    static func dismantleUIView(_ view: PlayerView, coordinator: Coordinator) {
        coordinator.player.pause()
        coordinator.looper = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        let player = AVQueuePlayer()
        var looper: AVPlayerLooper?
        private var loaded: (URL, ClosedRange<TimeInterval>)?

        func load(url: URL, range: ClosedRange<TimeInterval>) {
            if let loaded, loaded.0 == url, loaded.1 == range { return }
            loaded = (url, range)
            looper = nil
            player.removeAllItems()
            let item = AVPlayerItem(asset: AVURLAsset(url: url))
            let timeRange = CMTimeRange(
                start: CMTime(seconds: range.lowerBound, preferredTimescale: 600),
                end: CMTime(seconds: range.upperBound, preferredTimescale: 600)
            )
            looper = AVPlayerLooper(player: player, templateItem: item, timeRange: timeRange)
        }
    }

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}
