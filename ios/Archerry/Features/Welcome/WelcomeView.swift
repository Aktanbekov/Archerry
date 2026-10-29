import SwiftUI

/// A short introduction for people who are not signed in yet.
struct WelcomeView: View {
    var onGetStarted: () -> Void
    var onSignIn: () -> Void

    @State private var page = 0
    private let lastPage = 4

    var body: some View {
        TabView(selection: $page) {
            onboardingPage(
                title: "See every shot.",
                subtitle: "Record your archery practice and revisit the moments that matter.",
                artwork: welcomeArtwork
            )
            .tag(0)

            onboardingPage(
                title: "How it works",
                subtitle: "Archerry uses your video's audio to find likely shots and make short replays.",
                artwork: howItWorksArtwork
            )
            .tag(1)

            onboardingPage(
                title: "Keep every session",
                subtitle: "Record a practice or choose a video, then find it again on your profile.",
                artwork: sessionsArtwork
            )
            .tag(2)

            onboardingPage(
                title: "Replay your shots",
                subtitle: "Archerry follows each arrow in your video so you can jump to the highlights.",
                artwork: highlightsArtwork
            )
            .tag(3)

            onboardingPage(
                title: "Build your rhythm",
                subtitle: "See your sessions and weekly activity together as you practice.",
                artwork: activityArtwork
            )
            .tag(4)

            // Swiping beyond the last dot opens the existing authentication screen.
            onboardingPage(
                title: "Build your rhythm",
                subtitle: "See your sessions and weekly activity together as you practice.",
                artwork: activityArtwork
            )
            .tag(5)
            .accessibilityHidden(true)
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .background(Palette.background.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .onChange(of: page) { _, newPage in
            if newPage > lastPage {
                page = lastPage
                onSignIn()
            }
        }
    }

    private func onboardingPage<Artwork: View>(
        title: String,
        subtitle: String,
        artwork: Artwork
    ) -> some View {
        GeometryReader { geometry in
            let artworkHeight = min(460, max(250, geometry.size.height * 0.61))

            VStack(spacing: 0) {
                artwork
                    .frame(maxWidth: .infinity)
                    .frame(height: artworkHeight)

                Spacer(minLength: 16)

                VStack(spacing: 12) {
                    Text(title)
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .foregroundStyle(Palette.textPrimary)
                        .minimumScaleFactor(0.8)
                        .lineLimit(2)

                    Text(subtitle)
                        .font(.system(size: 16))
                        .foregroundStyle(Palette.textSecondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)

                Spacer(minLength: 18)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }

    private var footer: some View {
        VStack(spacing: 15) {
            HStack(spacing: 9) {
                ForEach(0...lastPage, id: \.self) { index in
                    Capsule()
                        .fill(index == min(page, lastPage) ? Palette.accent : Palette.stroke)
                        .frame(width: index == min(page, lastPage) ? 22 : 7, height: 7)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Page \(min(page, lastPage) + 1) of \(lastPage + 1)")

            Text(page == lastPage ? "SWIPE LEFT TO SIGN IN" : "SWIPE LEFT TO CONTINUE")
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.2)
                .foregroundStyle(Palette.textTertiary)

            Button {
                if page == lastPage {
                    onSignIn()
                } else {
                    withAnimation(.easeInOut(duration: 0.28)) { page += 1 }
                }
            } label: {
                HStack(spacing: 9) {
                    Text(page == lastPage ? "Sign In or Create Account" : "Continue")
                    Image(systemName: "arrow.right")
                }
                .font(.system(size: 17, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .foregroundStyle(Palette.onAccent)
                .background(Palette.accent, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            }
            .buttonStyle(.plain)

            Button(page == lastPage ? "Create account" : "Already have an account? Sign in") {
                if page == lastPage {
                    onGetStarted()
                } else {
                    onSignIn()
                }
            }
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Palette.accent)
            .frame(minHeight: 24)
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        .background(Palette.background)
    }

    private var welcomeArtwork: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 32, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(hex: 0x88CF25), Color(hex: 0x159A61)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            Circle()
                .stroke(.white.opacity(0.15), lineWidth: 1)
                .frame(width: 310, height: 310)
                .offset(x: 128, y: 126)

            Circle()
                .stroke(.white.opacity(0.15), lineWidth: 1)
                .frame(width: 390, height: 390)
                .offset(x: 128, y: 126)

            VStack(spacing: 0) {
                Text("WELCOME TO")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .tracking(2.5)
                    .foregroundStyle(.white.opacity(0.88))
                    .padding(.top, 38)

                Text("Archerry")
                    .font(.system(size: 42, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.top, 6)

                Spacer()

                TargetFaceView(hit: CGPoint(x: 0.12, y: -0.10), showsCrosshair: false)
                    .frame(width: 222, height: 222)
                    .shadow(color: .black.opacity(0.22), radius: 24, y: 12)
                    .accessibilityHidden(true)

                Spacer()
            }
        }
        .clipped()
        .padding(.horizontal, 18)
        .padding(.top, 12)
    }

    private var howItWorksArtwork: some View {
        VStack(alignment: .leading, spacing: 19) {
            Text("VIDEO  →  SHOTS  →  REPLAY")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .tracking(1.5)
                .foregroundStyle(Palette.accent)

            WelcomeStep(
                symbol: "video.fill",
                title: "Record or choose a video",
                detail: "Use the camera or pick a clip with sound from Photos."
            )
            WelcomeStep(
                symbol: "waveform",
                title: "Find likely shots",
                detail: "Shots are heard live while recording, or found from the video's audio afterward."
            )
            WelcomeStep(
                symbol: "play.rectangle.fill",
                title: "Replay the moments",
                detail: "Watch a short looping clip around each detected shot."
            )

            Label("Arrow positions and scores aren't measured yet.", systemImage: "info.circle")
                .font(.system(size: 12))
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28).strokeBorder(Palette.stroke))
        .padding(.horizontal, 24)
        .frame(maxHeight: .infinity)
    }

    private var sessionsArtwork: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("My Sessions", systemImage: "square.stack.fill")
                    .font(.system(size: 19, weight: .bold, design: .rounded))
                Spacer()
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 25))
            }
            .foregroundStyle(.white)
            .padding(22)
            .frame(maxWidth: .infinity)
            .background(
                LinearGradient(
                    colors: [Palette.accent, Palette.accentDim],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )

            VStack(spacing: 0) {
                WelcomeSessionRow(symbol: "video.fill", title: "Recorded practice", detail: "Ready for highlights")
                Divider().padding(.leading, 62)
                WelcomeSessionRow(symbol: "photo.on.rectangle.angled", title: "Selected video", detail: "Saved to your sessions")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)

            Text("A place for every practice")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 22)
        }
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28).strokeBorder(Palette.stroke))
        .shadow(color: .black.opacity(0.07), radius: 24, y: 12)
        .padding(.horizontal, 24)
        .frame(maxHeight: .infinity)
    }

