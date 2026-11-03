import SwiftUI

/// How the phone is held while a session is filmed.
enum CameraMount: String, CaseIterable, Identifiable {
    case tripod = "Tripod"
    case handheld = "Handheld"

    var id: String { rawValue }

    var instruction: String {
        switch self {
        case .tripod: return "Set the tripod in the green area."
        case .handheld: return "Stand in the green area and hold the phone steady."
        }
    }

    var detail: String {
        switch self {
        case .tripod:
            return "2–3 m behind the shooting line and a step to the side, so you never block the target."
        case .handheld:
            return "Behind the shooting line, clear of the archer. Brace your elbows and keep still until the arrow lands."
        }
    }

    var tips: [(icon: String, text: String)] {
        let shared: [(icon: String, text: String)] = [
            ("iphone", "Phone upright, lens pointed at the target"),
            ("scope", "The whole target in frame; zoom in if it looks small")
        ]
        switch self {
        case .tripod:
            return shared + [("hand.raised", "Don't touch the camera between arrows")]
        case .handheld:
            return shared + [("figure.stand", "Stay put for the whole end")]
        }
    }
}

/// First step of recording: where to put the camera, before it is switched
/// on.
struct SetupGuideView: View {
    @Binding var mount: CameraMount
    var onClose: () -> Void
    var onSettings: () -> Void
    var onContinue: () -> Void
    @ScaledMetric(relativeTo: .subheadline) private var tipIconWidth: CGFloat = 22

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    SegmentedControl(options: CameraMount.allCases, title: \.rawValue, selection: $mount)

                    RangeDiagram(mount: mount)
                        .frame(height: 300)
                        .card()

                    VStack(alignment: .leading, spacing: 8) {
                        Text(mount.instruction)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Palette.textPrimary)
                        Text(mount.detail)
                            .font(.subheadline)
                            .foregroundStyle(Palette.textSecondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .animation(.none, value: mount)

                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(mount.tips, id: \.text) { tip in
                            Label {
                                Text(tip.text)
                                    .foregroundStyle(Palette.textPrimary)
                            } icon: {
                                Image(systemName: tip.icon)
                                    .foregroundStyle(Palette.accent)
                                    .frame(width: tipIconWidth)
                            }
                            .font(.subheadline)
                        }
                    }
                }
                .screenPadding()
                .padding(.vertical, 12)
            }
            .background(Palette.background)
            .navigationTitle("Set Up the Camera")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", action: onClose)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(action: onSettings) {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .safeAreaInset(edge: .bottom) {
                PrimaryButton(title: "Next: Frame the Target", action: onContinue)
                    .accessibilityHint("The camera is in place")
                    .screenPadding()
                    .padding(.vertical, 8)
                    .background(Palette.background)
            }
        }
    }
}

/// Top-down sketch of a shooting lane: target at the far end, the archer on
/// the shooting line, and the green area where the camera belongs.
struct RangeDiagram: View {
    var mount: CameraMount

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let target = CGPoint(x: 0.5 * w, y: 0.13 * h)
            let lineY = 0.64 * h
            let zone = CGRect(x: 0.53 * w, y: 0.72 * h, width: 0.3 * w, height: 0.2 * h)
            let camera = CGPoint(x: zone.midX, y: zone.midY)

            ZStack {
                Canvas { context, _ in
                    // Lane edges.
                    var lane = Path()
                    for x in [0.3 * w, 0.7 * w] {
                        lane.move(to: CGPoint(x: x, y: 0.06 * h))
                        lane.addLine(to: CGPoint(x: x, y: lineY))
                    }
                    context.stroke(lane, with: .color(Palette.sceneGrid),
                                   style: StrokeStyle(lineWidth: 1.5, dash: [7, 6]))

                    // Shooting line.
                    var line = Path()
                    line.move(to: CGPoint(x: 0.1 * w, y: lineY))
                    line.addLine(to: CGPoint(x: 0.9 * w, y: lineY))
                    context.stroke(line, with: .color(Palette.textSecondary), lineWidth: 3)

                    // What the camera sees.
                    var view = Path()
                    view.move(to: camera)
                    view.addLine(to: CGPoint(x: target.x - 0.11 * w, y: target.y + 0.02 * h))
                    view.move(to: camera)
                    view.addLine(to: CGPoint(x: target.x + 0.11 * w, y: target.y + 0.02 * h))
                    context.stroke(view, with: .color(Palette.accent.opacity(0.55)),
                                   style: StrokeStyle(lineWidth: 1.5, dash: [4, 5]))

                    // The green area.
                    let area = Path(roundedRect: zone, cornerRadius: 10)
                    context.fill(area, with: .color(Palette.accentDim.opacity(0.85)))
                    context.stroke(area, with: .color(Palette.accent), lineWidth: 2)
                }

                TargetFaceView(hit: nil, showsCrosshair: false, showsArrowShaft: false)
                    .frame(width: 0.14 * w, height: 0.14 * w)
                    .position(target)

                label("Target", at: CGPoint(x: 0.82 * w, y: target.y))
                label("18–70 m", at: CGPoint(x: 0.39 * w, y: 0.4 * h))
                label("Shooting line", at: CGPoint(x: 0.19 * w, y: lineY + 0.05 * h))

                Image(systemName: "figure.archery")
                    .font(.title)
                    .foregroundStyle(Palette.textPrimary)
                    .position(x: 0.43 * w, y: lineY + 0.06 * h)

                Image(systemName: mount == .tripod ? "camera.fill" : "hand.raised.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .position(camera)
                    .animation(.easeInOut(duration: 0.2), value: mount)
            }
        }
        .padding(8)
        // The drawing has a fixed size, so its labels stop growing early.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Diagram: the camera goes behind the shooting line, a step to the side of the archer, facing the target.")
    }

    private func label(_ text: String, at point: CGPoint) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(Palette.textSecondary)
            .fixedSize()
            .position(point)
    }
}

/// Circular icon button for setup surfaces or over camera footage.
struct RoundIconButton: View {
    let systemImage: String
    let label: String
    var overVideo = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title3.weight(.semibold))
                .foregroundStyle(overVideo ? .white : Palette.textPrimary)
                .frame(width: 48, height: 48)
                .background(overVideo ? Color.black.opacity(0.55) : Palette.surfaceElevated, in: Circle())
        }
        .buttonStyle(PressableButtonStyle())
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityLabel(label)
    }
}

#Preview {
    SetupGuideView(mount: .constant(.tripod), onClose: {}, onSettings: {}, onContinue: {})
}
