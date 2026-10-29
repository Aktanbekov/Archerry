import SwiftUI

/// The app's own tab bar: four destinations with a filled accent button in
/// the middle that starts an analysis, the way a create button sits in the
/// middle of the bar in Instagram or TikTok.
///
/// It replaces the system bar (hidden by `MainTabView`) because the system
/// one has no concept of an item that performs an action instead of
/// switching tabs.
struct ArcherryTabBar: View {
    @Binding var selection: AppTab
    var onAnalyze: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            destination(.home, icon: "house", selectedIcon: "house.fill", label: "Home")
            // clock.arrow.circlepath has no filled variant, so History leans on
            // colour alone to show selection.
            destination(
                .history,
                icon: "clock.arrow.circlepath",
                selectedIcon: "clock.arrow.circlepath",
                label: "History"
            )
            analyzeButton
            destination(.insights, icon: "chart.bar", selectedIcon: "chart.bar.fill", label: "Insights")
            destination(
                .profile,
                icon: "person.crop.circle",
                selectedIcon: "person.crop.circle.fill",
                label: "Profile"
            )
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule().strokeBorder(Palette.stroke, lineWidth: 1)
        )
        .shadow(color: Palette.tabShadow, radius: 18, y: 8)
        .padding(.horizontal, 16)
    }

    private func destination(
        _ tab: AppTab,
        icon: String,
        selectedIcon: String,
        label: String
    ) -> some View {
        let isSelected = selection == tab

        return Button {
            guard selection != tab else { return }
            selection = tab
        } label: {
            VStack(spacing: 3) {
                Image(systemName: isSelected ? selectedIcon : icon)
                    .font(.system(size: 19, weight: .medium))
                    .symbolVariant(.none)
                Text(label)
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(isSelected ? Palette.accent : Palette.textSecondary)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: isSelected)
    }

    private var analyzeButton: some View {
        Button(action: onAnalyze) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Palette.accent)
                    .frame(width: 50, height: 36)
                    .shadow(color: Palette.accent.opacity(0.4), radius: 10, y: 3)

                Image(systemName: "plus")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(Palette.onAccent)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel("Analyze a video")
    }
}

#Preview {
    ZStack(alignment: .bottom) {
        Palette.background.ignoresSafeArea()
        ArcherryTabBar(selection: .constant(.home)) {}
    }
}
