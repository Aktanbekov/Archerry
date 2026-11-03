import AVFoundation
import Photos
import SwiftUI

/// A still from a session's video, filling whatever frame it is given.
struct SessionThumbnail: View {
    let session: ProfileSession
    let recordingURL: URL?
    /// The largest still worth loading, in pixels.
    var maximumSize = CGSize(width: 800, height: 450)

    @State private var thumbnail: UIImage?

    var body: some View {
        Color.clear
            .overlay {
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                } else {
                    Rectangle()
                        .fill(.quaternary)
                        .overlay {
                            Image(systemName: session.kind.systemImage)
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id: session.id) { await loadThumbnail() }
    }

    private func loadThumbnail() async {
        thumbnail = nil

        if let recordingURL {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: recordingURL))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = maximumSize
            let seconds = min(1, max(0, session.duration / 2))
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            if let (image, _) = try? await generator.image(at: time), !Task.isCancelled {
                thumbnail = UIImage(cgImage: image)
            }
            return
        }

        guard let identifier = session.assetIdentifier,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject
        else { return }

        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: maximumSize,
            contentMode: .aspectFill,
            options: options
        ) { image, _ in
            guard let image else { return }
            Task { @MainActor in thumbnail = image }
        }
    }
}
