import ArrowEngine
import Foundation

enum Format {
    /// Formats a centimetre measurement in whichever unit the archer picked.
    static func distance(_ valueCM: Double, signed: Bool = false) -> String {
        let settings = AppSettings.shared
        let value = settings.units == .imperial ? valueCM / 2.54 : valueCM
        let text = abs(value).formatted(.number.precision(.fractionLength(1)))
        let suffix = settings.units.distanceSuffix
        guard signed else { return "\(text) \(suffix)" }
        return "\(value < 0 ? "-" : "+")\(text) \(suffix)"
    }

    static func seconds(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(2)))) s"
    }

    static func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    static let shotDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, yyyy h:mm a"
        return formatter
    }()

    static func horizontalCaption(_ value: Double) -> String {
        if abs(value) < 0.05 { return "Centred" }
        return value > 0 ? "Right" : "Left"
    }

    static func verticalCaption(_ value: Double) -> String {
        if abs(value) < 0.05 { return "Level" }
        return value > 0 ? "High" : "Low"
    }

    /// Which way to move the sight: "Down · Right", "Up", or "Centred".
    static func sightMove(_ group: SessionGroup) -> String {
        guard group.center != nil else { return "—" }
        let moves = [
            group.vertical.map { $0 == .up ? "Up" : "Down" },
            group.horizontal.map { $0 == .right ? "Right" : "Left" },
        ].compactMap { $0 }
        return moves.isEmpty ? "Centred" : moves.joined(separator: " · ")
    }

    /// Where the group sits on the face: "3.2 cm low, 1.5 cm right".
    static func groupOffset(_ group: SessionGroup) -> String {
        guard let center = group.center else { return "No hits" }
        let parts = [
            group.vertical.map { "\(distance(abs(center.y))) \($0 == .up ? "high" : "low")" },
            group.horizontal.map { "\(distance(abs(center.x))) \($0 == .right ? "right" : "left")" },
        ].compactMap { $0 }
        return parts.isEmpty ? "Group on centre" : parts.joined(separator: ", ")
    }
}
