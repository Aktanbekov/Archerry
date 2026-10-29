import SwiftUI

struct SettingsView: View {
    @AppStorage("hasOnboarded") private var hasOnboarded = true
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        ScrollView {
            VStack(spacing: Metrics.cardSpacing) {
                SectionCard(title: "Detection") {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Sensitivity")
                                    .font(.system(size: 15))
                                    .foregroundStyle(Palette.textSecondary)
                                Spacer()
                                Text(settings.detectionSensitivity.formatted(.percent.precision(.fractionLength(0))))
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Palette.textPrimary)
                                    .monospacedDigit()
                            }
                            Slider(value: $settings.detectionSensitivity, in: 0.2...1)
                                .tint(Palette.accent)
                            Text("The camera finds your arrows. The sound of the release confirms the ones it barely saw. Higher sensitivity hears quieter releases, but more other sharp sounds too.")
                                .font(.system(size: 12))
                                .foregroundStyle(Palette.textTertiary)
                        }
                    }
                }

                SectionCard(title: "Target") {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Text("Units")
                                .font(.system(size: 15))
                                .foregroundStyle(Palette.textSecondary)
                            Spacer()
                            Picker("Units", selection: $settings.units) {
                                ForEach(Units.allCases) { unit in
                                    Text(unit.rawValue).tag(unit)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 180)
                        }

                        Divider().overlay(Palette.stroke)

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Face size")
                                    .font(.system(size: 15))
                                    .foregroundStyle(Palette.textSecondary)
                                Spacer()
                                Text("\(Int(settings.faceSizeCM)) cm")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Palette.textPrimary)
                                    .monospacedDigit()
                            }
                            Slider(value: $settings.faceSizeCM, in: 20...122, step: 2)
                                .tint(Palette.accent)
                        }
                    }
                }

                SectionCard(title: "About") {
                    VStack(spacing: 12) {
                        SummaryRow(label: "Version", value: appVersion)
                        SummaryRow(label: "Shot detection", value: "On-device, by camera")
                        Divider().overlay(Palette.stroke)
                        Link(destination: LegalLinks.privacyPolicy) {
                            HStack {
                                Text("Privacy Policy")
                                    .font(.system(size: 15))
                                    .foregroundStyle(Palette.accent)
                                Spacer()
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Palette.accent)
                            }
                        }
                        Divider().overlay(Palette.stroke)
                        Button {
                            hasOnboarded = false
                        } label: {
                            HStack {
                                Text("Show welcome screen again")
                                    .font(.system(size: 15))
                                    .foregroundStyle(Palette.accent)
                                Spacer()
                                Image(systemName: "arrow.uturn.backward")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Palette.accent)
                            }
                        }
                    }
                }
            }
            .screenPadding()
            .padding(.vertical, 12)
        }
        .background(Palette.background)
        .scrollIndicators(.hidden)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}


#Preview {
    NavigationStack { SettingsView() }
}
