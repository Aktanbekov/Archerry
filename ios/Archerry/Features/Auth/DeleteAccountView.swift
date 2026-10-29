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
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Image(systemName: "person.crop.circle.badge.xmark")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(Palette.negative)
                        .padding(.top, 12)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Delete your account?")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(Palette.textPrimary)
                        Text("This permanently deletes your Archerry account, your profile, and the sessions saved in Archerry on this phone. Videos in your Photos library are not touched. This can't be undone.")
                            .font(.system(size: 15))
                            .foregroundStyle(Palette.textSecondary)
                    }

                    confirmation

                    if let message = auth.errorMessage {
                        AuthMessage(text: message, isError: true)
                    }
                }
                .screenPadding()
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Palette.background.ignoresSafeArea())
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
            prompt("Sign in with Google again to confirm.")
            deleteButton(title: "Confirm with Google") {
                await auth.deleteGoogleAccount()
            }

        case .apple:
            prompt("Sign in with Apple again to confirm.")
            SignInWithAppleButton(.continue) { request in
                auth.prepareAppleRequest(request)
            } onCompletion: { result in
                delete { await auth.deleteAppleAccount(result) }
            }
            .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
            .frame(height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .disabled(auth.isWorking)

        default:
            prompt("Enter your password to confirm.")
            AuthTextField(
                title: "Password",
                systemImage: "lock",
                text: $password,
                contentType: .password,
                isSecure: true
            )
            .submitLabel(.done)
            deleteButton(title: "Delete Account") {
                await auth.deleteEmailAccount(password: password)
            }
            .disabled(password.isEmpty)
        }
    }

    private func prompt(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Palette.textPrimary)
    }

    private func deleteButton(title: String, action: @escaping () async -> Bool) -> some View {
        Button {
            delete(action)
        } label: {
            Group {
                if auth.isWorking {
                    ProgressView().tint(.white)
                } else {
                    Text(title)
                }
            }
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(Palette.negative, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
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
