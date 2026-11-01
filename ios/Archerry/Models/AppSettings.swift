import Foundation
import Observation

/// User preferences, persisted to `UserDefaults`. Observation means any view
/// that reads one of these while building its body redraws when it changes,
/// including through helpers such as `Format`.
@Observable
final class AppSettings {
    static let shared = AppSettings()

    var units: Units {
        didSet { defaults.set(units.rawValue, forKey: Keys.units) }
    }

    private let defaults: UserDefaults

    private enum Keys {
        static let units = "units"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [Keys.units: Units.metric.rawValue])
        units = Units(rawValue: defaults.string(forKey: Keys.units) ?? "") ?? .metric
    }
}

enum Units: String, CaseIterable, Identifiable {
    case metric = "Metric"
    case imperial = "Imperial"

    var id: String { rawValue }

    var distanceSuffix: String { self == .metric ? "cm" : "in" }
}
