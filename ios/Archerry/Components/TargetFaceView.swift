import SwiftUI

/// A World Archery face drawn from scratch: ten rings in five colour bands,
/// centre → edge, with an optional impact marker.
struct TargetFaceView: View {
    /// Impact point in unit target space: (0,0) centre, ±1 the outer edge.
    var hit: CGPoint?
    var showsCrosshair = true
    var showsArrowShaft = true

    private let bands: [Color] = [
        Palette.ringWhite, Palette.ringWhite,
        Palette.ringBlack, Palette.ringBlack,
        Palette.ringBlue, Palette.ringBlue,
        Palette.ringRed, Palette.ringRed,
        Palette.ringGold, Palette.ringGold
    ]

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let radius = size / 2
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)

            ZStack {
                ForEach(Array(bands.enumerated()), id: \.offset) { index, color in
                    let ringRadius = radius * (1 - CGFloat(index) * 0.1)
                    Circle()
                        .fill(color)
                        .frame(width: ringRadius * 2, height: ringRadius * 2)
                        .overlay(
                            Circle()
                                .strokeBorder(separatorColor(for: index), lineWidth: size * 0.004)
                                .frame(width: ringRadius * 2, height: ringRadius * 2)
                        )
                }

                // Inner X ring.
                Circle()
                    .strokeBorder(Color.black.opacity(0.35), lineWidth: size * 0.004)
                    .frame(width: radius * 0.1, height: radius * 0.1)

                if showsCrosshair {
                    crosshair(size: size)
                        .frame(width: size, height: size)
                        .clipShape(Circle())
                }

                if let hit {
                    impactMarker(hit: hit, center: center, radius: radius, size: size)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private func separatorColor(for index: Int) -> Color {
        // Dark hairlines read better on the light bands, light ones on the dark bands.
        switch index {
        case 2, 3, 4, 5, 6, 7: return Color.white.opacity(0.35)
        default: return Color.black.opacity(0.25)
        }
    }

    private func crosshair(size: CGFloat) -> some View {
        ZStack {
            Rectangle()
                .fill(Color.black.opacity(0.28))
                .frame(width: size, height: size * 0.003)
            Rectangle()
                .fill(Color.black.opacity(0.28))
                .frame(width: size * 0.003, height: size)
        }
    }

    private func impactMarker(hit: CGPoint, center: CGPoint, radius: CGFloat, size: CGFloat) -> some View {
        let point = CGPoint(
            x: center.x + hit.x * radius,
            y: center.y + hit.y * radius
        )
        return ZStack {
            if showsArrowShaft {
                // The shaft sticking out of the face, foreshortened towards the archer.
                Path { path in
                    path.move(to: point)
                    path.addLine(to: CGPoint(x: point.x - size * 0.22, y: point.y + size * 0.16))
                }
                .stroke(Color.black.opacity(0.75), style: StrokeStyle(lineWidth: size * 0.018, lineCap: .round))

                Path { path in
                    path.move(to: point)
                    path.addLine(to: CGPoint(x: point.x - size * 0.21, y: point.y + size * 0.152))
                }
                .stroke(Color(hex: 0x3A3A3D), style: StrokeStyle(lineWidth: size * 0.011, lineCap: .round))
            }

            Circle()
                .fill(Palette.accent)
                .frame(width: size * 0.035, height: size * 0.035)
                .overlay(Circle().strokeBorder(Color.black.opacity(0.5), lineWidth: size * 0.006))
                .position(point)
        }
    }
}

/// Compact face used as a row thumbnail in history lists.
struct TargetThumbnail: View {
    var hit: CGPoint?
    var size: CGFloat = 44

    var body: some View {
        TargetFaceView(hit: hit, showsCrosshair: false, showsArrowShaft: false)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Palette.stroke, lineWidth: 1)
            )
    }
}

#Preview {
    ZStack {
        Palette.background.ignoresSafeArea()
        VStack(spacing: 24) {
            TargetFaceView(hit: CGPoint(x: 0.12, y: 0.09))
                .padding(.horizontal, 40)
            TargetThumbnail(hit: CGPoint(x: -0.2, y: 0.1))
        }
    }
}
