import ArrowEngine
import AVKit
import Photos
import SwiftUI

/// Account, equipment and app settings, as a system grouped list. Sessions
/// live in My Shots.
struct ProfileView: View {
    @Environment(AuthService.self) private var auth
    @AppStorage("bowStyle") private var bowStyle = BowStyle.recurve.rawValue
    @State private var storedName: String?
    @State private var isConfirmingSignOut = false
    @State private var isDeletingAccount = false
    @State private var authMode: AuthMode?

    var body: some View {
        NavigationStack {
            List {
                accountSection

                Section("Equipment") {
                    Picker("Bow Style", selection: $bowStyle) {
                        ForEach(BowStyle.allCases) { style in
                            Text(style.rawValue).tag(style.rawValue)
                        }
                    }
                }

                Section {
                    NavigationLink("Settings") { SettingsView() }
                }

                Section("About") {
                    Link(destination: LegalLinks.privacyPolicy) {
                        HStack {
                            Text("Privacy Policy")
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                    }
                    LabeledContent("Version", value: Self.appVersion)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Profile")
        }
        .confirmationDialog(
            "Sign out of Archerry?",
            isPresented: $isConfirmingSignOut,
            titleVisibility: .visible
        ) {
            Button("Sign Out", role: .destructive) { auth.signOut() }
        } message: {
            Text("Sessions saved with this account stay on this phone and come back when you sign in again.")
        }
        .sheet(isPresented: $isDeletingAccount) {
            DeleteAccountView()
        }
        .sheet(item: $authMode) { mode in
            AuthView(mode: mode)
        }
        .task(id: auth.user?.id) {
            storedName = nil
            guard let id = auth.user?.id else { return }
            if let profile = try? await UserProfileStore.profile(for: id),
               auth.user?.id == id {
                storedName = profile.name
            }
        }
    }

    @ViewBuilder
    private var accountSection: some View {
        if let user = auth.user {
            Section("Account") {
                HStack(spacing: 12) {
                    Monogram(initials: initials)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(accountName)
                            .font(.headline)
                        if let email = user.email, email != accountName {
                            Text(email)
                                .font(.subheadline)
                                .foregroundStyle(Palette.textSecondary)
                        }
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)

                LabeledContent("Signed In With", value: user.providerName)

                Button("Sign Out") { isConfirmingSignOut = true }

                Button("Delete Account", role: .destructive) { isDeletingAccount = true }
            }
        } else {
            Section {
                Button("Sign In or Create Account") { authMode = .signIn }
            } header: {
                Text("Account")
            } footer: {
                Text("Archerry works without an account. Your sessions stay on this phone either way.")
            }
        }
    }

    private var initials: String {
        let parts = accountName.split(separator: " ").prefix(2)
        let letters = parts.compactMap { $0.first.map(String.init) }
        return letters.isEmpty ? "?" : letters.joined().uppercased()
    }

    private var accountName: String {
        for name in [auth.user?.displayName, storedName] {
            if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return name
            }
        }
        return auth.user?.email ?? "Signed in"
    }

    static var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}

/// The account's initials in a circle, as Contacts shows a person.
private struct Monogram: View {
    let initials: String
    @ScaledMetric(relativeTo: .headline) private var size: CGFloat = 44

    var body: some View {
        Text(initials)
            .font(.headline)
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color(uiColor: .systemGray), in: Circle())
            .accessibilityHidden(true)
    }
}

enum BowStyle: String, CaseIterable, Identifiable {
    case recurve = "Recurve"
    case compound = "Compound"
    case barebow = "Barebow"
    case traditional = "Traditional"

    var id: String { rawValue }
}

#Preview {
    ProfileView()
        .environment(ProfileSessionStore())
        .environment(AuthService())
}
