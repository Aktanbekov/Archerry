import FirebaseAuth
import FirebaseFirestore
import Foundation

/// Mirrors the signed-in account into `users/{uid}`.
///
/// Firebase already persists the session itself, so nothing here stores
/// passwords, ID tokens or OAuth tokens — this document holds only the
/// profile fields the app needs in order to render a user, keyed by the
/// Firebase UID that everything else (videos, analyses) hangs off.
enum UserProfileStore {
    static let collection = "users"

    enum Field {
        static let name = "name"
        static let email = "email"
        static let profilePhotoURL = "profilePhotoURL"
        static let createdAt = "createdAt"
        static let friendUIDs = "friendUIDs"
    }

    /// Creates the document on first sign-in and refreshes the profile fields
    /// on every later one.
    ///
    /// The write merges, so keys this app does not know about are left alone,
    /// and a field the provider did not return is omitted rather than written
    /// as null — Apple, for instance, only hands over a name and email on the
    /// very first authorization, and a later sign-in must not blank them.
    static func upsert(_ user: FirebaseAuth.User) async throws {
        let document = Firestore.firestore().collection(collection).document(user.uid)

        var fields: [String: Any] = [:]
        if let name = user.displayName, !name.isEmpty {
            fields[Field.name] = name
        }
        if let email = user.email, !email.isEmpty {
            fields[Field.email] = email
        }
        if let photo = user.photoURL?.absoluteString, !photo.isEmpty {
            fields[Field.profilePhotoURL] = photo
        }

        // createdAt is stamped once, on creation, and never rewritten.
        let snapshot = try await document.getDocument()
        if !snapshot.exists {
            fields[Field.createdAt] = FieldValue.serverTimestamp()
        }

        guard !fields.isEmpty else { return }
        try await document.setData(fields, merge: true)
    }

    /// Removes the profile when its account is deleted. The rules only let
    /// the signed-in owner do this, so it must run before the Firebase user
    /// is deleted. Nothing is stored under `videos/` or `analyses/` yet; once
    /// something is, it has to be deleted here too.
    static func delete(uid: String) async throws {
        try await Firestore.firestore().collection(collection).document(uid).delete()
    }

    static func profile(for uid: String) async throws -> (name: String?, friendCount: Int) {
        let snapshot = try await Firestore.firestore()
            .collection(collection).document(uid).getDocument()
        let data = snapshot.data()
        return (
            name: data?[Field.name] as? String,
            friendCount: (data?[Field.friendUIDs] as? [String])?.count ?? 0
        )
    }
}
