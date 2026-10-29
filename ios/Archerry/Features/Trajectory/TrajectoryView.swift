import SwiftUI

struct TrajectoryView: View {
    let shot: Shot

    @State private var mode: TrajectoryMode = .threeD
    @State private var progress: Double = 0

    var body: some View {
        ScrollView {
            VStack(spacing: Metrics.cardSpacing) {
                SegmentedControl(options: TrajectoryMode.allCases, title: \.rawValue, selection: $mode)
                    .padding(.top, 4)

                scene

                HStack(spacing: Metrics.cardSpacing) {
                    StatTile(label: "Flight Time", value: Format.seconds(shot.flightTime))
                    StatTile(
                        label: "Estimated Speed",
                        value: "\(Int(shot.speed)) m/s",
                        caption: "≈ \(Int(shot.speedMPH.rounded())) mph"
                    )
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Trajectory Confidence")
                        .font(.statLabel)
                        .foregroundStyle(Palette.textSecondary)
                    Text(Format.percent(shot.trajectoryConfidence))
                        .font(.statValue)
                        .foregroundStyle(Palette.textPrimary)
                    ThinProgressBar(value: shot.trajectoryConfidence)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .card()
            }
            .screenPadding()
            .padding(.bottom, 44)
        }
        .background(Palette.background)
        .scrollIndicators(.hidden)
        .navigationTitle("Trajectory")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { animate() }
        .onChange(of: mode) { _, _ in animate() }
    }

    private var scene: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                switch mode {
                case .threeD:
                    Trajectory3DView(shot: shot, progress: progress)
                case .side:
                    TrajectorySideView(shot: shot, progress: progress)
                }
            }
            .frame(height: 320)

            Button(action: animate) {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Color.black.opacity(0.5), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
            }
            .padding(12)
        }
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .strokeBorder(Palette.stroke, lineWidth: 1)
        )
    }

    private func animate() {
        progress = 0
        withAnimation(.easeInOut(duration: 1.1)) { progress = 1 }
    }
}

#Preview {
    NavigationStack {
        TrajectoryView(
            shot: Shot(
                date: Date(), xOffset: 2.3, yOffset: -1.7, flightTime: 0.48,
                speed: 62, confidence: 0.96, trajectoryConfidence: 0.94
            )
        )
    }
}
