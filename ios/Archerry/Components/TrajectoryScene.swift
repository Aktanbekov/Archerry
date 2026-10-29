import SwiftUI

enum TrajectoryMode: String, CaseIterable, Identifiable {
    case threeD = "3D View"
    case side = "Side View"
    var id: String { rawValue }
}

/// Perspective "room" with a grid floor and back wall, the archer at the near
/// left and the target down range, joined by the fitted flight path.
struct Trajectory3DView: View {
    var shot: Shot
    /// 0...1 — how much of the flight path has been drawn in.
    var progress: Double = 1

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            let frontLeft = CGPoint(x: -0.05 * w, y: 1.02 * h)
            let frontRight = CGPoint(x: 1.05 * w, y: 1.02 * h)
            let backLeft = CGPoint(x: 0.16 * w, y: 0.60 * h)
            let backRight = CGPoint(x: 0.88 * w, y: 0.60 * h)
            let wallTop = 0.06 * h

            let archer = ArcherPlacement(standingAt: 0.20 * w, ground: 0.92 * h, width: 0.20 * w)
            let release = archer.bowHand
            let impact = CGPoint(x: 0.785 * w, y: 0.40 * h)
            let control = CGPoint(
                x: (release.x + impact.x) / 2 - 0.04 * w,
                y: min(release.y, impact.y) - 0.14 * h
            )

            ZStack {
                Canvas { context, _ in
                    drawFloor(context: context, frontLeft: frontLeft, frontRight: frontRight,
                              backLeft: backLeft, backRight: backRight)
                    drawWall(context: context, backLeft: backLeft, backRight: backRight, top: wallTop)
                }

                // Flight path.
                TrajectoryPath(start: release, control: control, end: impact, progress: progress)
                    .stroke(
                        Palette.accent,
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                    )
                    .shadow(color: Palette.accent.opacity(0.5), radius: 6)

                TrajectoryDots(start: release, control: control, end: impact, progress: progress, count: 11)
                    .fill(Palette.accent)

                // Target, tilted slightly to sit in the scene.
                TargetFaceView(hit: shot.unitPoint, showsCrosshair: false, showsArrowShaft: false)
                    .frame(width: w * 0.2, height: w * 0.2)
                    .overlay(
                        Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 2)
                    )
                    .scaleEffect(x: 0.9, y: 1, anchor: .center)
                    .position(impact)
                    .shadow(color: .black.opacity(0.6), radius: 10, y: 6)

