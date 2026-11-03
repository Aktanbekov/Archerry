# App Review information for Archerry 1.0

Fill in the two placeholders, then paste the block into **App Store Connect →
the version → App Review Information → Notes** (4000 characters at most).
Before you paste, check the button names against the final build.

Placeholders:

- `<PRACTICE CLIP URL>`: a direct link to a short practice clip with a few
  arrows in it, for example one of `example_videos/0908-1..4.mp4`. Host it
  where it downloads without signing in (Firebase Hosting under `ios/legal/`,
  or a public cloud-drive link), and open the link on an iPhone to check that
  Safari offers Save Video.
- `<DEMO EMAIL>` / `<DEMO PASSWORD>`: an email-and-password account you create
  for the reviewer in Firebase Console → Authentication → Users → Add user.
  Leave "Sign-in required" unticked in App Review Information, since the app
  works without signing in. That hides the sign-in fields, so the demo
  account goes in the notes below instead.

## Notes for the reviewer

```
Archerry finds the arrows in video of archery practice and shows where each one landed. All video analysis runs on the iPhone; videos never leave the device.

NO ACCOUNT NEEDED
The whole app works without an account. After the welcome pages, tap Get Started and the app opens without asking you to sign in. Signing in is optional and only keeps the archer's name and email.

TESTING WITHOUT ARCHERY EQUIPMENT
Recording needs a real target, so we provide a practice clip that goes through the same on-device analysis:
1. On the review iPhone, open <PRACTICE CLIP URL> in Safari and save the video to Photos.
2. In Archerry, tap Analyze Video on Home, then Upload, and choose the clip. Allow access to Photos when asked.
3. Archerry analyses the clip on the phone and shows each arrow it found and a highlight clip, which you can save to Photos.
4. In Profile, open the saved session and tap Target to mark the target face. Archerry then shows each arrow in centimetres from the middle and the group size.
Record Session on Home uses the camera the same way, live. The microphone is optional: the sound of the release is only a hint, and recording works if access is declined.

SIGN IN
Profile > Sign In or Create Account offers Sign in with Apple, Sign in with Google, and email and password. Sign in with Apple is offered alongside Google sign-in.
Demo account (email and password): <DEMO EMAIL> / <DEMO PASSWORD>

ACCOUNT DELETION
Profile > Delete Account (shown when signed in). The app asks you to sign in again to confirm, then deletes the account and its profile from our servers (Firebase), revokes the Sign in with Apple token for Apple accounts, and deletes the sessions saved on the phone.

PRIVACY
Privacy policy: https://archerry-a874c.web.app/privacy
Support: https://archerry-a874c.web.app/support
```

## Attachment

App Review Information has no file field for a video. Use the hosted
`<PRACTICE CLIP URL>` above. If you want to show recording as well, a short
screen recording of a live session can go in the same place (a link), or
in reply to the reviewer in App Store Connect.

## Contact information

- First and last name, phone number: yours.
- Email: aktaiaktan@gmail.com
