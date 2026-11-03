import ArrowEngine
import AVFoundation
import Photos
import SwiftUI

/// The first tab: the two things the app does, recording a session and
/// analysing a video from Photos, and the latest session below them.
struct HomeView: View {
    @Binding var selection: AppTab
    @Environment(ProfileSessionStore.self) private var sessionStore

    @State private var isRecording = false
    @State private var isPickingVideo = false
    @State private var pendingVideo: VideoItem?
    @State private var analysingVideo: VideoItem?
    @State private var uploadSaveError = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    actions
                    latest
                }
                .screenPadding()
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Palette.background)
            .navigationTitle("Home")
        }
        .fullScreenCover(isPresented: $isRecording) {
            RecordSessionView { isRecording = false }
        }
        .sheet(isPresented: $isPickingVideo, onDismiss: startAnalysisIfNeeded) {
            SelectVideoView { item in
                do {
                    try sessionStore.addUploaded(item)
                } catch {
                    uploadSaveError = true
                }
                pendingVideo = item
                isPickingVideo = false
            }
        }
        .fullScreenCover(item: $analysingVideo) { video in
            AnalyzingView(video: video) { analysingVideo = nil }
        }
        .alert("Could not save video", isPresented: $uploadSaveError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The video is still analyzed, but it could not be added to My Shots.")
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 12) {
            PrimaryButton(title: "Record a Session", icon: "record.circle") {
                isRecording = true
            }
            SecondaryButton(title: "Analyze a Video", icon: "photo.on.rectangle") {
                isPickingVideo = true
            }
            Text("Film with the phone on a tripod behind the shooting line, or choose a video from Photos. Archerry follows each arrow and marks where it lands, all on this phone.")
                .font(.footnote)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
    }

    private var latest: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Latest Session")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Palette.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 4)

            if let session = sessionStore.sessions.first {
                Button {
                    selection = .history
                } label: {
                    LatestSessionRow(
                        session: session,
                        recordingURL: sessionStore.recordingURL(for: session)
                    )
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityHint("Opens My Shots")
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No sessions yet")
                        .font(.headline)
                        .foregroundStyle(Palette.textPrimary)
                    Text("Sessions you record or analyze appear here and in My Shots.")
                        .font(.subheadline)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func startAnalysisIfNeeded() {
        guard let pendingVideo else { return }
        self.pendingVideo = nil
        // Let the sheet finish dismissing before the cover comes up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            analysingVideo = pendingVideo
        }
    }
}

/// The newest saved session: when, what kind, and what was measured.
private struct LatestSessionRow: View {
    let session: ProfileSession
    let recordingURL: URL?

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 14))

        layout {
            SessionPoster(session: session, recordingURL: recordingURL)
                .frame(width: 96, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: Metrics.tileRadius, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(Self.dateFormatter.string(from: session.date))
                    .font(.headline)
                    .foregroundStyle(Palette.textPrimary)
                Text(kindLine)
                    .font(.subheadline)
                    .foregroundStyle(Palette.textSecondary)
                Text(resultLine)
                    .font(.subheadline)
                    .foregroundStyle(Palette.textPrimary)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)

            if !typeSize.isAccessibilitySize {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var kindLine: String {
        let seconds = max(0, Int(session.duration.rounded()))
        let length = String(format: "%d:%02d", seconds / 60, seconds % 60)
        return "\(session.kind == .recorded ? "Recorded" : "From Photos") · \(length)"
    }

    private var resultLine: String {
        guard let shots = session.shots else { return "Not analyzed yet" }
        guard !shots.isEmpty else { return "No arrows seen" }
        let arrows = "\(shots.count) \(shots.count == 1 ? "arrow" : "arrows")"
        guard let mark = session.target else { return "\(arrows) · Target not marked" }
        guard let size = SessionGroup(shots: shots, mark: mark).groupSize else { return arrows }
        return "\(arrows) · \(Format.distance(size)) group"
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()
}

/// A frame from the session's video: the app's own recording, or the
/// library video's thumbnail.
private struct SessionPoster: View {
    let session: ProfileSession
    let recordingURL: URL?

    @State private var image: UIImage?

    var body: some View {
        Palette.surfaceElevated
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "video")
                        .foregroundStyle(Palette.textSecondary)
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id: session.id) { await load() }
    }

    private func load() async {
        image = nil
        let size = CGSize(width: 300, height: 300)
        if let recordingURL {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: recordingURL))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = size
            let time = CMTime(seconds: min(1, max(0, session.duration / 2)), preferredTimescale: 600)
            if let (frame, _) = try? await generator.image(at: time), !Task.isCancelled {
                image = UIImage(cgImage: frame)
            }
            return
        }
        guard let identifier = session.assetIdentifier,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject
        else { return }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        PHImageManager.default().requestImage(
            for: asset, targetSize: size, contentMode: .aspectFill, options: options
        ) { result, _ in
            guard let result else { return }
            Task { @MainActor in image = result }
        }
    }
}

#Preview {
    MainTabView()
        .environment(ProfileSessionStore())
        .environment(AuthService())
}
