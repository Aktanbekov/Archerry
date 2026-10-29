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

    /// Diameter of the target face in centimetres.
    var faceSizeCM: Double {
        didSet { defaults.set(faceSizeCM, forKey: Keys.faceSize) }
    }

    var detectionSensitivity: Double {
        didSet { defaults.set(detectionSensitivity, forKey: Keys.sensitivity) }
    }

    var faceRadiusCM: Double { faceSizeCM / 2 }

    private let defaults: UserDefaults

    private enum Keys {
        static let units = "units"
        static let faceSize = "faceSize"
        static let sensitivity = "detectionSensitivity"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Keys.units: Units.metric.rawValue,
            Keys.faceSize: 40.0,
            Keys.sensitivity: 0.65
        ])
        units = Units(rawValue: defaults.string(forKey: Keys.units) ?? "") ?? .metric
        faceSizeCM = defaults.double(forKey: Keys.faceSize)
        detectionSensitivity = defaults.double(forKey: Keys.sensitivity)
    }
}

enum Units: String, CaseIterable, Identifiable {
    case metric = "Metric"
    case imperial = "Imperial"

    var id: String { rawValue }

    var distanceSuffix: String { self == .metric ? "cm" : "in" }
}
