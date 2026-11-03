import SwiftUI

enum AppTab: Hashable {
    case home, history, record, insights, profile
}

/// The system tab bar with the app's four places and Record in the middle.
/// Record is not a place: choosing it opens the recorder over the current
/// tab, which stays selected.
struct MainTabView: View {
    @State private var selection: AppTab = .home
    @State private var isRecording = false

    var body: some View {
        TabView(selection: $selection) {
            HomeView(selection: $selection)
                .tabItem { Label("Home", systemImage: "house") }
                .tag(AppTab.home)

            MyShotsView()
                .tabItem { Label("My Shots", systemImage: "target") }
                .tag(AppTab.history)

            Color.clear
                .tabItem { Label("Record", systemImage: "record.circle") }
                .tag(AppTab.record)

            InsightsView()
                .tabItem { Label("Insights", systemImage: "chart.bar") }
                .tag(AppTab.insights)

            ProfileView()
                .tabItem { Label("Profile", systemImage: "person.crop.circle") }
                .tag(AppTab.profile)
        }
        .tint(Palette.accent)
        // The system tab bar selects Record before asking, so the previous
        // tab is put back here rather than refused in the binding.
        .onChange(of: selection) { previous, tab in
            if tab == .record {
                selection = previous
                isRecording = true
            }
        }
        .fullScreenCover(isPresented: $isRecording) {
            RecordSessionView { isRecording = false }
        }
    }
}

#Preview {
    MainTabView()
        .environment(ProfileSessionStore())
        .environment(AuthService())
}
