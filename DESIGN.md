# Archerry design record

Archerry is a native iOS app and should feel like one: if a screen could be
mistaken for a web page or a Dribbble shot, it is wrong. Follow Apple's
Human Interface Guidelines first; this file records the choices the HIG
leaves open, and the tokens in `ios/Archerry/DesignSystem/Theme.swift`.
Read `PRODUCT.md` for who the app is for and how it speaks.

## Structure

- **Tabs.** The system `TabView` with four tabs: Home (`house`), My Shots
  (`target`), Insights (`chart.bar`), Profile (`person.crop.circle`). No
  custom tab bar, no centre action button.
- **Navigation.** Every tab root owns a `NavigationStack` with a large
  title (`.navigationTitle`, default large display mode). Pushed screens
  use inline titles. Actions go in the toolbar (`ToolbarItem`), not in
  floating buttons inside the content.
- **Lists.** Settings-like screens (Profile, Settings, pickers) are a
  `List` with `.insetGrouped` style or a `Form`. Rows use `Label`,
  `LabeledContent`, `Picker`, `NavigationLink`, `Link` and `Button`
  as they are.
- **Modals.** `sheet` for tasks that return (picking a video, signing in,
  deleting the account), `fullScreenCover` for camera, analysis and
  highlights. Every modal has a Cancel/Done/Close toolbar button.
  Destructive confirmations use `confirmationDialog`; failures use `alert`.
- **Empty and denied states.** `ContentUnavailableView` with an SF Symbol,
  one sentence and, if there is a way forward, one button (for example
  Open Settings).

## Colour

Semantic system colours, plus one green accent. Use the `Palette` names;
they resolve to these values and follow light and dark mode.

| Token | Value | Use |
| --- | --- | --- |
| `Palette.accent` | `#167A4A` light, `#5BE59A` dark (also the `AccentColor` asset) | Tint: buttons, links, selection, the record action |
| `Palette.onAccent` | white light, black dark | Text and symbols on an accent fill |
| `Palette.mediaAccent` | `#5BE59A` | Accent drawn over camera or video footage |
| `Palette.background` | `systemGroupedBackground` | Screen background |
| `Palette.surface` | `secondarySystemGroupedBackground` | Grouped content (cards, list cells) |
| `Palette.surfaceElevated` | `tertiarySystemFill` | Placeholder and secondary fills |
| `Palette.stroke` | `separator` | Hairlines, only where a separator is needed |
| `Palette.textPrimary` | `label` | Primary text |
| `Palette.textSecondary` | `secondaryLabel` | Secondary text |
| `Palette.textTertiary` | `secondaryLabel` | Kept for old call sites; same as secondary so information stays readable |
| `Palette.positive` / `.negative` | accent / `systemRed` | Better or worse, destructive |

Rules:

- One accent. Do not introduce other brand colours, gradients, glows,
  coloured shadows or decorative blur. System materials appear only where
  the system draws them (tab bar, toolbars, sheets) or behind controls laid
  over video.
- World Archery ring colours (`ringGold`, `ringRed`, `ringBlue`,
  `ringBlack`, `ringWhite`) appear only on drawings of a target face.
- Status uses colour plus a symbol or word, never colour alone.
- Camera and video screens are always dark; controls over footage are
  white on `Color.black.opacity(0.55)` circles or capsules.

## Type

SF Pro through text styles only, so Dynamic Type works. No
`.system(size:)` for text. Test to at least `accessibility1`
(xxxLarge plus one); layouts reflow (`ViewThatFits`, vertical stacks)
rather than truncate.

| Role | Style |
| --- | --- |
| Screen title | Large title from the navigation bar (`.navigationTitle`) |
| Section title inside a scroll view | `.title3.weight(.semibold)` |
| Row or card title | `.headline` |
| Body copy | `.body` |
| Secondary line | `.subheadline`, `textSecondary` |
| Caption, footnote, legal | `.footnote` (never smaller than `.caption`) |
| Measurement | `Font.statValue` (`.title2`, rounded, semibold, monospaced digits) |
| Large measurement | `Font.statValueLarge` (`.title`, rounded, semibold) |
| Button | `.headline` (prominent) or `.body` (plain) |

`Font.screenTitle`, `.cardTitle`, `.cardSubtitle` and `.statLabel` still
exist and map to `.largeTitle.bold()`, `.headline`, `.subheadline` and
`.footnote`. Prefer the navigation bar's title over `screenTitle`.

Symbols take their size from the text style they sit next to
(`.imageScale`, `.font(.title2)`), not from points.

## Spacing and shape

| Token | Value | Use |
| --- | --- | --- |
| `Metrics.screenPadding` | 16 | Horizontal gutter for scroll views that are not lists |
| `Metrics.cardSpacing` | 12 | Between groups in a scroll view |
| `Metrics.cardRadius` | 22 | Grouped content, matching the system inset-grouped cell |
| `Metrics.tileRadius` | 12 | Thumbnails and small media |

Use the 4-point grid (4, 8, 12, 16, 20, 24, 32). Let lists and forms set
their own insets. Corners are `.continuous`.

## Components

All in `ios/Archerry/Components` and `DesignSystem`. Their names are a
contract other features rely on; restyle freely, rename never.

- **`PrimaryButton(title:icon:action:)`.** Full-width
  `.borderedProminent`, `.controlSize(.large)`, accent tint. At most one
  per screen, for the action the screen exists for.
- **`SecondaryButton`.** Full-width `.bordered`, large. For the second
  choice next to a primary button.
- **`.card()`.** `Palette.surface` fill, `cardRadius`, no border, no
  shadow. A card is a group of related rows, like a list section. Never
  put a card inside a card, and do not use cards for single actions; use a
  list row or a button.
- **`SectionCard(title:)`.** A titled group: the title sits above the card
  as `.title3.weight(.semibold)`, the content inside it.
- **`StatTile` / `InsightTile`.** A measurement with its label. Use them
  only for real values; when there is no value, show the empty state
  instead of a dash tile. Do not make rows of identical big-number tiles
  the first thing on a screen.
- **`SegmentedControl`.** The system segmented `Picker`.
- **`Pill`.** A short status over video (recording time, "Steady").
- **`RoundIconButton`.** 48 pt circle for close/settings over the camera.
- **`ThinProgressBar`.** System `ProgressView(value:)`, accent tint.
- **Target faces** (`TargetFaceView`, `HeatmapTargetView`,
  `TargetThumbnail`) are the only place ring colours appear.

## Interaction and accessibility

- Touch targets at least 44 × 44 pt.
- Every icon-only button has an `accessibilityLabel`; grouped values read
  as one element (`.accessibilityElement(children: .combine)`).
- Motion is short and functional: `.easeInOut` 0.2–0.3 s, system
  transitions, `.numericText()` for changing counts. No springs that
  overshoot, no scale-on-press beyond the system's highlight.
- Respect Reduce Motion and Increase Contrast; system colours already
  handle the latter.
- Haptics only where the system gives them (controls, pickers).

## Things not to do

Icons in tinted tiles; identical card grids; cards inside cards; gradient
hero cards; glows, glass and coloured shadows; big-number stat rows as a
screen's opening; small uppercase labels above headings; text under
`.caption`; sample or placeholder data presented as real; slogans and
marketing copy inside the app; em dashes as decoration; bouncy motion;
custom versions of system controls (tab bar, navigation bar, segmented
control, toggles).
