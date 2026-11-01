import AVFoundation
import CoreMedia
import CoreVideo

/// What the tracker needs to know about a video track.
public struct VideoTrackInfo: Sendable {
    /// Size of the decoded buffers, before rotation.
    public var naturalSize: CGSize
    public var preferredTransform: CGAffineTransform
    public var nominalFrameRate: Double
    public var duration: Double
    /// Clockwise degrees (0, 90, 180, 270) that turn decoded buffers upright,
    /// from the track's preferred transform. Mirroring is ignored.
    public var rotation: Int
    /// Size of the upright picture, which every tracker coordinate refers to.
    public var uprightSize: CGSize

    public static func rotation(of transform: CGAffineTransform) -> Int {
        let degrees = atan2(transform.b, transform.a) * 180 / .pi
        let quarter = Int((degrees / 90).rounded())
        return ((quarter * 90) % 360 + 360) % 360
    }

    /// A decoded size turned upright by `rotation`.
    public static func upright(_ size: CGSize, rotation: Int) -> CGSize {
        rotation % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
    }

    /// The size to decode at, before rotation, so that the shorter side is
    /// `limit`: the aspect kept, each side even for 4:2:0. Nil when the
    /// track is no larger, so it decodes as it always has.
    public func reducedSize(shortSideAtMost limit: Int) -> CGSize? {
        let short = min(naturalSize.width, naturalSize.height)
        guard limit > 0, short > CGFloat(limit) else { return nil }
        let scale = CGFloat(limit) / short
        func even(_ side: CGFloat) -> CGFloat { max(2, (side * scale / 2).rounded() * 2) }
        return CGSize(width: even(naturalSize.width), height: even(naturalSize.height))
    }
}

/// Decodes a video's frames in order as video-range 4:2:0 buffers: the
/// format the camera records and the tracker reads luma from. Shared by the
/// app and the arrow-track harness, so both see the same pixels.
public final class VideoFrameReader {
    public enum Failure: Error {
        case noVideo
        case unreadable
    }

    public static func info(of asset: AVAsset) async throws -> VideoTrackInfo {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.noVideo }
        let (size, transform, rate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let duration = try await asset.load(.duration).seconds
        let rotation = VideoTrackInfo.rotation(of: transform)
        let upright = VideoTrackInfo.upright(size, rotation: rotation)
        return VideoTrackInfo(
            naturalSize: size,
            preferredTransform: transform,
            nominalFrameRate: Double(rate),
            duration: duration,
            rotation: rotation,
            uprightSize: upright
        )
    }

    private let asset: AVAsset
    private let size: CGSize?

    /// `size`: have the decoder scale every frame to this size (before
    /// rotation) instead of delivering the track's own.
    public init(asset: AVAsset, size: CGSize? = nil) {
        self.asset = asset
        self.size = size
    }

    /// Calls `body` with each frame and its presentation time, in order,
    /// until the video ends or `body` returns false.
    public func forEachFrame(_ body: (CVPixelBuffer, CMTime) throws -> Bool) async throws {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.noVideo }
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw Failure.unreadable
        }
        var settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ]
        if let size {
            settings[kCVPixelBufferWidthKey as String] = Int(size.width)
            settings[kCVPixelBufferHeightKey as String] = Int(size.height)
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Failure.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw Failure.unreadable }
        defer { reader.cancelReading() }
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            if try !body(buffer, time) { return }
        }
        if reader.status == .failed { throw Failure.unreadable }
    }
}
