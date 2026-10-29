import SwiftUI

enum HomeRoute: Hashable {
    case result(Shot)
    case settings
}

struct HomeView: View {
    @Binding var selection: AppTab
    @Binding var analyzeRequest: Int
    /// Offers recording or uploading, like the centre tab-bar button.
    var onNewAnalysis: () -> Void = {}
    /// Goes straight to recording a session.
    var onRecord: () -> Void = {}
    @Environment(ShotStore.self) private var store
    @Environment(ProfileSessionStore.self) private var sessionStore

    @State private var path: [HomeRoute] = []
    @State private var isPickingVideo = false
    @State private var pendingVideo: VideoItem?
    @State private var analysingVideo: VideoItem?
    @State private var uploadSaveError = false

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(spacing: Metrics.cardSpacing) {
                    header

                    ActionCard(
                        icon: "play.fill",
                        title: "Analyze Video",
                        subtitle: "Upload or record a video of your shot"
                    ) {
                        onNewAnalysis()
                    }

                    ActionCard(
                        icon: "camera.fill",
                        title: "Record Session",
                        subtitle: "Set up the camera and get a highlight of every arrow"
                    ) {
                        onRecord()
                    }

                    ActionCard(
                        icon: "chart.bar.fill",
                        title: "My Shots",
                        subtitle: "View your history and progress"
                    ) {
                        selection = .history
                    }

                    ActionCard(
                        icon: "gearshape.fill",
                        title: "Settings",
                        subtitle: "Adjust detection, units, etc."
                    ) {
                        path.append(.settings)
                    }

                    if let latest = store.shots.first {
                        RecentShotCard(shot: latest) {
                            path.append(.result(latest))
                        }
                        .padding(.top, 8)
                    }
                }
                .screenPadding()
                .padding(.bottom, 44)
            }
            .background(Palette.background)
            .scrollIndicators(.hidden)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: TrajectoryRoute.self) { route in
                TrajectoryView(shot: route.shot)
            }
            .navigationDestination(for: HomeRoute.self) { route in
                switch route {
                case .result(let shot):
                    ShotResultView(shot: shot)
                case .settings:
                    SettingsView()
                }
            }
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
        .onChange(of: analyzeRequest) { _, _ in
            // An upload was asked for from the centre tab-bar button.
            path.removeAll()
            isPickingVideo = true
        }
        .fullScreenCover(item: $analysingVideo) { video in
            AnalyzingView(video: video) { analysingVideo = nil }
        }
        .alert("Could not save video", isPresented: $uploadSaveError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The selected video could not be added to My Sessions.")
        }
    }

    private var header: some View {
        HStack {
            Text("Archerry")
                .font(.screenTitle)
                .foregroundStyle(Palette.textPrimary)
            Spacer()
            Button {
                path.append(.settings)
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: 40, height: 40)
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 4)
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

// MARK: - Cards

struct ActionCard: View {
    let icon: String
    let title: String
    let subtitle: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Palette.surfaceElevated)
                        .frame(width: 52, height: 52)
                    Image(systemName: icon)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Palette.textPrimary)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.cardTitle)
                        .foregroundStyle(Palette.textPrimary)
                    Text(subtitle)
                        .font(.cardSubtitle)
                        .foregroundStyle(Palette.textSecondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
        }
        .buttonStyle(PressableButtonStyle())
    }
}

struct RecentShotCard: View {
    let shot: Shot
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                TargetThumbnail(hit: shot.unitPoint, size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Last shot")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.textSecondary)
                    Text(Format.distance(shot.distanceFromCenter))
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Palette.textPrimary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.textTertiary)
            }
            .padding(14)
            .card()
        }
        .buttonStyle(PressableButtonStyle())
    }
}

#Preview {
    MainTabView()
        .environment(ShotStore())
        .environment(ProfileSessionStore())
        .environment(AuthService())
}
