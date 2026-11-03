# Connecting Firebase and Apple, then submitting

Your own steps, in order. Everything in the repo is ready for them: the
entitlement, icon, Info.plist, privacy manifest, Firestore rules, hosting
config and legal pages. Each step says how to check it worked.

Commands run from `ios/`, which holds `firebase.json` and `.firebaserc`
(project `archerry-a874c`).

## 1. Deploy the legal pages and the Firestore rules

```bash
npm install -g firebase-tools
```

```bash
firebase login
```

```bash
firebase deploy --only hosting,firestore:rules
```

If you host the practice clip for App Review on Firebase too, first copy it
into `ios/legal/` (for example `cp ../example_videos/0908-2.mp4
legal/practice-clip.mp4`; don't commit it) and deploy. It is then at
`https://archerry-a874c.web.app/practice-clip.mp4`. Use a clip you have run
through the release build and that gives a good result.

Check: these open in a browser.

- https://archerry-a874c.web.app/privacy
- https://archerry-a874c.web.app/support
- https://archerry-a874c.web.app/ (redirects to support)

In Firebase Console → Firestore → Rules, the published rules allow only
`users/{uid}` for its owner.

## 2. Sign in with Apple in Firebase

1. In the Apple Developer site → Certificates, IDs & Profiles → Keys, create
   a key with **Sign in with Apple** enabled, for the primary App ID
   `com.archerry.app`. Download the `.p8` (you can only do this once) and
   note the Key ID.
2. Identifiers → + → **Services IDs**: create one, for example
   `com.archerry.app.signin`. Tick Sign in with Apple → Configure: primary
   App ID `com.archerry.app`, domain `archerry-a874c.firebaseapp.com`,
   return URL `https://archerry-a874c.firebaseapp.com/__/auth/handler`.
3. Firebase Console → Authentication → Sign-in method → Apple → enable.
   Enter the Services ID, and under OAuth code flow the Team ID
   (`8KWSM42VPB`), the Key ID and the private key.
   - The key is what lets Delete Account revoke an Apple sign-in. Without
     it, deleting an Apple account stops with an error before anything is
     deleted. Native sign-in on the iPhone works with or without it.

## 3. Publish the Google OAuth consent screen

Google Cloud Console (project `archerry-a874c`) → APIs & Services → OAuth
consent screen (Google Auth Platform → Audience):

- App name Archerry, support email aktaiaktan@gmail.com, app logo optional.
- App home page: https://archerry-a874c.web.app/support.
  Privacy policy: https://archerry-a874c.web.app/privacy.
- Scopes: only `email`, `profile`, `openid`. These need no Google
  verification.
- Publishing status: **In production**. While it says "Testing", only the
  test users you list can sign in with Google, and the reviewer would fail.

Check: Firebase Console → Authentication → Sign-in method shows Google
enabled.

## 4. Enable Sign in with Apple on the App ID

Apple Developer → Identifiers → `com.archerry.app` → tick **Sign in with
Apple** (Enable as a primary App ID) → Save.

The app's entitlements file already asks for it
(`com.apple.developer.applesignin` = Default). Automatic signing would add
the capability on the first device build anyway; enabling it here first
avoids a signing error.

## 5. Archive and upload

1. `cd ios && xcodegen generate`, then open `Archerry.xcodeproj`.
2. Copy `GoogleService-Info.plist` into `Archerry/Resources/` and
   `ArrowEngine/Vendor/` into place if this checkout lacks them (both are
   git-ignored).
3. Signing & Capabilities: Automatic, team 8KWSM42VPB. **Sign in with
   Apple** should be listed. If Xcode shows a provisioning error, let it fix
   the profile.
4. Scheme destination **Any iOS Device (arm64)**, then Product → Archive.
5. Organizer → the archive → right-click → **Generate Privacy Report**.
   Compare it with `docs/app-store/privacy-answers.md`.
6. Distribute App → App Store Connect → Upload. Keep "Upload symbols" on.
7. Wait for the email saying the build has processed (10 to 30 minutes).
   An icon or Info.plist problem would come back as an ITMS error in that
   email.

## 6. Create the App Store Connect record

My Apps → + → New App:

- Platform iOS, name `Archerry` (see `metadata.md` for the fallback),
  language English, bundle ID `com.archerry.app`, SKU `archerry-ios`
  (anything unique), full access.

Then fill in, all from `metadata.md` and `privacy-answers.md`:

- App Information: subtitle, categories Sports and Health & Fitness,
  content rights (no third-party content), age rating questionnaire.
- Pricing and Availability: free, all countries you want. Untick Mac
  (Apple silicon) and Apple Vision Pro.
- App Privacy: privacy policy URL, then the data types. You choose Option A
  or B in `privacy-answers.md`.
- The 1.0 version page: promotional text, description, keywords, support
  URL, marketing URL, copyright.
- Export compliance: the build already says it uses no non-exempt
  encryption, so App Store Connect should not ask. If it does, answer that
  the app uses only standard encryption (HTTPS).

## 7. Screenshots, review notes and clip

- Screenshots: the **6.9-inch** iPhone set is required (portrait
  1320 × 2868 or 1290 × 2796; check Apple's screenshot specifications for
  the current list). Up to 10. A good set: Home, the camera set-up guide,
  a session's shots, the highlight clip, a marked target with the group
  size. An iPhone 17 Pro Max simulator gives the right size with
  `xcrun simctl io booted screenshot shot.png`.
- App Review Information: paste the notes from `review-notes.md` with the
  clip URL and demo account filled in. Leave "Sign-in required" unticked.
- Select the processed build for version 1.0.

## 8. TestFlight smoke test on a real iPhone

Install the build from TestFlight (internal testing needs no review) and
check each of these:

- [ ] First launch: welcome, then Get Started, then the app without signing in
- [ ] Record Session: camera and microphone prompts read correctly; record an
      end (or film the practice clip playing on a screen) and get shots
- [ ] Decline the microphone once: recording still works
- [ ] Upload the practice clip: shots found, highlight clip saves to Photos
      (add-only prompt)
- [ ] Mark the target on a session: centimetres and group size appear
- [ ] Sign in with Apple: works, and Profile shows the account
- [ ] Sign in with Google: works with an account that is not a test user
- [ ] Email sign-up and sign-in
- [ ] Delete Account for an Apple account and a Google account: it asks to sign
      in again, finishes, and the user is gone from Firebase Console →
      Authentication and from Firestore `users`
- [ ] Privacy policy link in Settings opens the live page

## 9. Submit

Version page → Add for Review → Submit. Keep an eye on the email address on
the account for questions from App Review.
