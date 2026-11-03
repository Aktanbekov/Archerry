import ArrowEngine
import SwiftUI

// One section per insight: a sentence first, the numbers second, a chart
// where it helps, and what it was worked out from in the footer. Below its
// threshold an insight says what it still needs instead.

/// The body of an insight's row.
struct InsightRow<Chart: View>: View {
    let sentence: String
    var detail: String?
    var note: String?
    @ViewBuilder var chart: Chart

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(sentence)
                .font(.body.weight(.semibold))
            if let detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            chart
                .padding(.top, 8)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

extension InsightRow where Chart == EmptyView {
    init(sentence: String, detail: String? = nil, note: String? = nil) {
        self.init(sentence: sentence, detail: detail, note: note) { EmptyView() }
    }
}

/// A section that shows its insight once there is enough data.
struct InsightSection<Value: Sendable, Row: View>: View {
    let title: String
    let finding: SessionInsights.Finding<Value>
    var footnote: String?
    @ViewBuilder var row: (Value) -> Row

    var body: some View {
        Section {
            switch finding {
            case .ready(let value, _):
                row(value)
            case .notEnough(let shortfall):
                InsightRow(sentence: Self.waiting(shortfall), detail: Self.needs(shortfall))
            }
        } header: {
            Text(title)
        } footer: {
            if let basis = finding.basis {
                Text([Self.based(on: basis), footnote].compactMap { $0 }.joined(separator: " "))
            }
        }
    }

    static func waiting(_ shortfall: SessionInsights.Shortfall) -> String {
        if case .sessions = shortfall.unit { return "Not enough sessions yet" }
        return "Not enough arrows yet"
    }

    static func needs(_ shortfall: SessionInsights.Shortfall) -> String {
        let need = shortfall.need, have = shortfall.have
        switch shortfall.unit {
        case .arrows:
            return "Needs \(count(need, "arrow")) on the target. You have \(have)."
        case .sessions(let perSession):
            return "Needs \(count(need, "session")) with at least \(perSession) arrows on the target. You have \(have)."
        case .groupedArrows(let perSession):
            return "Needs \(count(need, "arrow")) from sessions with at least \(perSession) on the target. You have \(have)."
        case .arrowsInOneSession:
            return "Needs a session of \(need) arrows on the target. Your longest has \(have)."
        case .gaps:
            return "Needs the time between \(need) pairs of arrows in the same end. You have \(have)."
        }
    }

    static func based(on basis: SessionInsights.Basis) -> String {
        "Based on \(count(basis.arrows, "arrow")) from \(count(basis.sessions, "session"))."
    }
}

private func count(_ value: Int, _ noun: String) -> String {
    "\(value) \(noun)\(value == 1 ? "" : "s")"
}

private func percent(_ fraction: Double) -> String {
    Format.percent(abs(fraction))
}

// MARK: - Sight

struct PlacementSection: View {
    let finding: SessionInsights.Finding<SessionInsights.Placement>
    let hasSight: Bool

    var body: some View {
        InsightSection(title: hasSight ? "Sight" : "Aim", finding: finding,
                       footnote: finding.value.map { "On the \(Int($0.faceSizeCM)) cm face." }) { placement in
            InsightRow(sentence: sentence(placement), detail: detail(placement), note: note(placement))
        }
    }

    private func sentence(_ placement: SessionInsights.Placement) -> String {
        let vertical = placement.vertical, horizontal = placement.horizontal
        guard vertical != nil || horizontal != nil else {
            if !unsure(placement).isEmpty {
                return hasSight ? "No clear sight change yet." : "No clear change to your aim yet."
            }
            return hasSight ? "Your group is centred. Leave your sight where it is."
                            : "Your group is centred. Keep aiming where you are."
        }
        if hasSight {
            // The sight follows the arrow.
            let moves = [vertical.map { $0 == .up ? "up" : "down" },
                         horizontal.map { $0 == .right ? "right" : "left" }].compactMap { $0 }
            return "Move your sight \(moves.joined(separator: " and "))."
        }
        // Without a sight, aim away from where the arrows went.
        let moves = [vertical.map { $0 == .up ? "lower" : "higher" },
                     horizontal.map { $0 == .right ? "to the left" : "to the right" }].compactMap { $0 }
        return "Aim a little \(moves.joined(separator: " and "))."
    }

    private func detail(_ placement: SessionInsights.Placement) -> String {
        let vertical = abs(placement.y) < 0.05 ? nil : "\(Format.distance(abs(placement.y))) \(placement.y > 0 ? "high" : "low")"
        let horizontal = abs(placement.x) < 0.05 ? nil : "\(Format.distance(abs(placement.x))) \(placement.x > 0 ? "right" : "left")"
        let parts = [vertical, horizontal].compactMap { $0 }
        return parts.isEmpty ? "Group centre on the middle of the face." : "Group centre \(parts.joined(separator: ", "))."
    }

