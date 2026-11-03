# App Privacy answers for Archerry 1.0

These are the answers for **App Store Connect → App Privacy**. They have to
agree with:

- `ios/Archerry/Resources/PrivacyInfo.xcprivacy`, Archerry's own manifest
  (what Archerry's code stores);
- the manifests that Firebase and GoogleSignIn ship inside the app (what
  their code sends to Google);
- `ios/legal/privacy.html`, the policy.

Xcode combines all the manifests into a privacy report (Organizer → right-click
the archive → Generate Privacy Report). Open it after you archive, and check
that it lists the same types as the table you enter below.

## What Archerry itself collects

Only when someone creates an account or signs in:

| Data type | Where it is kept | Linked to the user | Tracking | Purpose |
|---|---|---|---|---|
| Name | Firebase Authentication, Firestore `users/{uid}` | Yes | No | App Functionality |
| Email Address | Firebase Authentication, Firestore `users/{uid}` | Yes | No | App Functionality |
| User ID (the Firebase UID) | Firebase Authentication, Firestore `users/{uid}` | Yes | No | App Functionality |

This is exactly what `PrivacyInfo.xcprivacy` declares. Video, sound, shots,
target marks and settings are processed and kept only on the phone. Apple
does not count data that never leaves the device as collected, so Photos or
Videos, Audio Data and the rest are not declared.

`users/{uid}` also holds the link to a Google profile photo, when Google
provides one. It is a URL to an image hosted by Google, not a photo the app
uploads, so it is not declared as Photos or Videos. The policy mentions it.

## What the bundled SDKs declare as well

The release build was checked on 31 October 2026 (Firebase 12.x,
GoogleSignIn 9.x). Their manifests declare these types on top of Archerry's:

| SDK | Data type | Linked | Tracking | Purposes |
|---|---|---|---|---|
| FirebaseAuth | User ID | Yes | No | App Functionality |
| FirebaseAuth, FirebaseFirestore | Other Diagnostic Data | No | No | Analytics |
| GoogleSignIn | Name, Email Address, Phone Number, Coarse Location | Yes | No | App Functionality |
| GoogleSignIn | User ID, Other Data Types | Yes | No | App Functionality, Analytics |
| GoogleSignIn | Device ID, Other Usage Data | Yes | No | Analytics |

What these mean, from Google's own pages:

- Firebase sends a "user agent" (device model, iOS version, bundle ID and
  SDK platform) so Google can see which SDK versions are in use. It is
  never linked to a user
  ([Firebase data disclosure](https://firebase.google.com/docs/ios/app-store-data-collection)).
- Google Sign-In records the user's OAuth grants against a user identifier,
  and may use the IP address to estimate a general location to prevent
  fraud
  ([Google Sign-In app privacy](https://developers.google.com/identity/sign-in/ios/app-privacy)).
  Its manifest lists more types than that page; they cover what Google may
  collect during a Google sign-in.

None of these SDKs tracks (`NSPrivacyTracking` is false in every manifest).

## Which answers to enter: your decision

**Option A, recommended: declare Archerry's types plus the SDKs' types.**
It matches the Xcode privacy report, and Apple holds the developer
responsible for what third-party SDKs collect. Enter:

- Do you or your third-party partners collect data from this app? **Yes**
- **Contact Info → Name.** Linked: yes. Tracking: no. Purpose: App Functionality.
- **Contact Info → Email Address.** Linked: yes. Tracking: no. Purpose: App Functionality.
- **Contact Info → Phone Number.** Linked: yes. Tracking: no. Purpose: App Functionality.
- **Location → Coarse Location.** Linked: yes. Tracking: no. Purpose: App Functionality.
- **Identifiers → User ID.** Linked: yes. Tracking: no. Purposes: App Functionality, Analytics.
- **Identifiers → Device ID.** Linked: yes. Tracking: no. Purpose: Analytics.
- **Usage Data → Other Usage Data.** Linked: yes. Tracking: no. Purpose: Analytics.
- **Diagnostics → Other Diagnostic Data.** Linked: no. Tracking: no. Purpose: Analytics.
- **Other Data → Other Data Types.** Linked: yes. Tracking: no. Purposes: App Functionality, Analytics.
- Everything else: not collected.

**Option B, as first briefed: declare only what Archerry stores.**
Name, Email Address and User ID: linked, not tracking, App Functionality.
This is what Archerry's own code does, but it leaves out the SDK types above.
A reviewer comparing the label with the privacy report could flag the
difference.

Either way, every collected type comes only from signing in, which is
optional. App Store Connect has no "optional" flag, so the label shows them
for every user. That is expected.

## Data not collected

| Category | Why not |
|---|---|
| Photos or Videos | Recordings and library videos are analysed on the phone and never uploaded |
| Audio Data | The sound track stays in the recording on the phone |
| Health & Fitness | Shots and sessions stay on the phone |
| Precise Location | Not used |
| Contacts, Financial Info, Sensitive Info, Purchases, Browsing or Search History | Not used |
| Crash Data, Performance Data | No Crashlytics or Performance Monitoring. Apple's own crash reports are Apple's, not the app's |
| Advertising Data, Product Interaction | No ads or analytics SDK (no Firebase Analytics) |

## Tracking

**No.** The app does not track users across other companies' apps or
websites, and does not show the App Tracking Transparency prompt.

## Required-reason APIs (manifest only; App Store Connect does not ask)

Archerry's manifest declares:

| API category | Reason | Why |
|---|---|---|
| User defaults | CA92.1 | `@AppStorage` and `AppSettings` keep the app's own settings |
| System boot time | 35F9.1 | `CACurrentMediaTime` paces video playback while recording from a file |
| File timestamp | C617.1 | OpenCV, linked statically, calls `stat()` on files inside the app's container |

The release binary was checked with `nm`: of the APIs Apple lists, it
imports only `stat`. No disk-space or active-keyboard APIs are used.

## When something changes

If the app starts storing or sending anything new (Firebase Analytics,
Crashlytics, uploads, friends), update the policy, `PrivacyInfo.xcprivacy`,
this file and App Store Connect together.
