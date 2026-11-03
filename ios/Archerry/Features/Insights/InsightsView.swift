import SwiftUI

// Session A placeholder so this branch builds without ShotStore; session E
// replaces this file.
struct InsightsView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "No Insights Yet",
                systemImage: "chart.xyaxis.line",
                description: Text("Group size and trends appear here once you have sessions.")
            )
            .navigationTitle("Insights")
        }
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
    InsightsView()
}