                ArcherSilhouette()
                    .fill(Color(hex: 0x2B2E34))
                    .archerFrame(archer)
            }
        }
        .background(
            LinearGradient(
                colors: [Palette.sceneTop, Palette.sceneBottom],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private func drawFloor(
        context: GraphicsContext,
        frontLeft: CGPoint,
        frontRight: CGPoint,
        backLeft: CGPoint,
        backRight: CGPoint
    ) {
        let lineColor = Palette.sceneGrid

        // Depth lines, spaced with perspective compression.
        for index in 0...8 {
            let t = Double(index) / 8
            let eased = t / (2 - t)
            let left = lerp(frontLeft, backLeft, eased)
            let right = lerp(frontRight, backRight, eased)
            var path = Path()
            path.move(to: left)
            path.addLine(to: right)
            context.stroke(path, with: .color(lineColor), lineWidth: 1)
        }

        // Lines converging towards the vanishing point.
        for index in 0...10 {
            let u = Double(index) / 10
            var path = Path()
            path.move(to: lerp(frontLeft, frontRight, u))
            path.addLine(to: lerp(backLeft, backRight, u))
            context.stroke(path, with: .color(lineColor), lineWidth: 1)
        }
    }

    private func drawWall(context: GraphicsContext, backLeft: CGPoint, backRight: CGPoint, top: CGFloat) {
        let lineColor = Palette.sceneGrid.opacity(0.7)
        let height = backLeft.y - top

        for index in 0...6 {
            let y = backLeft.y - height * CGFloat(index) / 6
            var path = Path()
            path.move(to: CGPoint(x: backLeft.x, y: y))
            path.addLine(to: CGPoint(x: backRight.x, y: y))
            context.stroke(path, with: .color(lineColor), lineWidth: 1)
        }

        for index in 0...8 {
            let x = backLeft.x + (backRight.x - backLeft.x) * CGFloat(index) / 8
            var path = Path()
            path.move(to: CGPoint(x: x, y: backLeft.y))
            path.addLine(to: CGPoint(x: x, y: top))
            context.stroke(path, with: .color(lineColor), lineWidth: 1)
        }
    }

    private func lerp(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }
}

/// Flat side profile of the same flight: ground line, apex height and range.
struct TrajectorySideView: View {
    var shot: Shot
    var progress: Double = 1

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let ground = 0.86 * h

            let archer = ArcherPlacement(standingAt: 0.15 * w, ground: ground, width: 0.17 * w)
            let release = archer.bowHand
            // A side profile reads as height against distance, so the target
            // sits at bow height and the arc peaks between the two.
            let impact = CGPoint(x: 0.82 * w, y: release.y - 0.05 * h)
            let control = CGPoint(
                x: (release.x + impact.x) / 2,
                y: min(release.y, impact.y) - 0.30 * h
            )
            let apex = quadPoint(t: 0.5, start: release, control: control, end: impact)

            ZStack {
                Canvas { context, _ in
                    // Height guides.
                    for index in 0...4 {
                        let y = ground - (ground - 0.1 * h) * CGFloat(index) / 4
                        var path = Path()
                        path.move(to: CGPoint(x: 0.08 * w, y: y))
                        path.addLine(to: CGPoint(x: 0.95 * w, y: y))
                        context.stroke(
                            path,
                            with: .color(Palette.sceneGrid.opacity(index == 0 ? 1 : 0.5)),
                            style: StrokeStyle(lineWidth: 1, dash: index == 0 ? [] : [3, 5])
                        )
                    }

                    // Apex marker.
                    var apexLine = Path()
                    apexLine.move(to: CGPoint(x: apex.x, y: apex.y))
                    apexLine.addLine(to: CGPoint(x: apex.x, y: ground))
                    context.stroke(
                        apexLine,
                        with: .color(Palette.accent.opacity(0.35)),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                    )
                }

                TrajectoryPath(start: release, control: control, end: impact, progress: progress)
                    .stroke(Palette.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .shadow(color: Palette.accent.opacity(0.4), radius: 5)

                TrajectoryDots(start: release, control: control, end: impact, progress: progress, count: 13)
                    .fill(Palette.accent)

                ArcherSilhouette()
                    .fill(Color(hex: 0x2B2E34))
                    .archerFrame(archer)

                // Target on its stand.
                ZStack(alignment: .top) {
                    Rectangle()
                        .fill(Color(hex: 0x1B1C1F))
                        .frame(width: 3, height: max(ground - impact.y, 0))
                    TargetFaceView(hit: shot.unitPoint, showsCrosshair: false, showsArrowShaft: false)
                        .frame(width: w * 0.16, height: w * 0.16)
                        .offset(y: -w * 0.08)
                }
                .frame(width: w * 0.16, height: max(ground - impact.y, 0), alignment: .top)
                .position(x: impact.x, y: impact.y + max(ground - impact.y, 0) / 2)

                // Callouts.
                Text("Apex")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Palette.textSecondary)
                    .position(x: apex.x, y: apex.y - 14)

                Text("Release")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Palette.textTertiary)
                    .position(x: release.x - 2, y: release.y - 26)
            }
        }
        .background(
            LinearGradient(
                colors: [Palette.sceneTop, Palette.sceneBottom],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }
}

// MARK: - Shared path maths

func quadPoint(t: Double, start: CGPoint, control: CGPoint, end: CGPoint) -> CGPoint {
    let mt = 1 - t
    return CGPoint(
        x: mt * mt * start.x + 2 * mt * t * control.x + t * t * end.x,
        y: mt * mt * start.y + 2 * mt * t * control.y + t * t * end.y
    )
}

/// The flight path, optionally truncated to `progress` of its length.
struct TrajectoryPath: Shape {
    var start: CGPoint
    var control: CGPoint
    var end: CGPoint
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let steps = 60
        let clamped = min(max(progress, 0), 1)
        guard clamped > 0 else { return path }

        path.move(to: start)
        for step in 1...steps {
            let t = Double(step) / Double(steps) * clamped
            path.addLine(to: quadPoint(t: t, start: start, control: control, end: end))
        }
        return path
    }
}

/// Evenly spaced samples along the flight path.
struct TrajectoryDots: Shape {
    var start: CGPoint
    var control: CGPoint
    var end: CGPoint
    var progress: Double
    var count: Int
    var radius: CGFloat = 3

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let clamped = min(max(progress, 0), 1)
        guard count > 1 else { return path }

        for index in 0..<count {
            let t = Double(index) / Double(count - 1)
            guard t <= clamped else { break }
            let point = quadPoint(t: t, start: start, control: control, end: end)
            path.addEllipse(in: CGRect(
                x: point.x - radius,
                y: point.y - radius,
                width: radius * 2,
                height: radius * 2
            ))
        }
        return path
    }
}
