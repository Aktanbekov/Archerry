import SwiftUI

// MARK: - Buttons

/// The one action a screen exists for: a full-width prominent system button.
struct PrimaryButton: View {
    let title: String
    var icon: String?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ButtonLabel(title: title, icon: icon)
                .foregroundStyle(Palette.onAccent)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(Palette.accent)
    }
}

/// The second choice beside a primary button.
struct SecondaryButton: View {
    let title: String
    var icon: String?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ButtonLabel(title: title, icon: icon)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .tint(Palette.accent)
    }
}

private struct ButtonLabel: View {
    let title: String
    var icon: String?

    var body: some View {
        HStack(spacing: 8) {
            if let icon { Image(systemName: icon) }
            Text(title)
        }
        .font(.headline)
        .frame(maxWidth: .infinity, minHeight: 30)
    }
}

/// Dims a custom button while it is held, the way system plain buttons do.
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: - Segmented control

/// The system segmented picker.
struct SegmentedControl<Option: Hashable>: View {
    let options: [Option]
    let title: (Option) -> String
    @Binding var selection: Option

    var body: some View {
        Picker(selection: $selection) {
            ForEach(options, id: \.self) { option in
                Text(title(option)).tag(option)
            }
        } label: {
            EmptyView()
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

// MARK: - Progress

/// The system linear progress bar. `height` is kept for older call sites;
/// the bar is drawn at the system's own thickness.
struct ThinProgressBar: View {
    /// 0...1
    var value: Double
    var height: CGFloat = 6
    var tint: Color = Palette.accent

    var body: some View {
        ProgressView(value: max(0, min(1, value)))
            .progressViewStyle(.linear)
            .tint(tint)
    }
}

// MARK: - Badges

/// A short status laid over camera footage or video.
struct Pill: View {
    let text: String
    var systemImage: String?
    var background: Color = Color.black.opacity(0.55)
    var foreground: Color = .white

    var body: some View {
        HStack(spacing: 5) {
            if let systemImage { Image(systemName: systemImage).imageScale(.small) }
            Text(text)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(foreground)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(background, in: Capsule())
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
                .imageScale(.small)
            Text(formatted)
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(isGood ? Palette.positive : Palette.negative)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(value < 0 ? "Down" : "Up") \(formatted), \(isGood ? "better" : "worse")")
    }
}

// MARK: - Stat tiles

/// A measured value with its label. Use only for real values.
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
            } else if let caption {
                Text(caption)
                    .font(.footnote)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .frame(maxHeight: .infinity, alignment: .top)
        .card(fill: Palette.surface)
        .accessibilityElement(children: .combine)
    }
}

/// A measured value with how it changed, for the Insights screen.
struct InsightTile: View {
    let label: String
    let value: String
    var delta: DeltaLabel?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.subheadline)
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
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Section

/// A titled group: the title above, the content in one grouped card, like
/// a section of an inset-grouped list.
struct SectionCard<Content: View>: View {
    let title: String
    var trailing: AnyView?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Palette.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let trailing { trailing }
            }
            .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 14) {
                content
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
        }
    }
}
