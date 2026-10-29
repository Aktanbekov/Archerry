import Foundation

enum LegalLinks {
    /// `ios/legal/privacy.html`, served by Firebase Hosting (see ios/README.md).
    /// App Store Connect asks for the same address.
    static let privacyPolicy = URL(string: "https://archerry-a874c.web.app/privacy")!

    /// Apple's standard licence agreement, which applies to an app that ships
    /// no terms of its own.
    static let termsOfUse = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
}
