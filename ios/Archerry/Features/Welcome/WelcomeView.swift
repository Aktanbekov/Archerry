import SwiftUI

/// Three short pages shown once, before the app opens. Signing in is
/// optional, so the last page gets started without an account.
struct WelcomeView: View {
    var onGetStarted: () -> Void
    var onSignIn: () -> Void

    @State private var page = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    private let lastPage = 2

    init(onGetStarted: @escaping () -> Void, onSignIn: @escaping () -> Void) {
        self.onGetStarted = onGetStarted
        self.onSignIn = onSignIn
        // The page dots are white by default, invisible on a light screen.
        UIPageControl.appearance().currentPageIndicatorTintColor = UIColor(Palette.accent)
        UIPageControl.appearance().pageIndicatorTintColor = .tertiaryLabel
    }

    var body: some View {
        TabView(selection: $page) {
            WelcomePage(
                title: "Welcome to Archerry",
                message: "Film your practice and see where every arrow went."
            ) {
                ArcherryLogo(size: artworkSize * 0.6)
            }
            .tag(0)

            WelcomePage(
                title: "Follows every arrow",
                message: "Put the phone on a tripod behind the shooting line. The camera follows each arrow in flight and marks where it lands."
            ) {
                Image(systemName: "figure.archery")
                    .resizable()
                    .scaledToFit()
                    .frame(width: artworkSize * 0.6, height: artworkSize * 0.6)
                    .foregroundStyle(Palette.accent)
            }
            .tag(1)

            WelcomePage(
                title: "Replays and group size",
                message: "Watch every shot again, slowed down. Mark the target to see your group size and which way to move your sight. It all runs on this phone, and your videos stay with you."
            ) {
                LandedTarget()
                    .frame(width: artworkSize, height: artworkSize)
            }
            .tag(2)
        }
        .tabViewStyle(.page(indexDisplayMode: .always))
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
    }

    private var artworkSize: CGFloat {
        typeSize.isAccessibilitySize ? 120 : 200
    }

    private var footer: some View {
        VStack(spacing: 8) {
            PrimaryButton(title: page == lastPage ? "Get Started" : "Continue") {
                if page == lastPage {
                    onGetStarted()
                } else {
                    withAnimation(.easeInOut(duration: 0.3)) { page += 1 }
                }
            }

            Button("Sign In", action: onSignIn)
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityHint("Signing in is optional")
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(Color(uiColor: .systemBackground))
    }
}

private struct WelcomePage<Artwork: View>: View {
    let title: String
    let message: String
    @ViewBuilder var artwork: Artwork

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 32) {
                    artwork
                        .accessibilityHidden(true)

                    VStack(spacing: 12) {
                        Text(title)
                            .font(.largeTitle.bold())
                            .foregroundStyle(Palette.textPrimary)
                            .accessibilityAddTraits(.isHeader)
                        Text(message)
                            .font(.body)
                            .foregroundStyle(Palette.textSecondary)
                    }
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 32)
                // Leave room for the page dots under the text.
                .padding(.bottom, 48)
                .frame(minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// A target face with arrows marked on it, drawn the way the app marks
/// landings in highlights.
private struct LandedTarget: View {
    private let landings: [CGPoint] = [
        CGPoint(x: 0.08, y: -0.12), CGPoint(x: -0.15, y: 0.05),
        CGPoint(x: 0.18, y: 0.10), CGPoint(x: -0.02, y: 0.22),
        CGPoint(x: 0.30, y: -0.28),
    ]

    var body: some View {
        GeometryReader { geometry in
            let radius = min(geometry.size.width, geometry.size.height) / 2
            ZStack {
                TargetFaceView(hit: nil, showsCrosshair: false, showsArrowShaft: false)
                ForEach(Array(landings.enumerated()), id: \.offset) { _, point in
                    LandingMarker(size: radius * 0.2)
                        .position(
                            x: geometry.size.width / 2 + point.x * radius,
                            y: geometry.size.height / 2 + point.y * radius
                        )
                }
            }
        }
    }
}

#Preview {
    WelcomeView(onGetStarted: {}, onSignIn: {})
}
