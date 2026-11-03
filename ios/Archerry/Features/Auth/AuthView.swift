import AuthenticationServices
import SwiftUI

enum AuthMode: String, Identifiable {
    case signIn
    case createAccount

    var id: String { rawValue }
}

/// Signing in or creating an account, with Apple, Google or email. Optional:
/// "Not now" closes it and the app works the same.
struct AuthView: View {
    @Environment(AuthService.self) private var auth
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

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
            Form {
                Section {
                    VStack(spacing: 16) {
                        ArcherryLogo(size: 64)
                        Text(mode == .signIn
                             ? "Sign in to keep your sessions with your Archerry account. They stay on this phone."
                             : "Create an account to keep your sessions with it. They stay on this phone.")
                            .font(.subheadline)
                            .foregroundStyle(Palette.textSecondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)

                        SignInWithAppleButton(.continue) { request in
                            auth.prepareAppleRequest(request)
                        } onCompletion: { result in
                            Task { await auth.completeAppleSignIn(result) }
                        }
                        .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                        .frame(height: 50)
                        .clipShape(Capsule())
                        // The style is fixed when the button is made, so it is
                        // rebuilt when the appearance changes.
                        .id(colorScheme)
                        .disabled(auth.isWorking)

                        GoogleSignInButton {
                            focusedField = nil
                            Task { await auth.signInWithGoogle() }
                        }
                        .disabled(auth.isWorking)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 4, trailing: 0))
                }

                Section {
                    SegmentedControl(
                        options: [AuthMode.signIn, .createAccount],
                        title: { $0 == .signIn ? "Sign In" : "Create Account" },
                        selection: $mode
                    )
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                Section {
                    if mode == .createAccount {
                        TextField("First name", text: $firstName)
                            .textContentType(.givenName)
                            .textInputAutocapitalization(.words)
                            .focused($focusedField, equals: .firstName)
                            .submitLabel(.next)
                            .onSubmit { focusedField = .lastName }

                        TextField("Last name", text: $lastName)
                            .textContentType(.familyName)
                            .textInputAutocapitalization(.words)
                            .focused($focusedField, equals: .lastName)
                            .submitLabel(.next)
                            .onSubmit { focusedField = .email }
                    }

                    TextField("Email", text: $email)
                        .textContentType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                        .focused($focusedField, equals: .email)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .password }

                    SecureField("Password", text: $password)
                        .textContentType(mode == .signIn ? .password : .newPassword)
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
                        SecureField("Confirm password", text: $confirmPassword)
                            .textContentType(.newPassword)
                            .focused($focusedField, equals: .confirmPassword)
                            .submitLabel(.go)
                            .onSubmit(submitEmailForm)
                    }
                } footer: {
                    if let message = auth.errorMessage ?? auth.configurationMessage {
                        AuthMessage(text: message, isError: true)
                    } else if let message = auth.noticeMessage {
                        AuthMessage(text: message, isError: false)
                    }
                }

                Section {
                    PrimaryButton(title: mode == .signIn ? "Sign In" : "Create Account") {
                        submitEmailForm()
                    }
                    .disabled(auth.isWorking)
                    .overlay(alignment: .trailing) {
                        if auth.isWorking {
                            ProgressView()
                                .tint(Palette.onAccent)
                                .padding(.trailing, 20)
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())

                    if mode == .signIn {
                        Button("Forgot Password?") {
                            focusedField = nil
                            Task { await auth.sendPasswordReset(to: normalizedEmail) }
                        }
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                    }
                } footer: {
                    Text(LocalizedStringKey(
                        "By continuing, you agree to the [Terms of Use](\(LegalLinks.termsOfUse)) and Archerry’s [Privacy Policy](\(LegalLinks.privacyPolicy))."
                    ))
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(mode == .signIn ? "Sign In" : "Create Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Not Now") { dismiss() }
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
            .onDisappear { auth.clearMessages() }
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

/// "Continue with Google" drawn to Google's sign-in branding: the full-colour
/// G on a white button with a grey outline in light mode, on near-black
/// with a lighter outline in dark mode, matched in size to Apple's button.
struct GoogleSignInButton: View {
    var action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image("GoogleLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 18, height: 18)
                    .accessibilityHidden(true)
                Text("Continue with Google")
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(Color(hex: colorScheme == .dark ? 0xE3E3E3 : 0x1F1F1F))
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(Color(hex: colorScheme == .dark ? 0x131314 : 0xFFFFFF), in: Capsule())
            .overlay(
                Capsule().strokeBorder(Color(hex: colorScheme == .dark ? 0x8E918F : 0x747775), lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(PressableButtonStyle())
    }
}

/// A plain text field row. `systemImage` is kept for older call sites; the
/// row reads as a system form field without it.
struct AuthTextField: View {
    let title: String
    let systemImage: String
    @Binding var text: String
    let contentType: UITextContentType
    let isSecure: Bool

    var body: some View {
        Group {
            if isSecure {
                SecureField(title, text: $text)
            } else {
                TextField(title, text: $text)
            }
        }
        .textContentType(contentType)
        .frame(minHeight: 44)
    }
}

/// An error or confirmation from signing in, said in words and with a
/// symbol, not colour alone.
struct AuthMessage: View {
    let text: String
    let isError: Bool

    var body: some View {
        Label(text, systemImage: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
            .font(.footnote)
            .foregroundStyle(isError ? Palette.negative : Palette.positive)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
    }
}

#Preview {
    AuthView(mode: .signIn)
        .environment(AuthService())
}
