import SwiftUI

struct SettingsView: View {
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        ScrollView {
            VStack(spacing: Metrics.cardSpacing) {
                SectionCard(title: "Units") {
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
                }

                SectionCard(title: "About") {
                    VStack(spacing: 12) {
                        SummaryRow(label: "Version", value: appVersion)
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
