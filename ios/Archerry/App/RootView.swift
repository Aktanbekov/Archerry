import SwiftUI

struct RootView: View {
    @Environment(AuthService.self) private var auth
    @Environment(ProfileSessionStore.self) private var sessionStore
    @State private var authMode: AuthMode?
    /// Everything works on the phone without an account, so Welcome shows
    /// once and the app opens signed in or not.
    @AppStorage("hasOnboarded") private var hasOnboarded = false

    var body: some View {
        ZStack {
            if !auth.isReady {
                Palette.background.ignoresSafeArea()
                ProgressView()
                    .tint(Palette.accent)
            } else if hasOnboarded || auth.isAuthenticated {
                MainTabView()
                    .transition(.opacity)
            } else {
                WelcomeView(
                    onGetStarted: { hasOnboarded = true },
                    onSignIn: { authMode = .signIn }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: hasOnboarded || auth.isAuthenticated)
        .onChange(of: auth.user?.id, initial: true) { _, id in
            sessionStore.setUser(id)
            if id != nil { hasOnboarded = true }
        }
        .fullScreenCover(item: $authMode) { mode in
            AuthView(mode: mode)
        }
    }
}

#Preview {
    RootView()
        .environment(ShotStore())
        .environment(ProfileSessionStore())
        .environment(AuthService())
}