    private var highlightsArtwork: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 25, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Palette.sceneTop, Palette.sceneBottom],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                TargetFaceView(hit: CGPoint(x: -0.16, y: 0.14), showsCrosshair: false)
                    .frame(width: 174, height: 174)
                    .shadow(color: .black.opacity(0.15), radius: 16, y: 8)

                Image(systemName: "play.fill")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Palette.textPrimary)
                    .frame(width: 58, height: 58)
                    .background(.regularMaterial, in: Circle())
                    .offset(y: 1)
            }
            .frame(height: 255)
            .accessibilityLabel("Illustration of a shot highlight")

            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .foregroundStyle(Palette.accent)
                Capsule().fill(Palette.stroke).frame(height: 5)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Palette.accent).frame(width: 108, height: 5)
                    }
                Text("Shot 01")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary)
            }
            .padding(18)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .padding(.horizontal, 24)
        .frame(maxHeight: .infinity)
    }

    private var activityArtwork: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Weekly activity")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(Palette.textPrimary)
                    Text("Sample preview")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.textSecondary)
                }
                Spacer()
                Image(systemName: "chart.bar.fill")
                    .font(.system(size: 21))
                    .foregroundStyle(Palette.accent)
            }

            HStack(alignment: .bottom, spacing: 10) {
                ForEach(Array([0.35, 0.64, 0.48, 0.87, 0.57, 1.0].enumerated()), id: \.offset) { index, value in
                    VStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(index == 5 ? Palette.accent : Palette.accent.opacity(0.35))
                            .frame(height: 150 * value)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                        Text("\(index + 1)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Palette.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 185)

            HStack(spacing: 9) {
                Image(systemName: "flame.fill")
                    .foregroundStyle(Palette.accent)
                Text("Keep showing up. Every session counts.")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.textSecondary)
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28).strokeBorder(Palette.stroke))
        .shadow(color: .black.opacity(0.07), radius: 24, y: 12)
        .padding(.horizontal, 24)
        .frame(maxHeight: .infinity)
    }
}

private struct WelcomeStep: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 15) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Palette.accent)
                .frame(width: 44, height: 44)
                .background(Palette.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct WelcomeSessionRow: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Palette.accent)
                .frame(width: 46, height: 46)
                .background(Palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.textSecondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.textTertiary)
        }
        .padding(.vertical, 13)
    }
}

#Preview {
    WelcomeView(onGetStarted: {}, onSignIn: {})
}
