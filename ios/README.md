# Archerry

An iOS app that analyses archery shots from video: pick or record a clip, watch
the arrow get tracked, and see where it landed, how it flew, and whether your
groups are tightening over time.

Built with SwiftUI for iPhone portrait, with light and dark themes that follow the phone's Appearance setting.

## Status

This is the **UI build**. Every screen in the design is implemented and
navigable, with real local behaviour:

| Area | State |
| --- | --- |
| All eight screens from the design | Built |
| Photo library browsing (Recents + Albums) | Real, via `Photos` |
| Recording a session | Real: setup guide, framing with a guide ring, 1080p60 or 4K via `AVCaptureSession`. On the simulator, `ARCHERRY_DEMO_VIDEO` (a video path in the run scheme's environment) stands in for the camera |
| Finding shots | Real, by sound: `ShotSoundDetector` hears the release and the arrow striking the target, live while recording and in library videos. On session1.mp4 it hears 41 of 42 shots with 4 false alarms. A shot must first stand 38.75 dB over the room; after that the bar follows the shots down, to 24 dB at least, so quieter shots after a loud one still count. On a tripod, sounds heard while the phone is being handled are dropped. Filming a video as it plays on a laptop needs the laptop loud: with shots 10-21 dB over the room, the phone being handled was as loud as they were |
| Highlights | Real: a looping clip of every shot heard, with a red ring where its arrow landed when one was seen |
| Where each arrow landed | Recorded sessions only. The part of the frame around the guide ring is sampled ten times a second. For each shot heard, `LandingFinder` compares frames from before the shot with frames from after the arrow settled. The new arrow is a thin change that appears between two frames and stays. It is marked on the camera for 3 s and in Highlights. Once arrows have been seen landing, a sound followed by no new arrow in a steady view is dropped as another archer's shot. A new arrow with no sound is counted. On session1 with synthetic arrows drawn in, it finds all 20 in the steady scene. Across the whole clip it finds 22 of 40, and in the other 18 cuts and camera movement leave nothing to compare. It gives 1 false landing in 20 and in 40 frames with nothing drawn. Not measured on real arrows in a target face: none of the clips so far show one from a steady phone. Not yet for uploaded videos, or scored against the rings |
| Shot history, insights, trends, distribution | Real maths over an in-memory store, which starts empty: nothing adds shots to it yet |
| Profile sessions and activity | Recorded videos copied into app storage; selected library videos saved by Photos identifier; 12-week activity and weekly streak use these saved sessions |
| Friends count | Reads `friendUIDs` from the signed-in user's Firestore profile; shows zero until friends are added |
| Settings (units, face size, sensitivity) | Real, persisted, and applied |
| Accounts and sign-in | Firebase Authentication: email/password, Google, and Apple |
| Deleting an account | Profile → Delete Account. The archer signs in again with their provider, then the Apple sign-in is revoked (for Apple accounts), `users/{uid}` and the Firebase user are deleted, and the sessions saved on the phone are removed |
| Cloud shot sync | Not yet implemented; shot history remains on-device |

History and Insights stay empty until shots are added to `ShotStore`, which
needs landing positions (see below).

## Running it

```bash
xcodegen generate
open Archerry.xcodeproj
```

Or from the command line:

```bash
xcodebuild -project Archerry.xcodeproj -scheme Archerry -sdk iphonesimulator -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -derivedDataPath build build
```

`project.yml` is the source of truth for the Xcode project — re-run
`xcodegen generate` after adding or removing files.

Requires Xcode 16+, targets iOS 17.

## Firebase Authentication setup

1. Create an iOS app in Firebase with bundle ID `com.archerry.app`.
2. Download `GoogleService-Info.plist` into `Archerry/Resources/`.
3. In Firebase Authentication, enable Email/Password, Google, and Apple.
4. Copy `REVERSED_CLIENT_ID` from `GoogleService-Info.plist` into the
   `GOOGLE_REVERSED_CLIENT_ID` setting in `project.yml`.
5. Configure Sign in with Apple for the bundle ID in the Apple Developer portal,
   then add the Apple Team ID, Service ID, key ID, and private key to Firebase.
6. Run `xcodegen generate`, select your Apple development team, and build.

The app detects a missing Firebase plist and displays setup guidance instead of
attempting to initialize an invalid Firebase instance.

Deleting an Apple account revokes its Apple sign-in through Firebase, which
needs the key from step 5. Without it, deletion stops with an error before
anything is deleted.

## Privacy

- `legal/privacy.html` is the privacy policy. The app links to it from the
  sign-in screen and Settings (`LegalLinks`), and App Store Connect needs the
  same URL. Firebase Hosting serves it at
  https://archerry-a874c.web.app/privacy:

  ```bash
  npm install -g firebase-tools
  firebase login
  firebase deploy --only hosting
  ```

- `Archerry/Resources/PrivacyInfo.xcprivacy` is the app's privacy manifest.
  It lists what leaves the phone (name, email, user ID) and the
  required-reason APIs the app calls.
- When the app starts storing or sending something new, update the policy, the
  manifest, and the App Privacy answers in App Store Connect together.

## Layout

```
Archerry/
├── App/            Entry point, onboarding gate, tab shell
├── DesignSystem/   Palette, metrics, typography, card styling
├── Models/         Shot, ShotStore (history + insights maths), AppSettings, formatting
├── Services/       Capture and recording, ShotSoundDetector, VideoShotFinder, VideoLibrary (Photos)
├── Components/     Target face, heatmap, trend chart, trajectory scenes, archer silhouette, controls
└── Features/       One folder per screen
```

Everything visual is drawn in SwiftUI — the target faces, the archer, the
perspective range, the charts and the app icon are all code, so there are no
image assets to manage.

## Wiring up landing positions

`RecordedSession` holds a video, the times shots were heard in it, and for
recorded sessions where each arrow landed (`landings`, as fractions of the
picture). What is missing is the target face. To turn a landing into a
`Shot` for `ShotStore`, which feeds History and Insights with real data, the
rings' centre and size in the picture are needed. That could be the guide
ring, set by the archer, or rings found in the frames. Uploaded videos have
no landings yet. They could take them from the tracker's report
(`landing_normalized` per shot), or from `TargetWatch` run over the file with
a region the archer picks.
