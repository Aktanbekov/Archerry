import ArrowEngine
import AVKit
import Photos
import SwiftUI

/// Account, equipment and app settings, as a system grouped list. Sessions
/// live in My Shots.
struct ProfileView: View {
    @Environment(AuthService.self) private var auth
    @AppStorage("bowStyle") private var bowStyle = BowStyle.recurve.rawValue
    @State private var storedName: String?
    @State private var isConfirmingSignOut = false
    @State private var isDeletingAccount = false
    @State private var authMode: AuthMode?

    var body: some View {
        NavigationStack {
            List {
                accountSection

                Section("Equipment") {
                    Picker("Bow Style", selection: $bowStyle) {
                        ForEach(BowStyle.allCases) { style in
                            Text(style.rawValue).tag(style.rawValue)
                        }
                    }
                }

                Section {
                    NavigationLink("Settings") { SettingsView() }
                }

                Section("About") {
                    Link(destination: LegalLinks.privacyPolicy) {
                        HStack {
                            Text("Privacy Policy")
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                    }
                    LabeledContent("Version", value: Self.appVersion)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Profile")
        }
        .confirmationDialog(
            "Sign out of Archerry?",
            isPresented: $isConfirmingSignOut,
            titleVisibility: .visible
        ) {
            Button("Sign Out", role: .destructive) { auth.signOut() }
        } message: {
            Text("Sessions saved with this account stay on this phone and come back when you sign in again.")
        }
        .sheet(isPresented: $isDeletingAccount) {
            DeleteAccountView()
        }
        .sheet(item: $authMode) { mode in
            AuthView(mode: mode)
        }
        .task(id: auth.user?.id) {
            storedName = nil
            guard let id = auth.user?.id else { return }
            if let profile = try? await UserProfileStore.profile(for: id),
               auth.user?.id == id {
                storedName = profile.name
            }
        }
    }

    @ViewBuilder
    private var accountSection: some View {
        if let user = auth.user {
            Section("Account") {
                HStack(spacing: 12) {
                    Monogram(initials: initials)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(accountName)
                            .font(.headline)
                        if let email = user.email, email != accountName {
                            Text(email)
                                .font(.subheadline)
                                .foregroundStyle(Palette.textSecondary)
                        }
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)

                LabeledContent("Signed In With", value: user.providerName)

                Button("Sign Out") { isConfirmingSignOut = true }

                Button("Delete Account", role: .destructive) { isDeletingAccount = true }
            }
        } else {
            Section {
                Button("Sign In or Create Account") { authMode = .signIn }
            } header: {
                Text("Account")
            } footer: {
                Text("Archerry works without an account. Your sessions stay on this phone either way.")
            }
        }
    }

    private var initials: String {
        let parts = accountName.split(separator: " ").prefix(2)
        let letters = parts.compactMap { $0.first.map(String.init) }
        return letters.isEmpty ? "?" : letters.joined().uppercased()
    }

    private var accountName: String {
        for name in [auth.user?.displayName, storedName] {
            if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return name
            }
        }
        return auth.user?.email ?? "Signed in"
    }

    static var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}

/// The account's initials in a circle, as Contacts shows a person.
private struct Monogram: View {
    let initials: String
    @ScaledMetric(relativeTo: .headline) private var size: CGFloat = 44

    var body: some View {
        Text(initials)
            .font(.headline)
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color(uiColor: .systemGray), in: Circle())
            .accessibilityHidden(true)
    }
}

/// A session in the list: its video, which opens the highlights, and once
/// the target is marked, how the arrows grouped.
private struct ProfileSessionRow: View {
    let session: ProfileSession
    let recordingURL: URL?
    var onOpen: () -> Void
    var onMarkTarget: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: session.kind == .recorded ? "video.fill" : "square.and.arrow.up.fill")
                            .foregroundStyle(Palette.accent)
                        Text(session.kind == .recorded ? "Recorded session" : "Uploaded video")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Palette.textPrimary)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.textTertiary)
                    }

                    Text("\(session.kind == .recorded ? "Recorded" : "Added") \(session.date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.textSecondary)

                    ProfileSessionThumbnail(session: session, recordingURL: recordingURL)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(session.kind == .recorded ? "Recorded session" : "Uploaded video"), \(session.date.formatted(date: .abbreviated, time: .shortened)), \(durationText)")
            .accessibilityAddTraits(.isButton)

            if let shots = session.shots {
                Divider().overlay(Palette.stroke)
                groupFooter(shots)
            }
        }
        .padding(14)
        .card()
    }

    @ViewBuilder
    private func groupFooter(_ shots: [TrackedShot]) -> some View {
        if shots.isEmpty {
            Text("No arrows seen")
                .font(.system(size: 13))
                .foregroundStyle(Palette.textSecondary)
        } else if let target = session.target {
            let group = SessionGroup(shots: shots, mark: target)
            Button(action: onMarkTarget) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(arrowsLine(group, of: shots))
                            .font(.statLabel)
                            .foregroundStyle(Palette.textSecondary)
                        Spacer()
                        Label("Target", systemImage: "scope")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.accent)
                    }
                    SessionStatsStrip(group: group)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(arrowsLine(group, of: shots)), \(SessionStatsStrip.spoken(group))")
            .accessibilityHint("Opens the target mark")
            .accessibilityAddTraits(.isButton)
        } else {
            Button(action: onMarkTarget) {
                HStack(spacing: 12) {
                    Image(systemName: "scope")
                        .font(.system(size: 20))
                        .foregroundStyle(Palette.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(shots.count) \(shots.count == 1 ? "arrow" : "arrows") · Mark the target")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Palette.textPrimary)
                        Text("See group size, sight correction and misses")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.textSecondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.textTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
        }
    }

    private func arrowsLine(_ group: SessionGroup, of shots: [TrackedShot]) -> String {
        let counted = group.arrows.count
        let line = "\(counted) \(counted == 1 ? "arrow" : "arrows")"
        let leftOut = shots.count - counted
        return leftOut > 0 ? "\(line) · \(leftOut) left out" : line
    }

    private var durationText: String {
        let seconds = max(0, Int(session.duration.rounded()))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

private struct ProfileSessionThumbnail: View {
    let session: ProfileSession
    let recordingURL: URL?

    @State private var thumbnail: UIImage?

    var body: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                } else {
                    Palette.surfaceElevated
                        .overlay {
                            Image(systemName: "video.fill")
                                .font(.system(size: 28))
                                .foregroundStyle(Palette.textTertiary)
                        }
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                Image(systemName: "play.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 54, height: 54)
                    .background(.black.opacity(0.55), in: Circle())
            }
            .overlay(alignment: .bottomTrailing) {
                Text(durationText)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.7), in: Capsule())
                    .padding(9)
            }
            .task(id: session.id) { await loadThumbnail() }
    }

    private var durationText: String {
        let seconds = max(0, Int(session.duration.rounded()))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func loadThumbnail() async {
        thumbnail = nil

        if let recordingURL {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: recordingURL))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 800, height: 450)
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
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: 800, height: 450),
            contentMode: .aspectFill,
            options: options
        ) { image, _ in
            guard let image else { return }
            Task { @MainActor in thumbnail = image }
        }
    }
}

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

/// A saved session that has been analysed reopens as its highlights.
private struct SavedSessionHighlights: View {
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
                    EmptyStateView(
                        icon: "video.slash",
                        title: "Video unavailable",
                        message: "The video was removed or photo access changed."
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Palette.background)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { dismiss() }
                        }
                    }
                }
            } else {
                ProgressView().tint(Palette.accent)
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

private struct ProfileSessionPlayer: View {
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
                        .frame(maxHeight: 360)
                } else if unavailable {
                    EmptyStateView(
                        icon: "video.slash",
                        title: "Video unavailable",
                        message: "The video was removed or photo access changed."
                    )
                } else {
                    ProgressView().tint(Palette.accent)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.background)
            .navigationTitle(session.kind == .recorded ? "Recorded session" : "Uploaded video")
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

enum BowStyle: String, CaseIterable, Identifiable {
    case recurve = "Recurve"
    case compound = "Compound"
    case barebow = "Barebow"
    case traditional = "Traditional"

    var id: String { rawValue }
}

#Preview {
    ProfileView()
        .environment(ProfileSessionStore())
        .environment(AuthService())
}
