import ArrowEngine
import AVFoundation
import AVKit
import Photos
import SwiftUI

/// What a session comes back as: one reel of every arrow the tracker
/// followed, each flight slowed down with its path traced and its landing
/// marked, ending on a frame with every landing numbered.
struct HighlightsView: View {
    let session: RecordedSession
    /// Debug builds: tracker timing and its report, for checking a phone
    /// result against the desktop tracker.
    var debugNote: String?
    var debugReport: String?
    var onDone: () -> Void

    @State private var playback = ReelPlayback()
    @State private var reel: HighlightReel?
    @State private var reelFailed = false
    @State private var thumbnails: [Int: UIImage] = [:]
    /// Width over height as the video plays. Recordings are upright 9:16;
    /// library videos can be anything.
    @State private var aspect: CGFloat = 9 / 16
    @State private var saveState: SaveState = .idle
    @State private var fullSaveState: SaveState = .idle
    @State private var watchingFullSession = false
    /// Saving failed because the app may not add to Photos.
    @State private var photosDenied = false

    private enum SaveState: Equatable {
        case idle, saving, saved, failed
    }

    private var shots: [TrackedShot] { session.shots }

    init(session: RecordedSession, debugNote: String? = nil, debugReport: String? = nil,
         onDone: @escaping () -> Void) {
        self.session = session
        self.debugNote = debugNote
        self.debugReport = debugReport
        self.onDone = onDone
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                summary

                player
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !shots.isEmpty {
                    strip
                }

                buttons

                #if DEBUG
                if let debugNote {
                    Text(debugNote)
                        .font(.caption.monospaced())
                        .foregroundStyle(Palette.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                #endif
            }
            .screenPadding()
            .padding(.bottom, 8)
            .background(Palette.background.ignoresSafeArea())
            .navigationTitle("Highlights")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDone)
                        .fontWeight(.semibold)
                }
                #if DEBUG
                if let debugReport {
                    ToolbarItem(placement: .topBarLeading) {
                        ShareLink(item: debugReport, preview: SharePreview("Tracker report")) {
                            Image(systemName: "doc.text.magnifyingglass")
                        }
                        .accessibilityLabel("Share tracker report")
                    }
                }
                #endif
            }
        }
        .task {
            let asset = AVURLAsset(url: session.videoURL)
            if let shown = await LibraryVideo.displayAspect(of: asset) {
                aspect = shown
            }
            await buildReel(asset: asset)
        }
        .onDisappear { playback.stop() }
        .alert("Photos Access Is Off", isPresented: $photosDenied) {
            Button("Open Settings") { SystemSettings.open() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("To save videos, allow Archerry to add to your photo library in Settings.")
        }
        .sheet(isPresented: $watchingFullSession) {
            VideoPlayer(player: AVPlayer(url: session.videoURL))
                .ignoresSafeArea()
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Sections

    private var summary: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(shots.isEmpty ? "No arrows seen" : "\(shots.count) \(shots.count == 1 ? "arrow" : "arrows")")
                    .font(.statValueLarge)
                    .foregroundStyle(Palette.textPrimary)
                Text(detailLine)
                    .font(.footnote)
                    .foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            Button {
                playback.pause()
                watchingFullSession = true
            } label: {
                Label("Full Video", systemImage: "play.rectangle")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .tint(Palette.accent)
        }
        .padding(.top, 4)
    }

    private var player: some View {
        ZStack {
            if shots.isEmpty {
                LoopingClipPlayer(
                    url: session.videoURL,
                    range: 0...max(session.duration, 0.1),
                    isMuted: playback.isMuted,
                    isPlaying: !playback.isPaused
                )
                .background(Color.black)
            } else if reel != nil {
                ReelPlayerView(playback: playback)
                    .background(Color.black)
            } else {
                Color.black
                if reelFailed {
                    Text("Couldn't build the highlights.")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                } else {
                    ProgressView().tint(.white)
                }
            }

            if playback.isPaused {
                Image(systemName: "play.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.white.opacity(0.9))
                    .shadow(radius: 8)
            }

            VStack {
                Spacer()
                HStack(alignment: .bottom) {
                    if shots.isEmpty {
                        Text(noShotsHint)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(10)
                            .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                    }
                    Spacer()
                    Button {
                        playback.isMuted.toggle()
                    } label: {
                        Image(systemName: playback.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(Color.black.opacity(0.55), in: Circle())
                    }
                    .accessibilityLabel(playback.isMuted ? "Unmute" : "Mute")
                }
            }
            .padding(12)
        }
        .aspectRatio(aspect, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.tileRadius, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { playback.togglePause() }
        .gesture(
            DragGesture(minimumDistance: 24).onEnded { value in
                let dx = value.translation.width
                guard abs(dx) > abs(value.translation.height), abs(dx) > 40 else { return }
                step(dx < 0 ? 1 : -1)
            }
        )
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Next shot") { step(1) }
        .accessibilityAction(named: "Previous shot") { step(-1) }
    }

    private var strip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(shots) { shot in
                        Button {
                            select(shot.number)
                        } label: {
                            thumbnail(for: shot)
                        }
                        .buttonStyle(.plain)
                        .id(shot.number)
                        .accessibilityLabel("Shot \(shot.number)")
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
            .frame(height: 84)
            .onChange(of: playback.currentShot) { _, number in
                guard let number else { return }
                withAnimation { proxy.scrollTo(number, anchor: .center) }
            }
        }
    }

    private func thumbnail(for shot: TrackedShot) -> some View {
        let isSelected = shot.number == playback.currentShot
        return ZStack(alignment: .bottomLeading) {
            if let image = thumbnails[shot.number] {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Palette.surfaceElevated
            }
            Text("\(shot.number)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .shadow(radius: 3)
                .padding(5)
                .background(Color.black.opacity(0.55), in: Circle())
        }
        .frame(width: 46, height: 80)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isSelected ? Palette.accent : .clear, lineWidth: 2.5)
        )
    }

    @ViewBuilder
    private var buttons: some View {
        if !shots.isEmpty {
            PrimaryButton(title: saveTitle(saveState, idle: "Save Highlight"),
                          icon: saveState == .saved ? "checkmark" : "square.and.arrow.down") {
                guard reel != nil, saveState == .idle || saveState == .failed else { return }
                Task { await saveHighlight() }
            }
        }
        if session.origin == .recorded {
            SecondaryButton(title: saveTitle(fullSaveState, idle: "Save Full Video")) {
                guard fullSaveState == .idle || fullSaveState == .failed else { return }
                Task { await saveFullVideo() }
            }
        }
    }

    private var detailLine: String {
        var line = "\(Format.shotDate.string(from: session.date)) · \(CameraStageView.clock(session.duration))"
        let seen = shots.filter(\.landingSeen).count
        if !shots.isEmpty {
            line += seen == shots.count ? " · landings seen" :
                seen == 0 ? " · landings from flight" : " · \(seen) landings seen"
        }
        return line
    }

    private var noShotsHint: String {
        "No arrow was seen in flight. The camera needs a clear view of the arrow's path, held steady."
    }

    private func saveTitle(_ state: SaveState, idle: String) -> String {
        switch state {
        case .idle: return idle
        case .saving: return "Saving…"
        case .saved: return "Saved to Photos"
        case .failed: return "Try Again"
        }
    }

    // MARK: - Actions

    private func select(_ number: Int) {
        guard let segment = reel?.segment(forShot: number) else { return }
        playback.seek(to: segment.start)
    }

    private func step(_ delta: Int) {
        let current = playback.currentShot ?? (delta > 0 ? 0 : shots.count + 1)
        let next = current + delta
        guard (1...shots.count).contains(next) else { return }
        select(next)
    }

    private func buildReel(asset: AVURLAsset) async {
        guard !shots.isEmpty else { return }
        do {
            guard let built = try await HighlightReel.make(asset: asset, shots: shots) else {
                reelFailed = true
                return
            }
            reel = built
            playback.load(built)
            await loadThumbnails(built)
        } catch {
            reelFailed = true
        }
    }

    /// Each thumbnail is the reel just after its arrow landed, marks and all.
    private func loadThumbnails(_ reel: HighlightReel) async {
        let generator = AVAssetImageGenerator(asset: reel.composition)
        generator.videoComposition = reel.videoComposition
        generator.maximumSize = CGSize(width: 200, height: 200)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for segment in reel.segments {
            guard let number = segment.shotNumber else { continue }
            let time = CMTime(seconds: segment.start + segment.duration * 0.8, preferredTimescale: 600)
            if let (image, _) = try? await generator.image(at: time) {
                thumbnails[number] = UIImage(cgImage: image)
            }
        }
    }

    private func saveHighlight() async {
        guard let reel else { return }
        saveState = .saving
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            saveState = .failed
            photosDenied = true
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Archerry Highlights \(session.id.uuidString.prefix(8)).mp4")
        do {
            try await reel.export(to: url)
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil)
            }
            saveState = .saved
        } catch {
            saveState = .failed
        }
        try? FileManager.default.removeItem(at: url)
    }

    private func saveFullVideo() async {
        fullSaveState = .saving
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            fullSaveState = .failed
            photosDenied = true
            return
        }
        do {
            let url = session.videoURL
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil)
            }
            fullSaveState = .saved
        } catch {
            fullSaveState = .failed
        }
    }
}
