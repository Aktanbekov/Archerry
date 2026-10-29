import AuthenticationServices
import SwiftUI

enum AuthMode: String, Identifiable {
    case signIn
    case createAccount

    var id: String { rawValue }
}

struct AuthView: View {
    @Environment(AuthService.self) private var auth
    @Environment(\.dismiss) private var dismiss

    @State private var mode: AuthMode
    @State private var firstName = ""
    @State private var lastName = ""
    @State private var email = ""
    @State private var password = ""
    @State private var confirmPassword = ""
    @FocusState private var focusedField: Field?

    init(mode: AuthMode) {
        _mode = State(initialValue: mode)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    ArcherryLogo(size: 88)
                        .padding(.top, 18)

                    VStack(spacing: 7) {
                        Text(mode == .signIn ? "Welcome back" : "Create your account")
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(Palette.textPrimary)

                        Text(mode == .signIn
                             ? "Sign in to keep your shots and progress together."
                             : "Save your analysis and access it across devices.")
                            .font(.system(size: 15))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(Palette.textSecondary)
                    }

                    SegmentedControl(
                        options: [AuthMode.signIn, .createAccount],
                        title: { $0 == .signIn ? "Sign In" : "Create Account" },
                        selection: $mode
                    )

                    VStack(spacing: 12) {
                        if mode == .createAccount {
                            AuthTextField(
                                title: "First name",
                                systemImage: "person",
                                text: $firstName,
                                contentType: .givenName,
                                isSecure: false
                            )
                            .textInputAutocapitalization(.words)
                            .focused($focusedField, equals: .firstName)
                            .submitLabel(.next)
                            .onSubmit { focusedField = .lastName }

                            AuthTextField(
                                title: "Last name",
                                systemImage: "person",
                                text: $lastName,
                                contentType: .familyName,
                                isSecure: false
                            )
                            .textInputAutocapitalization(.words)
                            .focused($focusedField, equals: .lastName)
                            .submitLabel(.next)
                            .onSubmit { focusedField = .email }
                        }

                        AuthTextField(
                            title: "Email",
                            systemImage: "envelope",
                            text: $email,
                            contentType: .emailAddress,
                            isSecure: false
                        )
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)
                        .focused($focusedField, equals: .email)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .password }

                        AuthTextField(
                            title: "Password",
                            systemImage: "lock",
                            text: $password,
                            contentType: mode == .signIn ? .password : .newPassword,
                            isSecure: true
                        )
                        .focused($focusedField, equals: .password)
                        .submitLabel(mode == .signIn ? .go : .next)
                        .onSubmit {
                            if mode == .signIn {
                                submitEmailForm()
                            } else {
                                focusedField = .confirmPassword
                            }
                        }

                        if mode == .createAccount {
                            AuthTextField(
                                title: "Confirm password",
                                systemImage: "lock.fill",
                                text: $confirmPassword,
                                contentType: .newPassword,
                                isSecure: true
                            )
                            .focused($focusedField, equals: .confirmPassword)
                            .submitLabel(.go)
                            .onSubmit(submitEmailForm)
                        }
                    }

                    if mode == .signIn {
                        Button("Forgot password?") {
                            focusedField = nil
                            Task { await auth.sendPasswordReset(to: normalizedEmail) }
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }

                    if let message = auth.errorMessage ?? auth.configurationMessage {
                        AuthMessage(text: message, isError: true)
                    } else if let message = auth.noticeMessage {
                        AuthMessage(text: message, isError: false)
                    }

                    Button(action: submitEmailForm) {
                        Group {
                            if auth.isWorking {
                                ProgressView().tint(.black)
                            } else {
                                Text(mode == .signIn ? "Sign In" : "Create Account")
                            }
                        }
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Palette.onAccent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(Palette.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(auth.isWorking)

                    HStack(spacing: 12) {
                        Rectangle().fill(Palette.stroke).frame(height: 1)
                        Text("OR")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.textTertiary)
                        Rectangle().fill(Palette.stroke).frame(height: 1)
                    }

                    VStack(spacing: 12) {
                        Button {
                            focusedField = nil
                            Task { await auth.signInWithGoogle() }
                        } label: {
                            HStack(spacing: 10) {
                                Text("G")
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundStyle(Color(hex: 0x4285F4))
                                Text("Continue with Google")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(Palette.textPrimary)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 52)
                            .background(Palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Palette.stroke, lineWidth: 1)
                            )
                        }
                        .buttonStyle(PressableButtonStyle())
                        .disabled(auth.isWorking)

                        SignInWithAppleButton(.continue) { request in
                            auth.prepareAppleRequest(request)
                        } onCompletion: { result in
                            Task { await auth.completeAppleSignIn(result) }
                        }
                        .signInWithAppleButtonStyle(.white)
                        .frame(height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .disabled(auth.isWorking)
                    }

                    Text(LocalizedStringKey(
                        "By continuing, you agree to the [Terms of Use](\(LegalLinks.termsOfUse)) and Archerry’s [Privacy Policy](\(LegalLinks.privacyPolicy))."
                    ))
                        .font(.system(size: 12))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Palette.textTertiary)
                        .tint(Palette.accent)
                        .padding(.bottom, 24)
                }
                .screenPadding()
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Palette.background.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Palette.textPrimary)
                            .frame(width: 34, height: 34)
                            .background(Palette.surfaceElevated, in: Circle())
                    }
                }
            }
            .onChange(of: mode) {
                auth.clearMessages()
                password = ""
                confirmPassword = ""
            }
            .onChange(of: auth.isAuthenticated) {
                if auth.isAuthenticated { dismiss() }
            }
        }
    }

    private var normalizedEmail: String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func submitEmailForm() {
        focusedField = nil
        auth.clearMessages()

        guard normalizedEmail.contains("@") else {
            auth.errorMessage = "Enter a valid email address."
            return
        }
        guard password.count >= 6 else {
            auth.errorMessage = "Password must contain at least 6 characters."
            return
        }
        if mode == .createAccount, password != confirmPassword {
            auth.errorMessage = "Passwords do not match."
            return
        }
        if mode == .createAccount,
           (firstName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            lastName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            auth.errorMessage = "Enter your first and last name."
            return
        }

        Task {
            if mode == .signIn {
                await auth.signIn(email: normalizedEmail, password: password)
            } else {
                await auth.createAccount(
                    email: normalizedEmail,
                    password: password,
                    firstName: firstName.trimmingCharacters(in: .whitespacesAndNewlines),
                    lastName: lastName.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
        }
    }

    private enum Field {
        case firstName, lastName, email, password, confirmPassword
    }
}

struct AuthTextField: View {
    let title: String
    let systemImage: String
    @Binding var text: String
    let contentType: UITextContentType
    let isSecure: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Palette.textSecondary)
                .frame(width: 20)

            Group {
                if isSecure {
                    SecureField(title, text: $text)
                } else {
                    TextField(title, text: $text)
                }
            }
            .textContentType(contentType)
            .font(.system(size: 16))
            .foregroundStyle(Palette.textPrimary)
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Palette.stroke, lineWidth: 1)
        )
    }
}

struct AuthMessage: View {
    let text: String
    let isError: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
            Text(text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 13))
        .foregroundStyle(isError ? Palette.negative : Palette.positive)
        .padding(12)
        .background(
            (isError ? Palette.negative : Palette.positive).opacity(0.1),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }
}

#Preview {
    AuthView(mode: .signIn)
        .environment(AuthService())
}
