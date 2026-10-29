import Foundation
import Observation

/// In-memory shot history. Stands in for the backend, which is out of scope for now.
@Observable
final class ShotStore {
    private(set) var shots: [Shot]

    init(shots: [Shot] = []) {
        self.shots = shots.sorted { $0.date > $1.date }
    }

    func save(_ shot: Shot) {
        guard !shots.contains(where: { $0.id == shot.id }) else { return }
        shots.insert(shot, at: 0)
        shots.sort { $0.date > $1.date }
    }

    func delete(_ shot: Shot) {
        shots.removeAll { $0.id == shot.id }
    }

    // MARK: - Insights

    func shots(in range: DateRange) -> [Shot] {
        guard let cutoff = range.cutoff else { return shots }
        return shots.filter { $0.date >= cutoff }
    }

    /// Mean distance from centre — the "group size" headline figure.
    func averageGroupSize(in range: DateRange) -> Double {
        let subset = shots(in: range)
        guard !subset.isEmpty else { return 0 }
        return subset.reduce(0) { $0 + $1.distanceFromCenter } / Double(subset.count)
    }

    /// Share of shots landing within `threshold` cm of centre.
    func hitRate(in range: DateRange, threshold: Double = 5) -> Double {
        let subset = shots(in: range)
        guard !subset.isEmpty else { return 0 }
        let hits = subset.filter { $0.distanceFromCenter <= threshold }.count
        return Double(hits) / Double(subset.count)
    }

    /// Change versus the immediately preceding window of the same length.
    /// Negative means the group got tighter, which is an improvement.
    func groupSizeDelta(in range: DateRange) -> Double? {
        guard let days = range.days else { return nil }
        let now = Date()
        let currentStart = now.addingTimeInterval(-Double(days) * 86_400)
        let previousStart = now.addingTimeInterval(-Double(days) * 2 * 86_400)

        let current = shots.filter { $0.date >= currentStart }
        let previous = shots.filter { $0.date >= previousStart && $0.date < currentStart }
        guard !current.isEmpty, !previous.isEmpty else { return nil }

        let currentAvg = current.reduce(0) { $0 + $1.distanceFromCenter } / Double(current.count)
        let previousAvg = previous.reduce(0) { $0 + $1.distanceFromCenter } / Double(previous.count)
        guard previousAvg > 0 else { return nil }
        return (currentAvg - previousAvg) / previousAvg
    }

    func hitRateDelta(in range: DateRange, threshold: Double = 5) -> Double? {
        guard let days = range.days else { return nil }
        let now = Date()
        let currentStart = now.addingTimeInterval(-Double(days) * 86_400)
        let previousStart = now.addingTimeInterval(-Double(days) * 2 * 86_400)

        let current = shots.filter { $0.date >= currentStart }
        let previous = shots.filter { $0.date >= previousStart && $0.date < currentStart }
        guard !current.isEmpty, !previous.isEmpty else { return nil }

        let currentRate = Double(current.filter { $0.distanceFromCenter <= threshold }.count) / Double(current.count)
        let previousRate = Double(previous.filter { $0.distanceFromCenter <= threshold }.count) / Double(previous.count)
        guard previousRate > 0 else { return nil }
        return currentRate - previousRate
    }

    /// Daily mean group size, oldest first, for the trend chart.
    func groupSizeTrend(in range: DateRange) -> [TrendPoint] {
        let calendar = Calendar.current
        let subset = shots(in: range)
        let buckets = Dictionary(grouping: subset) { calendar.startOfDay(for: $0.date) }
        return buckets
            .map { day, shots in
                TrendPoint(
                    date: day,
                    value: shots.reduce(0) { $0 + $1.distanceFromCenter } / Double(shots.count)
                )
            }
            .sorted { $0.date < $1.date }
    }

    /// Share of shots per colour band, ordered centre → edge.
    func distribution(in range: DateRange) -> [RingShare] {
        let subset = shots(in: range)
        guard !subset.isEmpty else {
            return TargetRing.allCases.map { RingShare(ring: $0, share: 0) }
        }
        let counts = Dictionary(grouping: subset, by: \.ring).mapValues(\.count)
        return TargetRing.allCases.map { ring in
            RingShare(ring: ring, share: Double(counts[ring] ?? 0) / Double(subset.count))
        }
    }
}

struct TrendPoint: Identifiable, Hashable {
    var id: Date { date }
    let date: Date
    let value: Double
}

struct RingShare: Identifiable, Hashable {
    var id: String { ring.rawValue }
    let ring: TargetRing
    let share: Double
}

enum DateRange: String, CaseIterable, Identifiable {
    case week = "Last 7 Days"
    case month = "Last 30 Days"
    case quarter = "Last 90 Days"
    case all = "All Time"

    var id: String { rawValue }

    var days: Int? {
        switch self {
        case .week: return 7
        case .month: return 30
        case .quarter: return 90
        case .all: return nil
        }
    }

    var cutoff: Date? {
        guard let days else { return nil }
        return Date().addingTimeInterval(-Double(days) * 86_400)
    }
}
