import SwiftUI
import UIKit

// MARK: - Palette

/// The app's colours: system semantic colours for everything but the one
/// green accent, so screens follow light and dark mode, Increase Contrast
/// and the system's own surfaces. See DESIGN.md.
enum Palette {
    static let uiBackground = UIColor.systemGroupedBackground
    static let uiTextPrimary = UIColor.label
    static let uiStroke = UIColor.separator

    static let background = Color(uiColor: .systemGroupedBackground)
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    static let surfaceElevated = Color(uiColor: .tertiarySystemFill)
    static let segmentTrack = Color(uiColor: .tertiarySystemFill)
    static let stroke = Color(uiColor: .separator)

    static let accent = adaptive(light: 0x167A4A, dark: 0x5BE59A)
    static let accentDim = adaptive(light: 0x0D6A3F, dark: 0x2E7D57)
    static let onAccent = adaptive(light: 0xFFFFFF, dark: 0x000000)
    /// Bright mint remains readable over camera and video footage.
    static let mediaAccent = Color(hex: 0x5BE59A)

    static let textPrimary = Color(uiColor: .label)
    static let textSecondary = Color(uiColor: .secondaryLabel)
    /// Same as secondary: tertiary label colour is too faint for text that
    /// carries information.
    static let textTertiary = Color(uiColor: .secondaryLabel)

    static let positive = accent
    static let negative = Color(uiColor: .systemRed)

    /// Backdrop of drawn scenes such as the trajectory view.
    static let sceneTop = adaptive(light: 0xE7EFE9, dark: 0x111318)
    static let sceneBottom = adaptive(light: 0xF4F7F2, dark: 0x0A0B0D)
    static let sceneGrid = Color(uiColor: adaptiveUI(
        light: 0x17211B, dark: 0xFFFFFF, lightAlpha: 0.13, darkAlpha: 0.10
    ))
    /// No longer drawn: the system tab bar has its own shadow.
    static let tabShadow = Color.clear

    // World Archery target face colours, centre → edge. Only on target faces.
    static let ringGold = Color(hex: 0xF7CE46)
    static let ringRed = Color(hex: 0xE4483F)
    static let ringBlue = Color(hex: 0x3E8EDE)
    static let ringBlack = Color(hex: 0x1B1C1E)
    static let ringWhite = Color(hex: 0xEDEDED)

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: adaptiveUI(light: light, dark: dark))
    }

    private static func adaptiveUI(
        light: UInt32, dark: UInt32,
        lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1
    ) -> UIColor {
        UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return UIColor(hex: dark, alpha: darkAlpha)
            }
            return UIColor(hex: light, alpha: lightAlpha)
        }
    }
}

private extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}

// MARK: - Metrics

enum Metrics {
    /// Matches the corner of a system inset-grouped list cell.
    static let cardRadius: CGFloat = 22
    static let tileRadius: CGFloat = 12
    static let screenPadding: CGFloat = 16
    static let cardSpacing: CGFloat = 12
}

// MARK: - Typography

/// Text styles only, so every size follows Dynamic Type.
extension Font {
    /// Prefer the navigation bar's large title to drawing this yourself.
    static let screenTitle = Font.largeTitle.bold()
    static let cardTitle = Font.headline
    static let cardSubtitle = Font.subheadline
    static let statValue = Font.system(.title2, design: .rounded, weight: .semibold).monospacedDigit()
    static let statValueLarge = Font.system(.title, design: .rounded, weight: .semibold).monospacedDigit()
    static let statLabel = Font.footnote
}

// MARK: - Card container

/// A group of related content on a grouped background, drawn like a
/// system inset-grouped section: no border, no shadow.
struct CardBackground: ViewModifier {
    var fill: Color = Palette.surface
    var radius: CGFloat = Metrics.cardRadius

    func body(content: Content) -> some View {
        content
            .background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

extension View {
    func card(fill: Color = Palette.surface, radius: CGFloat = Metrics.cardRadius) -> some View {
        modifier(CardBackground(fill: fill, radius: radius))
    }

    /// Standard horizontal gutter for screen content.
    func screenPadding() -> some View {
        padding(.horizontal, Metrics.screenPadding)
    }
}

// MARK: - System settings

enum SystemSettings {
    /// Opens this app's page in the Settings app, where camera and photo
    /// access are changed.
    @MainActor
    static func open() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
