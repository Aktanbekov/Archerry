import SwiftUI

/// Wrapper so a stack can distinguish "show this shot" from "show this shot's
/// trajectory" — both would otherwise be a bare `Shot` route value.
struct TrajectoryRoute: Hashable {
    let shot: Shot
}

/// A shot from history.
struct ShotResultView: View {
    let shot: Shot

    @Environment(ShotStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var markerVisible = false
    @State private var confirmingDelete = false

    var body: some View {
        ScrollView {
            VStack(spacing: Metrics.cardSpacing) {
                hero

                HStack(spacing: Metrics.cardSpacing) {
                    StatTile(
                        label: "X Offset",
                        value: Format.distance(shot.xOffset, signed: true),
                        caption: Format.horizontalCaption(shot.xOffset)
                    )
                    StatTile(
                        label: "Y Offset",
                        value: Format.distance(shot.yOffset, signed: true),
                        caption: Format.verticalCaption(shot.yOffset)
                    )
                    StatTile(
                        label: "Distance from Center",
                        value: Format.distance(shot.distanceFromCenter)
                    )
                }

                HStack(spacing: Metrics.cardSpacing) {
                    StatTile(label: "Flight Time", value: Format.seconds(shot.flightTime))
                    StatTile(
                        label: "Confidence",
                        value: Format.percent(shot.confidence),
                        progress: shot.confidence
                    )
                }

                footer
                    .padding(.top, 4)
            }
            .screenPadding()
            .padding(.bottom, 44)
        }
        .background(Palette.background)
        .scrollIndicators(.hidden)
        .navigationTitle("Shot Result")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: shareText) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Palette.textPrimary)
                }
            }
        }
        .onAppear { replay() }
        .confirmationDialog("Delete this shot?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                store.delete(shot)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: - Hero

    private var hero: some View {
        ZStack {
            RadialGradient(
                colors: [Palette.sceneTop, Palette.sceneBottom],
                center: .center,
                startRadius: 10,
                endRadius: 260
            )

            TargetFaceView(hit: markerVisible ? shot.unitPoint : nil)
                .padding(18)
                .animation(.spring(response: 0.45, dampingFraction: 0.7), value: markerVisible)
        }
        .frame(height: 260)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .strokeBorder(Palette.stroke, lineWidth: 1)
        )
        .overlay(alignment: .topLeading) {
            Pill(text: "Hit Detected", systemImage: "scope")
                .padding(12)
                .opacity(markerVisible ? 1 : 0)
                .animation(.easeIn(duration: 0.3).delay(0.15), value: markerVisible)
        }
        .overlay(alignment: .bottomTrailing) {
            NavigationLink(value: TrajectoryRoute(shot: shot)) {
                HStack(spacing: 4) {
                    Text("Trajectory")
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.black.opacity(0.55), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
            }
            .padding(12)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: Metrics.cardSpacing) {
            HStack(spacing: Metrics.cardSpacing) {
                SecondaryButton(title: "Replay", icon: "arrow.counterclockwise") { replay() }
                NavigationLink(value: TrajectoryRoute(shot: shot)) {
                    HStack(spacing: 8) {
                        Image(systemName: "chart.line.uptrend.xyaxis")
                        Text("Trajectory")
                    }
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.onAccent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(Palette.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }

            Button(role: .destructive) {
                confirmingDelete = true
            } label: {
                Text("Delete Shot")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Palette.negative)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
            }
        }
    }

    private var shareText: String {
        """
        Archerry shot — \(Format.shotDate.string(from: shot.date))
        \(Format.distance(shot.distanceFromCenter)) from centre \
        (\(Format.distance(shot.xOffset, signed: true)) x, \(Format.distance(shot.yOffset, signed: true)) y)
        Flight time \(Format.seconds(shot.flightTime)) · \(Int(shot.speed)) m/s · \(Format.percent(shot.confidence)) confidence
        """
    }

    private func replay() {
        markerVisible = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            markerVisible = true
        }
    }
}

#Preview {
    NavigationStack {
        ShotResultView(
            shot: Shot(
                date: Date(), xOffset: 2.3, yOffset: -1.7, flightTime: 0.48,
                speed: 62, confidence: 0.96, trajectoryConfidence: 0.94
            )
        )
        .environment(ShotStore())
        .navigationDestination(for: TrajectoryRoute.self) { TrajectoryView(shot: $0.shot) }
    }
}
