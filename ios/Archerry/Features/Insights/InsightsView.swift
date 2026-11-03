import ArrowEngine
import SwiftUI

/// What the archer's sessions say about their shooting, worked out by
/// `SessionInsights` from where the arrows landed and when they were shot.
/// Each row leads with a plain sentence and follows with the numbers; the
/// reasoning is in docs/insights-research.md.
struct InsightsView: View {
    @Environment(ProfileSessionStore.self) private var sessionStore
    @AppStorage("bowStyle") private var bowStyle = BowStyle.recurve.rawValue

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Insights")
        }
    }

    @ViewBuilder
    private var content: some View {
        let insights = SessionInsights(sessions: sessionStore.sessions.compactMap { session in
            session.shots.map { SessionInsights.Session(date: session.date, shots: $0, mark: session.target) }
        })
        if insights.hasMarkedSessions {
            List {
                PlacementSection(finding: insights.placement, hasSight: hasSight)
                GroupTrendSection(finding: insights.groupTrend)
                GroupShapeSection(finding: insights.shape)
                ScoreSection(finding: insights.score)
                FliersSection(finding: insights.fliers)
                FadeSection(finding: insights.fade)
                TempoSection(finding: insights.tempo)
                VolumeSection(finding: insights.volume)
                DataQualitySection(finding: insights.dataQuality)
            }
            .listStyle(.insetGrouped)
        } else {
            ContentUnavailableView {
                Label("No Insights Yet", systemImage: "scope")
            } description: {
                Text("Mark the target on a session in My Shots to see insights.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
        }
    }

    /// Barebow and Traditional bows are aimed without a sight.
    private var hasSight: Bool {
        switch BowStyle(rawValue: bowStyle) {
        case .barebow, .traditional: false
        default: true
        }
    }
}

struct SummaryRow: View {
    let label: String
    let value: String

    var body: some View {
        LabeledContent(label) {
            Text(value)
                .monospacedDigit()
        }
    }
}

#Preview {
    InsightsView()
        .environment(ProfileSessionStore())
}
