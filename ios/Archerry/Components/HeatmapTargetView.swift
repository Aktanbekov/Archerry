import SwiftUI

/// Shot density painted over a target face: a coarse grid is sampled with a
/// gaussian kernel, coloured blue → red, then blurred into a smooth cloud.
struct HeatmapTargetView: View {
    let shots: [Shot]
    var gridSize = 36
    var bandwidth: Double = 0.12

    private var density: [[Double]] { Self.density(for: shots, gridSize: gridSize, bandwidth: bandwidth) }

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let cell = side / CGFloat(gridSize)
            let grid = density

            ZStack {
                TargetFaceView(hit: nil, showsCrosshair: false, showsArrowShaft: false)
                    .frame(width: side, height: side)
                    .opacity(0.9)

                Canvas { context, _ in
                    for row in 0..<gridSize {
                        for column in 0..<gridSize {
                            let value = grid[row][column]
                            guard value > 0.14 else { continue }
                            let rect = CGRect(
                                x: CGFloat(column) * cell,
                                y: CGFloat(row) * cell,
                                width: cell + 1,
                                height: cell + 1
                            )
                            context.fill(
                                Path(rect),
                                with: .color(Self.heatColor(for: value).opacity(min(pow(value, 1.25) * 1.2, 0.88)))
                            )
                        }
                    }
                }
                .frame(width: side, height: side)
                .blur(radius: cell * 1.3)
                .blendMode(.plusLighter)
                .clipShape(Circle())
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
    }

    /// Blue (sparse) → cyan → green → yellow → red (dense).
    private static func heatColor(for value: Double) -> Color {
        let t = min(max(value, 0), 1)
        return Color(hue: 0.66 * (1 - t), saturation: 0.95, brightness: 1)
    }

    private static func density(for shots: [Shot], gridSize: Int, bandwidth: Double) -> [[Double]] {
        var grid = [[Double]](repeating: [Double](repeating: 0, count: gridSize), count: gridSize)
        guard !shots.isEmpty else { return grid }

        let points = shots.map(\.unitPoint)
        let twoSigmaSquared = 2 * bandwidth * bandwidth
        var peak = 0.0

        for row in 0..<gridSize {
            for column in 0..<gridSize {
                // Cell centre in unit target space (-1...1).
                let x = (Double(column) + 0.5) / Double(gridSize) * 2 - 1
                let y = (Double(row) + 0.5) / Double(gridSize) * 2 - 1

                var sum = 0.0
                for point in points {
                    let dx = x - Double(point.x)
                    let dy = y - Double(point.y)
                    sum += exp(-(dx * dx + dy * dy) / twoSigmaSquared)
                }
                grid[row][column] = sum
                peak = max(peak, sum)
            }
        }

        guard peak > 0 else { return grid }
        for row in 0..<gridSize {
            for column in 0..<gridSize {
                grid[row][column] /= peak
            }
        }
        return grid
    }
}

/// Legend rows next to the heatmap: one per colour band with its share.
struct RingLegend: View {
    let shares: [RingShare]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Rings")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.textSecondary)

            ForEach(shares) { share in
                HStack(spacing: 8) {
                    Circle()
                        .fill(color(for: share.ring))
                        .frame(width: 10, height: 10)
                        .overlay(Circle().strokeBorder(Palette.stroke, lineWidth: 0.5))
                    Text(share.ring.rawValue)
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.textSecondary)
                    Spacer(minLength: 8)
                    Text(share.share.formatted(.percent.precision(.fractionLength(0))))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.textPrimary)
                        .monospacedDigit()
                }
            }
        }
    }

    private func color(for ring: TargetRing) -> Color {
        switch ring {
        case .gold: return Palette.ringGold
        case .red: return Palette.ringRed
        case .blue: return Palette.ringBlue
        case .black: return Color(hex: 0x3A3B3E)
        case .white: return Palette.ringWhite
        }
    }
}
