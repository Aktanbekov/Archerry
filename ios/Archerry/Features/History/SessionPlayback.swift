import ArrowEngine
import AVKit
import Photos
import SwiftUI

/// The file a saved session plays from: the app's own recording, or the
/// library video, fetched from iCloud if need be.
enum SessionVideo {
    static func url(for session: ProfileSession, recordingURL: URL?) async -> URL? {
        if let recordingURL { return recordingURL }
        guard let identifier = session.assetIdentifier,
              let asset = try? await LibraryVideo.loadAsset(identifier: identifier, progress: { _ in })
        else { return nil }
        return asset.url
    }
}

/// A saved session replayed: its highlights once it has been analysed,
/// otherwise the plain video.
struct SessionReplay: View {
    let session: ProfileSession
    let recordingURL: URL?

    var body: some View {
        if let shots = session.shots {
            SavedSessionHighlights(session: session, shots: shots, recordingURL: recordingURL)
        } else {
            SessionVideoPlayer(session: session, recordingURL: recordingURL)
        }
    }
}

/// A saved session that has been analysed reopens as its highlights.
struct SavedSessionHighlights: View {
    let session: ProfileSession
    let shots: [TrackedShot]
    let recordingURL: URL?

    @Environment(\.dismiss) private var dismiss
    @State private var recorded: RecordedSession?
    @State private var unavailable = false

    var body: some View {
        Group {
            if let recorded {
                HighlightsView(session: recorded) { dismiss() }
            } else if unavailable {
                NavigationStack {
                    VideoUnavailableView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { dismiss() }
                            }
                        }
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Palette.background)
            }
        }
        .task { await load() }
    }

    private func load() async {
        guard let url = await SessionVideo.url(for: session, recordingURL: recordingURL) else {
            unavailable = true
            return
        }
        recorded = RecordedSession(
            id: session.id,
            date: session.date,
            origin: session.kind == .recorded ? .recorded : .library,
            videoURL: url,
            duration: session.duration,
            shots: shots
        )
    }
}

/// A session saved before the tracker ran on the phone: just its video.
struct SessionVideoPlayer: View {
    let session: ProfileSession
    let recordingURL: URL?

    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var unavailable = false

    var body: some View {
        NavigationStack {
            Group {
                if let player {
                    VideoPlayer(player: player)
                } else if unavailable {
                    VideoUnavailableView()
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.background)
            .navigationTitle(session.kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task { await loadVideo() }
        .onDisappear { player?.pause() }
    }

    private func loadVideo() async {
        if let recordingURL {
            player = AVPlayer(url: recordingURL)
            return
        }
        guard let identifier = session.assetIdentifier,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject
        else {
            unavailable = true
            return
        }
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        let item: AVPlayerItem? = await withCheckedContinuation { continuation in
            PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
                continuation.resume(returning: item)
            }
        }
        if let item {
            player = AVPlayer(playerItem: item)
        } else {
            unavailable = true
        }
    }
}

struct VideoUnavailableView: View {
    var body: some View {
        ContentUnavailableView(
            "Video Unavailable",
            systemImage: "video.slash",
            description: Text("The video was removed, or photo access changed.")
        )
    }
}

extension ProfileSessionKind {
    var title: String { self == .recorded ? "Recorded" : "Uploaded" }
    var systemImage: String { self == .recorded ? "video" : "photo.on.rectangle" }
}
