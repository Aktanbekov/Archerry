import SwiftUI
import UIKit

// MARK: - Palette

enum Palette {
    /// Dynamic UIKit colours also keep navigation bars in sync with changes
    /// to the phone's Appearance setting while the app is open.
    static let uiBackground = adaptiveUI(light: 0xF5F7F4, dark: 0x08090A)
    static let uiTextPrimary = adaptiveUI(light: 0x17211B, dark: 0xFFFFFF)
    static let uiStroke = adaptiveUI(light: 0x17211B, dark: 0xFFFFFF, lightAlpha: 0.10, darkAlpha: 0.07)

    static let background = Color(uiColor: uiBackground)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x17181B)
    static let surfaceElevated = adaptive(light: 0xEDF1ED, dark: 0x222429)
    static let segmentTrack = adaptive(light: 0xDFE7E0, dark: 0x111214)
    static let stroke = Color(uiColor: uiStroke)

    static let accent = adaptive(light: 0x167A4A, dark: 0x5BE59A)
    static let accentDim = adaptive(light: 0x0D6A3F, dark: 0x2E7D57)
    static let onAccent = adaptive(light: 0xFFFFFF, dark: 0x000000)
    /// Bright mint remains readable over camera and video footage.
    static let mediaAccent = Color(hex: 0x5BE59A)

    static let textPrimary = Color(uiColor: uiTextPrimary)
    static let textSecondary = adaptive(light: 0x526158, dark: 0x9B9BA1)
    static let textTertiary = adaptive(light: 0x68766C, dark: 0x6A6A70)

    static let positive = adaptive(light: 0x167A4A, dark: 0x5BE59A)
    static let negative = adaptive(light: 0xBB3445, dark: 0xFF6B6B)

    static let sceneTop = adaptive(light: 0xE7EFE9, dark: 0x111318)
    static let sceneBottom = adaptive(light: 0xF4F7F2, dark: 0x0A0B0D)
    static let sceneGrid = Color(uiColor: adaptiveUI(
        light: 0x17211B, dark: 0xFFFFFF, lightAlpha: 0.13, darkAlpha: 0.10
    ))
    static let tabShadow = Color(uiColor: adaptiveUI(
        light: 0x000000, dark: 0x000000, lightAlpha: 0.14, darkAlpha: 0.45
    ))

    // World Archery target face colours, centre → edge.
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
    static let cardRadius: CGFloat = 16
    static let tileRadius: CGFloat = 12
    static let screenPadding: CGFloat = 20
    static let cardSpacing: CGFloat = 12
}

// MARK: - Typography

extension Font {
    static let screenTitle = Font.system(size: 30, weight: .bold)
    static let cardTitle = Font.system(size: 17, weight: .semibold)
    static let cardSubtitle = Font.system(size: 14, weight: .regular)
    static let statValue = Font.system(size: 26, weight: .bold, design: .rounded)
    static let statValueLarge = Font.system(size: 32, weight: .bold, design: .rounded)
    static let statLabel = Font.system(size: 12, weight: .medium)
}

// MARK: - Card container

struct CardBackground: ViewModifier {
    var fill: Color = Palette.surface
    var radius: CGFloat = Metrics.cardRadius

    func body(content: Content) -> some View {
        content
            .background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Palette.stroke, lineWidth: 1)
            )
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
