import ArrowEngine
import Charts
import SwiftUI

/// Arrows shot each week, the current week on the right.
struct WeeklyVolumeChart: View {
    let weeks: [SessionInsights.WeekVolume]

    var body: some View {
        Chart(weeks, id: \.weekStart) { week in
            BarMark(
                x: .value("Week", week.weekStart, unit: .weekOfYear),
                y: .value("Arrows", week.arrows)
            )
            .foregroundStyle(Palette.accent)
            .accessibilityLabel("Week of \(week.weekStart.formatted(date: .abbreviated, time: .omitted))")
            .accessibilityValue("\(week.arrows) arrows")
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .weekOfYear, count: 2)) {
                AxisGridLine()
                AxisValueLabel(format: .dateTime.month(.abbreviated).day())
            }
        }
        .chartYAxisLabel("Arrows")
        .frame(height: 150)
    }
}
