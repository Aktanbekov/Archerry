import SwiftUI

// MARK: - Buttons

struct PrimaryButton: View {
    let title: String
    var icon: String?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon) }
                Text(title)
            }
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Palette.onAccent)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(Palette.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
    }
}

struct SecondaryButton: View {
    let title: String
    var icon: String?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon) }
                Text(title)
            }
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Palette.textPrimary)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(Palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Palette.stroke, lineWidth: 1)
            )
        }
        .buttonStyle(PressableButtonStyle())
    }
}

struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: - Segmented control

struct SegmentedControl<Option: Hashable>: View {
    let options: [Option]
    let title: (Option) -> String
    @Binding var selection: Option

    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.self) { option in
                let isSelected = option == selection
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        selection = option
                    }
                } label: {
                    Text(title(option))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isSelected ? Palette.textPrimary : Palette.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Palette.surfaceElevated)
                                    .matchedGeometryEffect(id: "segment", in: namespace)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Palette.segmentTrack, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}

// MARK: - Progress

struct ThinProgressBar: View {
    /// 0...1
    var value: Double
    var height: CGFloat = 6
    var tint: Color = Palette.accent

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.textPrimary.opacity(0.1))
                Capsule()
                    .fill(tint)
                    .frame(width: max(0, min(1, value)) * geo.size.width)
            }
        }
        .frame(height: height)
    }
}

// MARK: - Badges

struct Pill: View {
    let text: String
    var systemImage: String?
    var background: Color = Color.black.opacity(0.55)
    var foreground: Color = .white

    var body: some View {
        HStack(spacing: 5) {
            if let systemImage { Image(systemName: systemImage).font(.system(size: 11, weight: .semibold)) }
            Text(text).font(.system(size: 13, weight: .semibold))
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(background, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
    }
}

struct DeltaLabel: View {
    /// Signed change. `lowerIsBetter` flips which direction is painted green.
    var value: Double
    var lowerIsBetter: Bool
    var formatted: String

    private var isGood: Bool { lowerIsBetter ? value < 0 : value > 0 }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: value < 0 ? "arrow.down" : "arrow.up")
                .font(.system(size: 11, weight: .bold))
            Text(formatted)
                .font(.system(size: 13, weight: .semibold))
        }
        .foregroundStyle(isGood ? Palette.positive : Palette.negative)
    }
}

// MARK: - Stat tiles

/// Small tile used in rows of two or three under a hero visual.
struct StatTile: View {
    let label: String
    let value: String
    var caption: String?
    var progress: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Reserve two lines so tiles in a row keep their values aligned.
            Text(label)
                .font(.statLabel)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(2, reservesSpace: true)
                .fixedSize(horizontal: false, vertical: true)
            Text(value)
                .font(.statValue)
                .foregroundStyle(Palette.textPrimary)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            if let progress {
                ThinProgressBar(value: progress)
                    .padding(.top, 6)
                    .padding(.bottom, 2)
            } else {
                Text(caption ?? " ")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .frame(maxHeight: .infinity, alignment: .top)
        .card(fill: Palette.surface)
    }
}

/// Larger tile used on the Insights screen, with a trend delta.
struct InsightTile: View {
    let label: String
    let value: String
    var delta: DeltaLabel?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 13))
                .foregroundStyle(Palette.textSecondary)
            Text(value)
                .font(.statValueLarge)
                .foregroundStyle(Palette.textPrimary)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            if let delta { delta }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .card()
    }
}

// MARK: - Section header

struct SectionCard<Content: View>: View {
    let title: String
    var trailing: AnyView?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)
                Spacer()
                if let trailing { trailing }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}