    /// Axes off centre by more than the dead zone, but by too little for
    /// the number of arrows to call.
    private func unsure(_ placement: SessionInsights.Placement) -> [String] {
        let deadZone = SessionGroup.centred * placement.faceSizeCM
        return [
            placement.vertical == nil && abs(placement.y) > deadZone ? "up and down" : nil,
            placement.horizontal == nil && abs(placement.x) > deadZone ? "left and right" : nil,
        ].compactMap { $0 }
    }

    private func note(_ placement: SessionInsights.Placement) -> String? {
        let unsure = unsure(placement)
        let move = hasSight && (placement.vertical != nil || placement.horizontal != nil)
            ? "Move part of the way, then check the next end." : nil
        let wait = unsure.isEmpty ? nil : "Too few arrows to be sure about \(unsure.joined(separator: " or ")) yet."
        let notes = [move, wait].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }
}

// MARK: - Group size

struct GroupTrendSection: View {
    let finding: SessionInsights.Finding<SessionInsights.GroupTrend>

    private static let average = "Average from centre"
    private static let widest = "Widest spread"

    var body: some View {
        InsightSection(title: "Group Size", finding: finding,
                       footnote: finding.value.map { "On the \(Int($0.faceSizeCM)) cm face." }) { trend in
            InsightRow(sentence: sentence(trend), detail: detail(trend)) {
                TrendChart(points: points(trend), series: [Self.average, Self.widest],
                           unit: AppSettings.shared.units.distanceSuffix)
            }
        }
    }

    private func sentence(_ trend: SessionInsights.GroupTrend) -> String {
        switch trend.trend {
        case .tighter: "Your groups are getting tighter."
        case .wider: "Your groups are getting wider."
        case .steady: "Your group size is holding steady."
        }
    }

    private func detail(_ trend: SessionInsights.GroupTrend) -> String {
        let change = trend.trend == .steady ? "" :
            " \(percent(trend.change)) \(trend.change < 0 ? "smaller" : "bigger") across \(count(trend.points.count, "session"))."
        guard let last = trend.points.last else { return change }
        return "Last session, arrows were \(Format.distance(last.meanRadius)) from the group centre on average"
            + " and \(Format.distance(last.widestSpread)) apart at the widest.\(change)"
    }

    private func points(_ trend: SessionInsights.GroupTrend) -> [TrendChart.Point] {
        let scale = AppSettings.shared.units == .imperial ? 1 / 2.54 : 1
        return trend.points.enumerated().flatMap { index, point in
            [TrendChart.Point(index: index, date: point.date, value: point.meanRadius * scale, series: Self.average),
             TrendChart.Point(index: index, date: point.date, value: point.widestSpread * scale, series: Self.widest)]
        }
    }
}

// MARK: - Group shape

struct GroupShapeSection: View {
    let finding: SessionInsights.Finding<SessionInsights.GroupShape>

    var body: some View {
        InsightSection(title: "Group Shape", finding: finding) { shape in
            InsightRow(
                sentence: sentence(shape.shape),
                detail: "Spread side to side \(Format.distance(shape.across)), up and down \(Format.distance(shape.upDown)) (standard deviation).",
                note: causes(shape.shape)
            )
        }
    }

    private func sentence(_ shape: SessionInsights.Shape) -> String {
        switch shape {
        case .wide: "Your groups are wider than they are tall."
        case .tall: "Your groups are taller than they are wide."
        case .round: "Your groups are about as wide as they are tall."
        }
    }

    private func causes(_ shape: SessionInsights.Shape) -> String? {
        switch shape {
        case .wide: "Left and right spread often comes from the release or from twisting the bow with the grip. Arrow spine can play a part."
        case .tall: "Up and down spread often comes from the anchor or head position, nock height or fit, creeping before the release, or breathing."
        case .round: nil
        }
    }
}

// MARK: - Score

struct ScoreSection: View {
    let finding: SessionInsights.Finding<SessionInsights.Score>

    var body: some View {
        InsightSection(title: "Estimated Score", finding: finding) { score in
            InsightRow(
                sentence: "Your arrows average about \(score.average.formatted(.number.precision(.fractionLength(1)))) points.",
                detail: "Estimated on a full 10-ring face from where each arrow landed. Misses count as 0."
            )
        }
    }
}

// MARK: - Fliers

struct FliersSection: View {
    let finding: SessionInsights.Finding<SessionInsights.Fliers>

