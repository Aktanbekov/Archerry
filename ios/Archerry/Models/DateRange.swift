import Foundation

/// A window of recent days to look at, for range menus.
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

/// One value on a day, for the trend chart.
struct TrendPoint: Identifiable, Hashable {
    var id: Date { date }
    let date: Date
    let value: Double
}
