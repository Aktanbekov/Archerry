import SwiftUI

struct InsightsView: View {
    @Environment(ShotStore.self) private var store
    @State private var range: DateRange = .month

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Metrics.cardSpacing) {
                    header

                    if store.shots.isEmpty {
                        EmptyStateView(
                            icon: "chart.xyaxis.line",
                            title: "No insights yet",
                            message: "Group size, hit rate and trends appear here once you have shots."
                        )
                        .padding(.top, 40)
                    } else {
                        HStack(spacing: Metrics.cardSpacing) {
                            InsightTile(
                                label: "Average Group Size",
                                value: Format.distance(store.averageGroupSize(in: range)),
                                delta: store.groupSizeDelta(in: range).map { value in
                                    DeltaLabel(
                                        value: value,
                                        lowerIsBetter: true,
                                        formatted: abs(value).formatted(.percent.precision(.fractionLength(0)))
                                    )
                                }
                            )
                            InsightTile(
                                label: "Hit Rate (≤ \(Format.distance(5)))",
                                value: Format.percent(store.hitRate(in: range)),
                                delta: store.hitRateDelta(in: range).map { value in
                                    DeltaLabel(
                                        value: value,
                                        lowerIsBetter: false,
                                        formatted: abs(value).formatted(.percent.precision(.fractionLength(0)))
                                    )
                                }
                            )
                        }

                        SectionCard(title: "Group Size Trend") {
                            let points = store.groupSizeTrend(in: range)
                            if points.count > 1 {
                                TrendChart(points: points)
                            } else {
                                Text("Not enough shots in this range yet.")
                                    .font(.system(size: 14))
                                    .foregroundStyle(Palette.textSecondary)
                                    .frame(maxWidth: .infinity, minHeight: 100)
                            }
                        }

                        SectionCard(title: "Shot Distribution") {
                            HStack(alignment: .center, spacing: 18) {
                                HeatmapTargetView(shots: store.shots(in: range))
                                    .frame(width: 150, height: 150)
                                RingLegend(shares: store.distribution(in: range))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        SectionCard(title: "Session Summary") {
                            VStack(spacing: 12) {
                                SummaryRow(
                                    label: "Shots analysed",
                                    value: "\(store.shots(in: range).count)"
                                )
                                SummaryRow(
                                    label: "Tightest shot",
                                    value: tightest.map { Format.distance($0.distanceFromCenter) } ?? "—"
                                )
                                SummaryRow(
                                    label: "Average speed",
                                    value: averageSpeed.map { "\(Int($0.rounded())) m/s" } ?? "—"
                                )
                                SummaryRow(
                                    label: "Average flight time",
                                    value: averageFlight.map { Format.seconds($0) } ?? "—"
                                )
                            }
                        }
                    }
                }
                .screenPadding()
                .padding(.bottom, 44)
            }
            .background(Palette.background)
            .scrollIndicators(.hidden)
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private var header: some View {
        HStack {
            Text("Insights")
                .font(.screenTitle)
                .foregroundStyle(Palette.textPrimary)
            Spacer()
            RangeMenu(range: $range)
        }
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private var tightest: Shot? {
        store.shots(in: range).min { $0.distanceFromCenter < $1.distanceFromCenter }
    }

    private var averageSpeed: Double? {
        let shots = store.shots(in: range)
        guard !shots.isEmpty else { return nil }
        return shots.reduce(0) { $0 + $1.speed } / Double(shots.count)
    }

    private var averageFlight: Double? {
        let shots = store.shots(in: range)
        guard !shots.isEmpty else { return nil }
        return shots.reduce(0) { $0 + $1.flightTime } / Double(shots.count)
    }
}

struct SummaryRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .font(.system(size: 14))
                .foregroundStyle(Palette.textSecondary)
            Spacer()
            Text(value)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Palette.textPrimary)
                .monospacedDigit()
        }
    }
}

#Preview {
    InsightsView().environment(ShotStore())
}
