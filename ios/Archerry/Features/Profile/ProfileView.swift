import ArrowEngine
import AVKit
import Photos
import SwiftUI

struct ProfileView: View {
    @Environment(ShotStore.self) private var store
    @Environment(ProfileSessionStore.self) private var sessionStore
    @Environment(AuthService.self) private var auth
    @AppStorage("bowStyle") private var bowStyle = BowStyle.recurve.rawValue
    @State private var friendCount = 0
    @State private var storedName: String?
    @State private var selectedSession: ProfileSession?
    @State private var markingSession: ProfileSession?
    @State private var isDeletingAccount = false
    @State private var authMode: AuthMode?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Metrics.cardSpacing) {
                    HStack {
                        Text("Profile")
                            .font(.screenTitle)
                            .foregroundStyle(Palette.textPrimary)
                        Spacer()
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 6)

                    identityCard

                    HStack(spacing: Metrics.cardSpacing) {
                        StatTile(label: "Friends", value: "\(friendCount)")
                        StatTile(label: "Sessions", value: "\(sessionStore.sessions.count)")
                        StatTile(label: "Shots", value: "\(store.shots.count)")
                    }

                    WeeklyActivityCard(sessions: sessionStore.sessions)

                    VStack(alignment: .leading, spacing: 12) {
                        Text("My Sessions")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(Palette.textPrimary)

                        if sessionStore.sessions.isEmpty {
                            EmptyStateView(
                                icon: "video.badge.plus",
                                title: "No sessions yet",
                                message: "Record a session or select a video to see it here."
                            )
                            .padding(16)
                            .card()
                        } else {
                            LazyVStack(spacing: 12) {
                                ForEach(sessionStore.sessions) { session in
                                    ProfileSessionRow(
                                        session: session,
                                        recordingURL: sessionStore.recordingURL(for: session),
                                        onOpen: { selectedSession = session },
                                        onMarkTarget: { markingSession = session }
                                    )
                                }
                            }
                        }
                    }

                    HStack(spacing: Metrics.cardSpacing) {
                        StatTile(
                            label: "Best Group",
                            value: bestGroup.map { Format.distance($0) } ?? "—"
                        )
                        StatTile(
                            label: "Hit Rate",
                            value: store.shots.isEmpty ? "—" : Format.percent(store.hitRate(in: .all))
                        )
                    }

                    SectionCard(title: "Equipment") {
                        HStack {
                            Text("Bow style")
                                .font(.system(size: 15))
                                .foregroundStyle(Palette.textSecondary)
                            Spacer()
                            Picker("Bow style", selection: $bowStyle) {
                                ForEach(BowStyle.allCases) { style in
                                    Text(style.rawValue).tag(style.rawValue)
                                }
                            }
                            .pickerStyle(.menu)
                            .tint(Palette.accent)
                        }
                    }

                    SectionCard(title: "Account") {
                        if !auth.isAuthenticated {
                            Button {
                                authMode = .signIn
                            } label: {
                                Label("Sign In or Create Account", systemImage: "person.crop.circle")
                                    .font(.system(size: 15, weight: .semibold))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        } else {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(spacing: 12) {
                                Image(systemName: "checkmark.shield.fill")
                                    .font(.system(size: 20))
                                    .foregroundStyle(Palette.accent)
                                    .frame(width: 36, height: 36)
                                    .background(Palette.accent.opacity(0.12), in: Circle())

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(auth.user?.email ?? auth.user?.displayName ?? "Signed in")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(Palette.textPrimary)
                                        .lineLimit(1)
                                    Text("Signed in with \(auth.user?.providerName ?? "Firebase")")
                                        .font(.system(size: 13))
                                        .foregroundStyle(Palette.textSecondary)
                                }
                            }

                            Divider().overlay(Palette.stroke)

                            Button(role: .destructive) {
                                auth.signOut()
                            } label: {
                                Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                                    .font(.system(size: 15, weight: .semibold))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }

                            Divider().overlay(Palette.stroke)

                            Button(role: .destructive) {
                                isDeletingAccount = true
                            } label: {
                                Label("Delete Account", systemImage: "trash")
                                    .font(.system(size: 15, weight: .semibold))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .screenPadding()
                .padding(.bottom, 44)
            }
            .background(Palette.background)
            .scrollIndicators(.hidden)
            .toolbar(.hidden, for: .navigationBar)
        }
        .sheet(isPresented: $isDeletingAccount) {
            DeleteAccountView()
        }
        .fullScreenCover(item: $authMode) { mode in
            AuthView(mode: mode)
        }
        .sheet(item: $selectedSession) { session in
            if let shots = session.shots {
                SavedSessionHighlights(
                    session: session,
                    shots: shots,
                    recordingURL: sessionStore.recordingURL(for: session)
                )
            } else {
                ProfileSessionPlayer(
                    session: session,
                    recordingURL: sessionStore.recordingURL(for: session)
                )
            }
        }
        .sheet(item: $markingSession) { session in
            if let shots = session.shots {
                TargetMarkView(
                    session: session,
                    shots: shots,
                    recordingURL: sessionStore.recordingURL(for: session)
                ) { mark in
                    sessionStore.setTarget(mark, for: session.id)
                }
            }
        }
        .task(id: auth.user?.id) {
            guard let id = auth.user?.id else {
                friendCount = 0
                storedName = nil
                return
            }
            friendCount = 0
            storedName = nil
            if let profile = try? await UserProfileStore.profile(for: id),
               auth.user?.id == id {
                friendCount = profile.friendCount
                storedName = profile.name
            }
        }
    }

    private var identityCard: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(Palette.surfaceElevated)
                    .frame(width: 62, height: 62)
                Text(initials)
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .foregroundStyle(Palette.accent)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(accountName)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)
                Text(bowStyle)
                    .font(.system(size: 14))
                    .foregroundStyle(Palette.textSecondary)
            }
            Spacer()
        }
        .padding(16)
        .card()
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

    private var bestGroup: Double? {
        store.shots.map(\.distanceFromCenter).min()
    }
}

