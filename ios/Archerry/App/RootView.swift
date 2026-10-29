import SwiftUI

struct RootView: View {
    @Environment(AuthService.self) private var auth
    @Environment(ProfileSessionStore.self) private var sessionStore
    @State private var authMode: AuthMode?

    var body: some View {
        ZStack {
            if !auth.isReady {
                Palette.background.ignoresSafeArea()
                ProgressView()
                    .tint(Palette.accent)
            } else if auth.isAuthenticated {
                MainTabView()
                    .transition(.opacity)
            } else {
                WelcomeView(
                    onGetStarted: { authMode = .createAccount },
                    onSignIn: { authMode = .signIn }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: auth.isAuthenticated)
        .onChange(of: auth.user?.id, initial: true) { _, id in
            sessionStore.setUser(id)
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
