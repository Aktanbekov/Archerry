import SwiftUI

/// Minimal line chart: mint line, dot per sample, y ticks on the left and
/// a handful of date labels underneath. Matches the Insights card in the design.
struct TrendChart: View {
    let points: [TrendPoint]
    var yTicks: Int = 4
    var lineColor: Color = Palette.accent

    private var values: [Double] { points.map(\.value) }

    private var upperBound: Double {
        let maxValue = values.max() ?? 1
        // Round up to a multiple of the tick count so every label is a
        // whole number and the gridlines land on them.
        let divisions = Double(yTicks - 1)
        return max(divisions, (maxValue / divisions).rounded(.up) * divisions)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            yAxis
            VStack(spacing: 6) {
                plot
                xAxis
            }
        }
        .frame(height: 140)
    }

    private var yAxis: some View {
        VStack(alignment: .trailing) {
            ForEach(0..<yTicks, id: \.self) { index in
                let value = upperBound - (upperBound / Double(yTicks - 1)) * Double(index)
                Text(value.formatted(.number.precision(.fractionLength(0))))
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.textTertiary)
                if index < yTicks - 1 { Spacer(minLength: 0) }
            }
        }
        .frame(width: 16, height: 110, alignment: .trailing)
        .padding(.bottom, 0)
    }

    private var plot: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let positions = normalizedPositions(width: w, height: h)

            ZStack {
                // Faint baseline grid.
                ForEach(0..<yTicks, id: \.self) { index in
                    let y = h / Double(yTicks - 1) * Double(index)
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: w, y: y))
                    }
                    .stroke(Palette.sceneGrid, lineWidth: 1)
                }

                if positions.count > 1 {
                    Path { path in
                        path.addLines(positions)
                    }
                    .stroke(
                        lineColor,
                        style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
                    )

                    ForEach(Array(positions.enumerated()), id: \.offset) { _, point in
                        Circle()
                            .fill(lineColor)
                            .frame(width: 5, height: 5)
                            .position(point)
                    }
                }
            }
        }
        .frame(height: 110)
    }

    private var xAxis: some View {
        HStack(spacing: 0) {
            ForEach(Array(dateLabels.enumerated()), id: \.offset) { index, label in
                Text(label)
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.textTertiary)
                    .frame(maxWidth: .infinity, alignment: alignment(for: index, of: dateLabels.count))
            }
        }
    }

    private func alignment(for index: Int, of count: Int) -> Alignment {
        if index == 0 { return .leading }
        if index == count - 1 { return .trailing }
        return .center
    }

    private var dateLabels: [String] {
        guard points.count > 1 else { return points.map { Self.dayFormatter.string(from: $0.date) } }
        let wanted = min(5, points.count)
        let step = Double(points.count - 1) / Double(wanted - 1)
        return (0..<wanted).map { index in
            let point = points[Int((Double(index) * step).rounded())]
            return Self.dayFormatter.string(from: point.date)
        }
    }

    private func normalizedPositions(width: CGFloat, height: CGFloat) -> [CGPoint] {
        guard !points.isEmpty else { return [] }
        let stepX = points.count > 1 ? width / CGFloat(points.count - 1) : width
        return points.enumerated().map { index, point in
            let ratio = upperBound > 0 ? point.value / upperBound : 0
            return CGPoint(
                x: CGFloat(index) * stepX,
                y: height - CGFloat(min(max(ratio, 0), 1)) * height
            )
        }
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d"
        return formatter
    }()
}
