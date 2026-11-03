# App Store metadata for Archerry 1.0

Paste these into App Store Connect. Character counts were checked against
Apple's limits. Before you paste the description, open the final build and
check that every line in it is still true (sessions A, B and E were changing
My Shots, the look of the app and Insights when this was written).

## Name and text

| Field | Limit | Count | Text |
|---|---|---|---|
| App name | 30 | 8 | `Archerry` |
| App name, if `Archerry` is taken | 30 | 23 | `Archerry: Arrow Tracker` |
| Subtitle | 30 | 27 | `See where every arrow lands` |
| Promotional text | 170 | 153 | `Film your practice and Archerry finds every arrow, shows where it landed and measures your group. Analysis runs on your iPhone, and no account is needed.` |
| Keywords | 100 | 96 | `archery,bow,recurve,compound,barebow,target,grouping,sight,practice,training,tracker,video,coach` |

The keywords leave out words that the name and subtitle already index
(archerry, arrow, lands, every) and have no spaces after the commas. If
there is room after a change, `longbow` (8 characters with its comma) is the
next one to add.

## Description

Up to 4000 characters. Plain text; App Store Connect does not render
Markdown.

```
Archerry finds your arrows in video of your practice and shows where each one landed.

Put your iPhone on a tripod behind or beside you with the target in frame, and record an end. Or upload a video you already have. Archerry follows each arrow through the video, finds every shot and marks where it hit the target.

WHAT YOU GET
- Every shot in the session, and where each arrow landed
- A highlight clip of your shots, which you can save to Photos
- Mark the target face once and see each arrow in centimetres from the middle, the size of your group, and where the group sits, so you know which way to move your sight
- Your sessions kept on your phone to look back on

PRIVATE BY DESIGN
All analysis happens on your iPhone. Your videos never leave your phone. You don't need an account. If you create one, with Sign in with Apple, Google or email, it holds only your name and email address.

GOOD TO KNOW
- Works best on a tripod, with the whole target in frame and good light.
- Arrows are harder to follow against a busy background. When you mark the target you can leave out a dot that isn't an arrow.
- For recurve, compound, barebow and traditional archers.
- iPhone only. Requires iOS 17 or later.
```

## Categories

- Primary: **Sports**
- Secondary: **Health & Fitness**

## Age rating

Answer the questionnaire as below. The expected result is **4+**. Apple
revised the questions in July 2025 and added social-media questions in 2026,
so the wording you see may differ. The rule behind every answer: the app
shows only the archer's own practice video, has no web browser, no ads, and
nothing passes between users.

| Section | Question | Answer |
|---|---|---|
| In-app controls | Parental controls | No |
| In-app controls | Age assurance | No |
| Capabilities | Unrestricted web access | No (the privacy and terms links open Safari) |
| Capabilities | User-generated content shared with other users | No |
| Capabilities | Messaging or chat | No |
| Capabilities | Social media features (following, feeds, public profiles) | No |
| Capabilities | Advertising | No |
| Mature themes | Profanity or crude humour | None |
| Mature themes | Horror or fear themes | None |
| Mature themes | Alcohol, tobacco or drug use or references | None |
| Medical or wellness | Medical or treatment information | None |
| Medical or wellness | Health or wellness topics | No |
| Sexuality or nudity | Mature or suggestive themes, sexual content, nudity | None |
| Violence | Cartoon or fantasy violence | None |
| Violence | Realistic violence | None |
| Violence | Prolonged graphic or sadistic realistic violence | None |
| Violence | Guns or other weapons, if asked | None. Bows appear only as target-sports equipment in the archer's own video |
| Chance | Simulated gambling | None |
| Chance | Gambling with real money | No |
| Chance | Contests | No |
| Chance | Loot boxes | No |

The weapons answer is the one judgement call. Target archery is a sport and
the app shows no violence, so "None" is the honest answer. If Apple's wording
counts any depiction of a bow, choose the lowest frequency it offers.

## Copyright

```
2026 Aktanbekov
```

Replace this with your full legal name, or your company's name, exactly as it
appears on your Apple Developer account. App Store Connect adds the ©.

## URLs

| Field | URL |
|---|---|
| Support URL (required) | https://archerry-a874c.web.app/support |
| Marketing URL (optional) | https://archerry-a874c.web.app/ (redirects to the support page; leaving it blank is fine) |
| Privacy Policy URL (required) | https://archerry-a874c.web.app/privacy |

These pages are `ios/legal/support.html` and `ios/legal/privacy.html`. They
are live only after `firebase deploy --only hosting,firestore:rules` (step 1
of `connect-checklist.md`). Open all three URLs in a browser before you
submit.

## Other fields

- Version: 1.0. Build: 1.
- Price: free. No in-app purchases.
- Availability: iPhone only. Untick Mac (Apple silicon) and Apple Vision Pro
  availability; the app films with the camera.
- Export compliance: the build declares `ITSAppUsesNonExemptEncryption` =
  NO, so App Store Connect does not ask. The app uses only HTTPS (TLS) and
  the system's hashing.
- Content rights: the app shows no third-party content.
- Screenshots: 6.9-inch iPhone (1320 × 2868 or 1290 × 2796 portrait) are
  required. Apple scales them down for smaller iPhones.
