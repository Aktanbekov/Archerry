import AVFoundation
import Photos

/// Opens a video picked from the photo library as a file the tracker, the
/// player and the highlight reel can all read.
enum LibraryVideo {
    enum Failure: LocalizedError, Equatable {
        case notInLibrary
        case unavailable
        case noVideo
        case unreadable
        case tooMuchMotion

        var errorDescription: String? {
            switch self {
            case .notInLibrary: return "This is a sample clip"
            case .unavailable: return "Couldn't load this video"
            case .noVideo: return "This file has no picture"
            case .unreadable: return "Couldn't read this video"
            case .tooMuchMotion: return "Too much movement to find arrows"
            }
        }

        var recoverySuggestion: String? {
            switch self {
            case .notInLibrary:
                return "Allow photo access to analyze your own videos."
            case .unavailable:
                return "If it is stored in iCloud, check your connection and try again."
            case .noVideo, .unreadable:
                return "Try another video."
            case .tooMuchMotion:
                return "Film from a tripod or a steady spot, with the target in view."
            }
        }
    }

    /// The library video as a file. Downloads it from iCloud first if
    /// needed, reporting 0...1.
    static func loadAsset(
        identifier: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> AVURLAsset {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject
        else { throw Failure.notInLibrary }
        let options = PHVideoRequestOptions()
        // The original file: slow-motion edits come back as compositions,
        // which have no file to play clips from.
        options.version = .original
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.progressHandler = { value, _, _, _ in progress(value) }
        return try await withCheckedThrowingContinuation { continuation in
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { video, _, _ in
                if let file = video as? AVURLAsset {
                    continuation.resume(returning: file)
                } else {
                    continuation.resume(throwing: Failure.unavailable)
                }
            }
        }
    }

    /// Width over height as the video plays, after its rotation.
    static func displayAspect(of asset: AVAsset) async -> CGFloat? {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (size, transform) = try? await track.load(.naturalSize, .preferredTransform)
        else { return nil }
        let shown = size.applying(transform)
        let width = abs(shown.width), height = abs(shown.height)
        return height > 0 ? width / height : nil
    }
}
