import AuthenticationServices
import CryptoKit
import FirebaseAuth
import FirebaseCore
import Foundation
import GoogleSignIn
import Observation
import UIKit

struct AuthenticatedUser: Equatable {
    enum Provider {
        case email, google, apple, other
    }

    let id: String
    let email: String?
    let displayName: String?
    let provider: Provider

    init(firebaseUser: FirebaseAuth.User) {
        id = firebaseUser.uid
        email = firebaseUser.email
        displayName = firebaseUser.displayName

        let providerID = firebaseUser.providerData.first?.providerID
        switch providerID {
        case GoogleAuthProviderID:
            provider = .google
        case "apple.com":
            provider = .apple
        case EmailAuthProviderID:
            provider = .email
        default:
            provider = .other
        }
    }

    var providerName: String {
        switch provider {
        case .email: return "Email"
        case .google: return "Google"
        case .apple: return "Apple"
        case .other: return "Firebase"
        }
    }
}

enum FirebaseBootstrap {
    static func configureIfAvailable() {
        guard FirebaseApp.app() == nil,
              let path = Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist"),
              let options = FirebaseOptions(contentsOfFile: path)
        else { return }

        FirebaseApp.configure(options: options)
    }

    static var isConfigured: Bool {
        FirebaseApp.app() != nil
    }
}

@MainActor
@Observable
final class AuthService {
    private(set) var user: AuthenticatedUser?
    private(set) var isReady = false
    private(set) var isWorking = false
    private(set) var configurationMessage: String?
    var errorMessage: String?
    var noticeMessage: String?

    private var authStateHandle: AuthStateDidChangeListenerHandle?
    private var currentAppleNonce: String?
    private var hasStarted = false

    var isAuthenticated: Bool { user != nil }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true

        guard FirebaseBootstrap.isConfigured else {
            configurationMessage = "Add GoogleService-Info.plist to Archerry/Resources, then enable Email/Password, Google, and Apple in Firebase Authentication."
            isReady = true
            return
        }

