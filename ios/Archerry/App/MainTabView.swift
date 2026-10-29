import SwiftUI

enum AppTab: Hashable {
    case home, history, insights, profile
}

struct MainTabView: View {
    @Environment(ShotStore.self) private var store
    @State private var selection: AppTab = .home
    /// Bumped to make HomeView open the video picker.
    @State private var analyzeRequest = 0
    @State private var isChoosingCapture = false
    /// What was picked in the chooser, acted on once it has slid away.
    @State private var pendingChoice: CaptureChoice?
    @State private var isRecordingSession = false

    private enum CaptureChoice { case record, upload }

    init() {
        let appearance = UITabBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = Palette.uiBackground
        appearance.shadowColor = Palette.uiStroke
        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance

        let navAppearance = UINavigationBarAppearance()
        navAppearance.configureWithOpaqueBackground()
        navAppearance.backgroundColor = Palette.uiBackground
        navAppearance.shadowColor = .clear
        navAppearance.titleTextAttributes = [.foregroundColor: Palette.uiTextPrimary]
        navAppearance.largeTitleTextAttributes = [.foregroundColor: Palette.uiTextPrimary]
        UINavigationBar.appearance().standardAppearance = navAppearance
        UINavigationBar.appearance().scrollEdgeAppearance = navAppearance
        UINavigationBar.appearance().compactAppearance = navAppearance
    }

    var body: some View {
        TabView(selection: $selection) {
            HomeView(
                selection: $selection,
                analyzeRequest: $analyzeRequest,
                onNewAnalysis: { isChoosingCapture = true },
                onRecord: { isRecordingSession = true }
            )
                .toolbar(.hidden, for: .tabBar)
                .tag(AppTab.home)

            MyShotsView()
                .toolbar(.hidden, for: .tabBar)
                .tag(AppTab.history)

            InsightsView()
                .toolbar(.hidden, for: .tabBar)
                .tag(AppTab.insights)

            ProfileView()
                .toolbar(.hidden, for: .tabBar)
                .tag(AppTab.profile)
        }
        .tint(Palette.accent)
        .safeAreaInset(edge: .bottom) {
            ArcherryTabBar(selection: $selection) {
                // The centre button offers recording or uploading, whichever
                // tab you happen to be on.
                isChoosingCapture = true
            }
        }
        .sheet(isPresented: $isChoosingCapture, onDismiss: startPendingChoice) {
            CaptureChoiceSheet(
                onRecord: { choose(.record) },
                onUpload: { choose(.upload) }
            )
            .presentationDetents([.height(330)])
            .presentationDragIndicator(.visible)
            .presentationBackground(Palette.background)
        }
        .fullScreenCover(isPresented: $isRecordingSession) {
            RecordSessionView { isRecordingSession = false }
                .environment(store)
        }
    }

    private func choose(_ choice: CaptureChoice) {
        pendingChoice = choice
        isChoosingCapture = false
    }

    private func startPendingChoice() {
        guard let choice = pendingChoice else { return }
        pendingChoice = nil
        switch choice {
        case .record:
            isRecordingSession = true
        case .upload:
            selection = .home
            analyzeRequest += 1
        }
    }
}

#Preview {
    MainTabView()
        .environment(ShotStore())
        .environment(ProfileSessionStore())
        .environment(AuthService())
}
