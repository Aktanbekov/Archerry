import AuthenticationServices
import SwiftUI

/// Confirms and deletes the signed-in account. Firebase needs a fresh
/// sign-in before it deletes a user, so the archer confirms by signing in
/// again the way they first did, and the account is deleted straight after.
struct DeleteAccountView: View {
    @Environment(AuthService.self) private var auth
    @Environment(ProfileSessionStore.self) private var sessionStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("This permanently deletes your Archerry account, your profile, and the sessions saved in Archerry on this phone. Videos in your Photos library are not touched. This can't be undone.")
                        .foregroundStyle(Palette.textPrimary)
                }

                confirmation
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Delete Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(auth.isWorking)
                }
            }
        }
        .interactiveDismissDisabled(auth.isWorking)
        .onAppear { auth.clearMessages() }
        .onDisappear { auth.clearMessages() }
    }

    @ViewBuilder
    private var confirmation: some View {
        switch auth.user?.provider {
        case .google:
            Section {
                deleteButton(title: "Confirm with Google") {
                    await auth.deleteGoogleAccount()
                }
            } header: {
                Text("Sign in with Google again to confirm.")
            } footer: {
                errorFooter
            }

        case .apple:
            Section {
                SignInWithAppleButton(.continue) { request in
                    auth.prepareAppleRequest(request)
                } onCompletion: { result in
                    delete { await auth.deleteAppleAccount(result) }
                }
                .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                .frame(height: 50)
                .clipShape(Capsule())
                .id(colorScheme)
                .disabled(auth.isWorking)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } header: {
                Text("Sign in with Apple again to confirm.")
            } footer: {
                errorFooter
            }

        default:
            Section {
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .submitLabel(.done)
            } header: {
                Text("Enter your password to confirm.")
            } footer: {
                errorFooter
            }

            Section {
                deleteButton(title: "Delete Account") {
                    await auth.deleteEmailAccount(password: password)
                }
                .disabled(password.isEmpty)
            }
        }
    }

    @ViewBuilder
    private var errorFooter: some View {
        if let message = auth.errorMessage {
            AuthMessage(text: message, isError: true)
        }
    }

    private func deleteButton(title: String, action: @escaping () async -> Bool) -> some View {
        Button(role: .destructive) {
            delete(action)
        } label: {
            HStack {
                Spacer()
                if auth.isWorking {
                    ProgressView()
                } else {
                    Text(title).fontWeight(.semibold)
                }
                Spacer()
            }
        }
        .disabled(auth.isWorking)
    }

    /// The account's id is read before deleting, because deleting signs the
    /// archer out and the session store forgets whose sessions it holds.
    private func delete(_ action: @escaping () async -> Bool) {
        guard let id = auth.user?.id else { return }
        Task {
            if await action() {
                sessionStore.deleteSessions(ofUser: id)
                dismiss()
            }
        }
    }
}

#Preview {
    DeleteAccountView()
        .environment(AuthService())
        .environment(ProfileSessionStore())
}
