import SwiftUI

struct MyShotsView: View {
    @Environment(ShotStore.self) private var store
    @State private var range: DateRange = .all

    private var shots: [Shot] { store.shots(in: range) }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 10) {
                    header

                    if shots.isEmpty {
                        EmptyStateView(
                            icon: "target",
                            title: "No shots yet",
                            message: "Analyze a video from the Home tab and your shots will collect here."
                        )
                        .padding(.top, 40)
                    } else {
                        ForEach(shots) { shot in
                            NavigationLink(value: shot) {
                                ShotRow(shot: shot)
                            }
                            .buttonStyle(PressableButtonStyle())
                        }
                    }
                }
                .screenPadding()
                .padding(.bottom, 44)
            }
            .background(Palette.background)
            .scrollIndicators(.hidden)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Shot.self) { shot in
                ShotResultView(shot: shot)
            }
            .navigationDestination(for: TrajectoryRoute.self) { route in
                TrajectoryView(shot: route.shot)
            }
        }
    }

    private var header: some View {
        HStack {
            Text("My Shots")
                .font(.screenTitle)
                .foregroundStyle(Palette.textPrimary)
            Spacer()
            RangeMenu(range: $range)
        }
        .padding(.top, 8)
        .padding(.bottom, 6)
    }
}

struct ShotRow: View {
    let shot: Shot

    var body: some View {
        HStack(spacing: 14) {
            TargetThumbnail(hit: shot.unitPoint, size: 46)

            VStack(alignment: .leading, spacing: 3) {
                Text(Format.shotDate.string(from: shot.date))
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.textSecondary)
                Text(Format.distance(shot.distanceFromCenter))
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Palette.textPrimary)
                Text("\(Format.percent(shot.confidence)) confidence")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.textTertiary)
            }

            Spacer(minLength: 0)

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.textTertiary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

/// Range selector used on both History and Insights.
struct RangeMenu: View {
    @Binding var range: DateRange

    var body: some View {
        Menu {
            ForEach(DateRange.allCases) { option in
                Button {
                    range = option
                } label: {
                    if option == range {
                        Label(option.rawValue, systemImage: "checkmark")
                    } else {
                        Text(option.rawValue)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(range.rawValue)
                    .font(.system(size: 14, weight: .medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(Palette.textPrimary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Palette.surfaceElevated, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.stroke, lineWidth: 1))
        }
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Palette.textTertiary)
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Palette.textPrimary)
            Text(message)
                .font(.system(size: 14))
                .foregroundStyle(Palette.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}

#Preview {
    MyShotsView().environment(ShotStore())
}