private struct WeeklyActivityCard: View {
    let sessions: [ProfileSession]

    private var calendar: Calendar { .current }
    private var today: Date { calendar.startOfDay(for: Date()) }
    private var currentWeek: Date {
        calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
    }
    private var firstWeek: Date {
        calendar.date(byAdding: .weekOfYear, value: -11, to: currentWeek) ?? currentWeek
    }
    private var counts: [Date: Int] {
        Dictionary(grouping: sessions, by: { calendar.startOfDay(for: $0.date) })
            .mapValues(\.count)
    }
    private var thisMonthCount: Int {
        guard let month = calendar.dateInterval(of: .month, for: today) else { return 0 }
        return sessions.filter { month.contains($0.date) }.count
    }

    var body: some View {
        SectionCard(title: "Activity") {
            HStack(spacing: 14) {
                Image(systemName: "flame.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Palette.accent)
                    .frame(width: 50, height: 50)
                    .background(Palette.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("\(streak)")
                            .font(.system(size: 32, weight: .bold, design: .rounded))
                        Text("week streak")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .foregroundStyle(Palette.textPrimary)

                    Text(streak == 0 ? "Your next session starts a streak" : "Keep training each week")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.textSecondary)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                LinearGradient(
                    colors: [Palette.accent.opacity(0.15), Palette.accent.opacity(0.04)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )

            HStack(alignment: .firstTextBaseline) {
                Text(today.formatted(.dateTime.month(.wide).year()))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)
                Spacer()
                Text("\(thisMonthCount) this month")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.textSecondary)
            }

            VStack(spacing: 7) {
                HStack(spacing: 4) {
                    Color.clear.frame(width: 14, height: 14)
                    ForEach(0..<12) { week in
                        Color.clear
                            .frame(width: 14, height: 14)
                            .overlay(alignment: .leading) {
                                if let month = monthLabel(for: week) {
                                    Text(month)
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(Palette.textTertiary)
                                        .fixedSize()
                                }
                            }
                    }
                }

                HStack(alignment: .top, spacing: 4) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(0..<7) { day in
                            Text(dayLabel(day))
                                .font(.system(size: 9))
                                .foregroundStyle(Palette.textTertiary)
                                .frame(width: 14, height: 14, alignment: .leading)
                        }
                    }

                    ForEach(0..<12) { week in
                        VStack(spacing: 4) {
                            ForEach(0..<7) { day in
                                let date = calendar.date(
                                    byAdding: .day, value: week * 7 + day, to: firstWeek
                                ) ?? today
                                let count = counts[date] ?? 0
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(color(for: count, isFuture: date > today))
                                    .frame(width: 14, height: 14)
                                    .accessibilityLabel(
                                        "\(date.formatted(date: .abbreviated, time: .omitted)): \(count) sessions"
                                    )
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)

            HStack(spacing: 5) {
                Text("Last 12 weeks")
                Spacer()
                Text("Less")
                ForEach(0..<4) { level in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(color(for: level, isFuture: false))
                        .frame(width: 11, height: 11)
                }
                Text("More")
            }
            .font(.system(size: 11))
            .foregroundStyle(Palette.textTertiary)
        }
    }

    private func monthLabel(for index: Int) -> String? {
        let week = calendar.date(byAdding: .weekOfYear, value: index, to: firstWeek) ?? firstWeek
        let midpoint = calendar.date(byAdding: .day, value: 3, to: week) ?? week
        if index > 0 {
            let previous = calendar.date(byAdding: .weekOfYear, value: -1, to: midpoint) ?? midpoint
            if calendar.isDate(midpoint, equalTo: previous, toGranularity: .month) {
                return nil
            }
        }
        return midpoint.formatted(.dateTime.month(.abbreviated))
    }

    private var streak: Int {
        var week = currentWeek
        if !hasSession(in: week) {
            week = calendar.date(byAdding: .weekOfYear, value: -1, to: week) ?? week
        }
        var count = 0
        while hasSession(in: week) {
            count += 1
            guard let previous = calendar.date(byAdding: .weekOfYear, value: -1, to: week)
            else { break }
            week = previous
        }
        return count
    }

    private func hasSession(in week: Date) -> Bool {
        guard let end = calendar.date(byAdding: .weekOfYear, value: 1, to: week)
        else { return false }
        return sessions.contains { $0.date >= week && $0.date < end }
    }

    private func dayLabel(_ index: Int) -> String {
        guard index == 1 || index == 3 || index == 5 else { return "" }
        let symbolIndex = (calendar.firstWeekday - 1 + index) % 7
        return String(calendar.veryShortStandaloneWeekdaySymbols[symbolIndex].prefix(1))
    }

    private func color(for count: Int, isFuture: Bool) -> Color {
        if isFuture { return Palette.surfaceElevated.opacity(0.35) }
        switch count {
        case 0: return Palette.surfaceElevated
        case 1: return Palette.accent.opacity(0.4)
        case 2: return Palette.accent.opacity(0.7)
        default: return Palette.accent
        }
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
        .environment(ShotStore())
        .environment(ProfileSessionStore())
        .environment(AuthService())
}
