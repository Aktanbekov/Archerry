import SwiftUI

enum AppTab: Hashable {
    case home, history, insights, profile
}

/// The system tab bar with the app's four places. Recording and analysing
/// start from Home.
struct MainTabView: View {
    @State private var selection: AppTab = .home

    var body: some View {
        TabView(selection: $selection) {
            HomeView(selection: $selection)
                .tabItem { Label("Home", systemImage: "house") }
                .tag(AppTab.home)

            MyShotsView()
                .tabItem { Label("My Shots", systemImage: "target") }
                .tag(AppTab.history)

            InsightsView()
                .tabItem { Label("Insights", systemImage: "chart.bar") }
                .tag(AppTab.insights)

            ProfileView()
                .tabItem { Label("Profile", systemImage: "person.crop.circle") }
                .tag(AppTab.profile)
        }
        .tint(Palette.accent)
    }
}

#Preview {
    MainTabView()
        .environment(ProfileSessionStore())
        .environment(AuthService())
}
