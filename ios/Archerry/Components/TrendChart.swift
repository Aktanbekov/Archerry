import Charts
import SwiftUI

/// A line per measure across sessions, oldest on the left. Sessions are
/// spaced evenly rather than by date, so several on one day stay apart.
/// The first measure is drawn in the accent, the others in grey.
struct TrendChart: View {
    struct Point: Identifiable, Hashable {
        /// The session's place in the run, from 0.
        var index: Int
        var date: Date
        /// Already in the unit the chart is labelled with.
        var value: Double
        var series: String

        var id: String { "\(series)-\(index)" }
    }

    let points: [Point]
    /// The measures in order of importance.
    let series: [String]
    /// What the values are in, such as "cm".
    let unit: String

    private var dates: [Int: Date] {
        Dictionary(points.map { ($0.index, $0.date) }, uniquingKeysWith: { first, _ in first })
    }

    private var lastIndex: Int { points.map(\.index).max() ?? 0 }

    var body: some View {
        Chart(points) { point in
            LineMark(x: .value("Session", Double(point.index)), y: .value(unit, point.value))
                .foregroundStyle(by: .value("Measure", point.series))
                .interpolationMethod(.linear)
            PointMark(x: .value("Session", Double(point.index)), y: .value(unit, point.value))
                .foregroundStyle(by: .value("Measure", point.series))
                .symbolSize(24)
                .accessibilityLabel("\(point.series), \(point.date.formatted(date: .abbreviated, time: .omitted))")
                .accessibilityValue("\(point.value.formatted(.number.precision(.fractionLength(1)))) \(unit)")
        }
        .chartForegroundStyleScale(domain: series, range: series.indices.map { $0 == 0 ? Palette.accent : Color.secondary })
        // Half a session either side, so the first and last dates have room
        // and are not on the ends of the axis, where they would be dropped.
        .chartXScale(domain: -0.5...Double(max(lastIndex, 1)) + 0.5)
        .chartXAxis {
            AxisMarks(values: labelledIndices.map(Double.init)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let index = value.as(Double.self), let date = dates[Int(index.rounded())] {
                        Text(date, format: .dateTime.month(.abbreviated).day())
                    }
                }
            }
        }
        .chartYAxisLabel(unit)
        .chartLegend(position: .bottom, alignment: .leading)
        .frame(height: 180)
    }

    /// The first and last sessions and up to two between.
    private var labelledIndices: [Int] {
        guard lastIndex > 0 else { return [0] }
        let wanted = min(4, lastIndex + 1)
        return (0..<wanted).map { Int((Double($0) * Double(lastIndex) / Double(wanted - 1)).rounded()) }
    }
}