        authStateHandle = Auth.auth().addStateDidChangeListener { [weak self] _, firebaseUser in
            Task { @MainActor in
                self?.user = firebaseUser.map(AuthenticatedUser.init(firebaseUser:))
                self?.isReady = true
            }
        }
    }

    func signIn(email: String, password: String) async {
        guard validateConfiguration() else { return }
        await perform {
            let result = try await Auth.auth().signIn(withEmail: email, password: password)
            await self.syncProfile(result.user)
        }
    }

    func createAccount(email: String, password: String, firstName: String, lastName: String) async {
        guard validateConfiguration() else { return }
        await perform {
            let result = try await Auth.auth().createUser(withEmail: email, password: password)
            let change = result.user.createProfileChangeRequest()
            change.displayName = "\(firstName) \(lastName)"
            try await change.commitChanges()
            self.user = AuthenticatedUser(firebaseUser: result.user)
            await self.syncProfile(result.user)
        }
    }

    func sendPasswordReset(to email: String) async {
        guard validateConfiguration() else { return }
        guard !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "Enter your email address first."
            return
        }

        await perform(successMessage: "Password reset email sent.") {
            try await Auth.auth().sendPasswordReset(withEmail: email)
        }
    }

    func signInWithGoogle() async {
        guard validateConfiguration() else { return }

        isWorking = true
        clearMessages()
        do {
            if let credential = try await presentGoogleSignIn() {
                let authResult = try await Auth.auth().signIn(with: credential)
                await syncProfile(authResult.user)
            }
        } catch {
            if (error as NSError).code != GIDSignInError.canceled.rawValue {
                errorMessage = error.localizedDescription
            }
        }
        isWorking = false
    }

    /// Runs Google's sign-in sheet and returns the Firebase credential it
    /// gives, or nil after setting `errorMessage` when Google sign-in is not
    /// set up in this build.
    private func presentGoogleSignIn() async throws -> AuthCredential? {
        guard let clientID = FirebaseApp.app()?.options.clientID else {
            errorMessage = "The Firebase configuration is missing a Google client ID."
            return nil
        }
        guard googleRedirectSchemeIsConfigured else {
            errorMessage = "Set GOOGLE_REVERSED_CLIENT_ID in project.yml to REVERSED_CLIENT_ID from GoogleService-Info.plist, then regenerate the Xcode project."
            return nil
        }
        guard let presenter = UIApplication.shared.authPresentationViewController else {
            errorMessage = "Unable to present Google sign-in right now."
            return nil
        }

        GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: clientID)
        let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: presenter)
        guard let idToken = result.user.idToken?.tokenString else {
            throw AuthFlowError.missingGoogleToken
        }
        return GoogleAuthProvider.credential(
            withIDToken: idToken,
            accessToken: result.user.accessToken.tokenString
        )
    }

    func prepareAppleRequest(_ request: ASAuthorizationAppleIDRequest) {
        guard validateConfiguration() else { return }
        let nonce = Self.randomNonceString()
        currentAppleNonce = nonce
        request.requestedScopes = [.fullName, .email]
        request.nonce = Self.sha256(nonce)
    }

    func completeAppleSignIn(_ result: Result<ASAuthorization, Error>) async {
        guard validateConfiguration() else { return }

        switch result {
        case .failure(let error):
            if (error as? ASAuthorizationError)?.code != .canceled {
                errorMessage = error.localizedDescription
            }
        case .success(let authorization):
            guard let apple = firebaseCredential(from: authorization) else {
                errorMessage = "Apple sign-in did not return a valid identity token."
                return
            }

            await perform {
                let authResult = try await Auth.auth().signIn(with: apple.credential)
                await self.syncProfile(authResult.user)
            }
        }
    }

    /// The Firebase credential in an Apple authorization, with the one-time
    /// authorization code that revoking the Apple sign-in needs.
    private func firebaseCredential(
        from authorization: ASAuthorization
    ) -> (credential: AuthCredential, authorizationCode: String?)? {
        guard let appleCredential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let nonce = currentAppleNonce,
              let tokenData = appleCredential.identityToken,
              let idToken = String(data: tokenData, encoding: .utf8)
        else { return nil }

        let credential = OAuthProvider.appleCredential(
            withIDToken: idToken,
            rawNonce: nonce,
            fullName: appleCredential.fullName
        )
        let code = appleCredential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
        return (credential, code)
    }

    func signOut() {
        guard FirebaseBootstrap.isConfigured else { return }
        do {
            GIDSignIn.sharedInstance.signOut()
            try Auth.auth().signOut()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Deleting the account
    //
    // Firebase only deletes a user who signed in moments ago, so each of
    // these first has the archer sign in again with the provider they used.
    // Each returns whether the account is gone.

    func deleteEmailAccount(password: String) async -> Bool {
        guard validateConfiguration() else { return false }
        guard let email = Auth.auth().currentUser?.email else {
            errorMessage = "This account has no email address to confirm with."
            return false
        }
        return await deleteAccount {
            EmailAuthProvider.credential(withEmail: email, password: password)
        }
    }

    func deleteGoogleAccount() async -> Bool {
        guard validateConfiguration() else { return false }
        return await deleteAccount { try await self.presentGoogleSignIn() }
    }

    func deleteAppleAccount(_ result: Result<ASAuthorization, Error>) async -> Bool {
        guard validateConfiguration() else { return false }

        switch result {
        case .failure(let error):
            if (error as? ASAuthorizationError)?.code != .canceled {
                errorMessage = error.localizedDescription
            }
            return false
        case .success(let authorization):
            guard let apple = firebaseCredential(from: authorization),
                  let code = apple.authorizationCode
            else {
                errorMessage = "Apple sign-in did not return a valid identity token."
                return false
            }
            return await deleteAccount(revokingAppleCode: code) { apple.credential }
        }
    }

    /// Signs in again, revokes the Apple sign-in if there is one, then
    /// deletes `users/{uid}` and the Firebase user. Each step must succeed
    /// before the next runs, so a failure leaves an account that still
    /// works rather than half of one.
    private func deleteAccount(
        revokingAppleCode appleAuthorizationCode: String? = nil,
        credential: () async throws -> AuthCredential?
    ) async -> Bool {
        guard let firebaseUser = Auth.auth().currentUser else { return false }
        let provider = user?.provider

        isWorking = true
        clearMessages()
        defer { isWorking = false }

        do {
            guard let credential = try await credential() else { return false }
            try await firebaseUser.reauthenticate(with: credential)
            if let appleAuthorizationCode {
                try await Auth.auth().revokeToken(withAuthorizationCode: appleAuthorizationCode)
            }
            try await UserProfileStore.delete(uid: firebaseUser.uid)
            try await firebaseUser.delete()
        } catch {
            if (error as NSError).code != GIDSignInError.canceled.rawValue {
                errorMessage = error.localizedDescription
            }
            return false
        }

        if provider == .google {
            // Also withdraws Archerry's access from the Google account.
            try? await GIDSignIn.sharedInstance.disconnect()
        }
        return true
    }

    func clearMessages() {
        errorMessage = nil
        noticeMessage = nil
    }

    /// Writes the account's profile into `users/{uid}`.
    ///
    /// Deliberately non-throwing: the archer is already signed in at this
    /// point, so a failed profile write (offline, or rules not deployed yet)
    /// must not be reported as a failed sign-in.
    private func syncProfile(_ firebaseUser: FirebaseAuth.User) async {
        do {
            try await UserProfileStore.upsert(firebaseUser)
        } catch {
            #if DEBUG
            print("[Archerry] Could not sync user profile: \(error.localizedDescription)")
            #endif
        }
    }

    private func validateConfiguration() -> Bool {
        guard FirebaseBootstrap.isConfigured else {
            errorMessage = configurationMessage ?? "Firebase Authentication is not configured."
            return false
        }
        return true
    }

    private func perform(
        successMessage: String? = nil,
        operation: () async throws -> Void
    ) async {
        isWorking = true
        clearMessages()
        do {
            try await operation()
            noticeMessage = successMessage
        } catch {
            errorMessage = error.localizedDescription
        }
        isWorking = false
    }

    private var googleRedirectSchemeIsConfigured: Bool {
        guard let configurationPath = Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist"),
              let configuration = NSDictionary(contentsOfFile: configurationPath),
              let reversedClientID = configuration["REVERSED_CLIENT_ID"] as? String,
              let urlTypes = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        else { return false }

        return urlTypes
            .compactMap { $0["CFBundleURLSchemes"] as? [String] }
            .flatMap { $0 }
            .contains(reversedClientID)
    }

    private static func randomNonceString(length: Int = 32) -> String {
        precondition(length > 0)
        var randomBytes = [UInt8](repeating: 0, count: length)
        let status = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)
        precondition(status == errSecSuccess, "Unable to generate a secure nonce.")

        let characters = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        return String(randomBytes.map { characters[Int($0) % characters.count] })
    }

    private static func sha256(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

private enum AuthFlowError: LocalizedError {
    case missingGoogleToken

    var errorDescription: String? {
        "Google sign-in did not return an identity token."
    }
}

private extension UIApplication {
    var authPresentationViewController: UIViewController? {
        let root = connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?
            .rootViewController

        return root?.topPresentedViewController
    }
}

private extension UIViewController {
    var topPresentedViewController: UIViewController {
        if let presentedViewController {
            return presentedViewController.topPresentedViewController
        }
        if let navigationController = self as? UINavigationController {
            return navigationController.visibleViewController?.topPresentedViewController ?? navigationController
        }
        if let tabBarController = self as? UITabBarController {
            return tabBarController.selectedViewController?.topPresentedViewController ?? tabBarController
        }
        return self
    }
}