    var body: some View {
        InsightSection(title: "Fliers", finding: finding) { fliers in
            InsightRow(sentence: sentence(fliers), detail: detail(fliers),
                       note: fliers.aboveChance ? "Think back to what was different about those shots." : nil)
        }
    }

    private func sentence(_ fliers: SessionInsights.Fliers) -> String {
        if fliers.count == 0 { return "No fliers. Every arrow landed close to its group." }
        return fliers.aboveChance ? "You had more fliers than chance alone would give."
                                  : "Your fliers are about what chance alone would give."
    }

    private func detail(_ fliers: SessionInsights.Fliers) -> String {
        let expected = Double(fliers.arrows) * SessionInsights.chanceFlierRate
        return "\(fliers.count) of \(fliers.arrows) arrows landed more than twice the usual distance from the group."
            + " About \(Int(expected.rounded())) would by chance."
    }
}

// MARK: - Late-session fade

struct FadeSection: View {
    let finding: SessionInsights.Finding<SessionInsights.Fade>

    var body: some View {
        InsightSection(title: "Through a Session", finding: finding) { fade in
            InsightRow(sentence: sentence(fade), detail: detail(fade),
                       note: fade.trend == .wider ? "Tiredness is one possible reason." : nil)
        }
    }

    private func sentence(_ fade: SessionInsights.Fade) -> String {
        switch fade.trend {
        case .wider: "Your groups open up in the second half of a session."
        case .tighter: "Your groups tighten in the second half of a session."
        case .steady: "Your groups hold steady from start to finish."
        }
    }

    private func detail(_ fade: SessionInsights.Fade) -> String {
        let change = fade.ratio - 1
        guard abs(change) >= 0.005 else { return "Second-half arrows landed as close to the group as first-half ones." }
        return "Second-half arrows landed \(percent(change)) \(change > 0 ? "farther from" : "closer to") the group than first-half ones."
    }
}

// MARK: - Tempo

struct TempoSection: View {
    let finding: SessionInsights.Finding<SessionInsights.Tempo>

    var body: some View {
        InsightSection(title: "Tempo", finding: finding, footnote: "Breaks between ends are left out.") { tempo in
            InsightRow(sentence: sentence(tempo), detail: detail(tempo), note: note(tempo))
        }
    }

    private func sentence(_ tempo: SessionInsights.Tempo) -> String {
        let pace = "about one arrow every \(Int(tempo.median.rounded())) seconds"
        return tempo.isSteady ? "You shoot at a steady pace, \(pace)." : "Your pace varies, \(pace) on average."
    }

    private func detail(_ tempo: SessionInsights.Tempo) -> String {
        let lower = Int(tempo.lowerQuartile.rounded()), upper = Int(tempo.upperQuartile.rounded())
        return lower == upper ? "Most arrows were about \(lower) seconds apart."
                              : "Most arrows were \(lower) to \(upper) seconds apart."
    }

    private func note(_ tempo: SessionInsights.Tempo) -> String? {
        guard let ratio = tempo.quickArrowRatio else { return nil }
        let threshold = SessionInsights.quickLinkThreshold
        if ratio > 1 + threshold {
            return "Arrows you shot quicker than usual landed \(percent(ratio - 1)) farther from the group."
        }
        if ratio < 1 - threshold {
            return "Arrows you shot quicker than usual landed \(percent(1 - ratio)) closer to the group."
        }
        return "Shooting quicker or slower made no clear difference to where arrows landed."
    }
}

// MARK: - Volume

struct VolumeSection: View {
    let finding: SessionInsights.Finding<SessionInsights.Volume>

    var body: some View {
        InsightSection(title: "Practice", finding: finding,
                       footnote: "Counts every analysed session, marked or not.") { volume in
            InsightRow(sentence: sentence(volume), detail: detail(volume)) {
                WeeklyVolumeChart(weeks: volume.weeks)
            }
        }
    }

    private func sentence(_ volume: SessionInsights.Volume) -> String {
        let average = Int(volume.averagePerWeek.rounded())
        return "You shot about \(count(average, "arrow")) a week over the last \(SessionInsights.volumeWeeks) weeks."
    }

    private func detail(_ volume: SessionInsights.Volume) -> String {
        "\(volume.weeks.last?.arrows ?? 0) so far this week."
    }
}

// MARK: - Data quality

struct DataQualitySection: View {
    let finding: SessionInsights.Finding<SessionInsights.DataQuality>

    var body: some View {
        if let quality = finding.value {
            Section {} footer: {
                Text("The camera saw \(Format.percent(quality.seenShare)) of these landings. The rest were estimated from the end of each arrow's flight, which is usual when filming from behind.")
            }
        }
    }
}
