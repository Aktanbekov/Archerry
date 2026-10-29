import ArrowEngine
import AVFoundation
import Photos
import SwiftUI

/// Runs the arrow tracker over a whole video — one picked from the library,
/// or a recording whose live tracking could not keep up — then shows the
/// highlights, or says plainly that no arrow was seen.
struct AnalyzingView: View {
    enum Source {
        case library(VideoItem)
        /// Re-analyse a recording's file, keeping its date.
        case recording(url: URL, date: Date)
    }

    let source: Source
    var onDone: () -> Void
    /// For recordings: called with the analysed session instead of showing
    /// the highlights here.
    var onAnalysed: ((RecordedSession) -> Void)?

    @Environment(ProfileSessionStore.self) private var sessionStore
    @State private var phase: Phase = .loading(0)
    @State private var thumbnail: UIImage?
    @State private var debugNote: String?
    @State private var debugReport: String?

    private enum Phase {
        case loading(Double)
        case tracking(Double)
        case failed(LibraryVideo.Failure)
        case finished(RecordedSession)
    }

    init(video: VideoItem, onDone: @escaping () -> Void) {
        source = .library(video)
        self.onDone = onDone
    }

    init(recording url: URL, date: Date, onDone: @escaping () -> Void,
         onAnalysed: @escaping (RecordedSession) -> Void) {
        source = .recording(url: url, date: date)
        self.onDone = onDone
        self.onAnalysed = onAnalysed
    }

    var body: some View {
        Group {
            if case .finished(let session) = phase, onAnalysed == nil {
                HighlightsView(session: session, debugNote: debugNote, debugReport: debugReport, onDone: onDone)
            } else {
                NavigationStack {
                    content
                        .background(Palette.background)
                        .navigationTitle("Finding Arrows")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(action: onDone) {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(Palette.textPrimary)
                                }
                                .accessibilityLabel("Cancel")
                            }
                        }
                }
            }
        }
        // Tracking a long clip takes a while; the screen must not lock on it.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .task { await analyse() }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .failed(let failure):
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 38, weight: .light))
                    .foregroundStyle(Palette.textSecondary)
                Text(failure.errorDescription ?? "")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)
                Text(failure.recoverySuggestion ?? "")
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.textSecondary)
                    .multilineTextAlignment(.center)
                Spacer()
                SecondaryButton(title: "Close", action: onDone)
            }
            .screenPadding()
            .padding(.bottom, 24)
        default:
            VStack(spacing: 0) {
                poster
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .screenPadding()
                    .padding(.top, 8)

                VStack(spacing: 14) {
                    ThinProgressBar(value: progress, height: 6)
                    VStack(spacing: 4) {
                        Text(status)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Palette.textPrimary)
                        Text("Archerry follows each arrow through the air, frame by frame, to where it lands.")
                            .font(.system(size: 13))
                            .foregroundStyle(Palette.textTertiary)
                            .multilineTextAlignment(.center)
                    }
                }
                .screenPadding()
                .padding(.top, 22)
                .padding(.bottom, 32)
            }
        }
    }

    private var poster: some View {
        Group {
            if let image = thumbnail {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Palette.surfaceElevated)
                    .overlay(
                        Image(systemName: "film")
                            .font(.system(size: 34, weight: .light))
                            .foregroundStyle(Palette.textTertiary)
                    )
            }
        }
    }

    private var progress: Double {
        switch phase {
        case .loading(let value): return value * 0.1
        case .tracking(let value): return 0.1 + value * 0.9
        default: return 1
        }
    }

    private var status: String {
        switch phase {
        case .loading(let value) where value > 0: return "Downloading from iCloud…"
        case .loading: return "Opening video…"
        case .tracking(let value): return "Tracking arrows… \(Int(value * 100))%"
        default: return "Tracking arrows…"
        }
    }

    private func analyse() async {
        do {
            let asset: AVURLAsset
            let date: Date
            let origin: RecordedSession.Origin
            switch source {
            case .library(let video):
                thumbnail = video.thumbnail
                guard let identifier = video.assetIdentifier else { throw LibraryVideo.Failure.notInLibrary }
                asset = try await LibraryVideo.loadAsset(identifier: identifier) { value in
                    Task { @MainActor in
                        if case .loading = phase { phase = .loading(value) }
                    }
                }
                date = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
                    .firstObject?.creationDate ?? Date()
                origin = .library
            case .recording(let url, let recorded):
                asset = AVURLAsset(url: url)
                date = recorded
                origin = .recorded
                thumbnail = await Self.poster(of: asset)
            }
            phase = .tracking(0)
            #if DEBUG
            let started = Date()
            #endif
            // Decoding and tracking every frame is real work: keep it off the
            // main thread, and stop it if the screen is closed.
            let sound = ShotSoundDetector.Configuration.sensitivity(AppSettings.shared.detectionSensitivity)
            let tracking = Task.detached(priority: .userInitiated) {
                try await ArrowAnalysis.analyse(asset: asset, sound: sound) { value in
                    Task { @MainActor in
                        if case .tracking = phase { phase = .tracking(value) }
                    }
                }
            }
            let result = try await withTaskCancellationHandler {
                try await tracking.value
            } onCancel: {
                tracking.cancel()
            }
            #if DEBUG
            let stats = result.stats
            debugNote = String(
                format: "%d frames at %.0f fps in %.1f s · per frame: prepare %.1f ms (in parallel), motion %.1f, tracking %.1f · slowest tracking %.0f ms · %d sounds, %d unheard weak dropped",
                stats.frames, result.fps, Date().timeIntervalSince(started),
                stats.perFrame(stats.prepareMilliseconds), stats.perFrame(stats.motionMilliseconds),
                stats.perFrame(stats.trackMilliseconds), stats.slowestTrackMilliseconds,
                result.sounds.count, result.unheard
            )
            if let first = result.candidateStats {
                debugNote? += String(
                    format: " · trajectory finder: %d flights; first pass motion %.1f, candidates %.1f ms per frame",
                    result.flights, first.perFrame(first.motionMilliseconds),
                    first.perFrame(first.candidatesMilliseconds)
                )
            }
            debugReport = result.report
            print("ArrowAnalysis: \(debugNote ?? "")")
            #endif
            let session = RecordedSession(
                date: date,
                origin: origin,
                videoURL: asset.url,
                duration: result.info.duration,
                shots: result.shots
            )
            if case .library(let video) = source, let identifier = video.assetIdentifier {
                sessionStore.setShots(result.shots, forAsset: identifier)
            }
            if let onAnalysed {
                onAnalysed(session)
            } else {
                phase = .finished(session)
            }
        } catch is CancellationError {
            return
        } catch let failure as LibraryVideo.Failure {
            phase = .failed(failure)
        } catch ArrowAnalysis.Failure.noVideo {
            phase = .failed(.noVideo)
        } catch {
            phase = .failed(.unreadable)
        }
    }

    private static func poster(of asset: AVAsset) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 800, height: 800)
        guard let (image, _) = try? await generator.image(at: .zero) else { return nil }
        return UIImage(cgImage: image)
    }
}
