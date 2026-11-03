# Archerry

## What it is

An iPhone app for archers. Point the phone at the target, shoot an end, and
Archerry follows every arrow through the air, marks where it landed, and
gives back a slowed-down replay of each one. All tracking runs on the
phone; no video leaves it.

Version 1.0 does four things:

1. **Record a session.** Set the phone on a tripod behind the shooting line,
   frame the target, start recording. Arrows are tracked live and counted
   on screen.
2. **Analyze a video from Photos.** Pick a clip that was filmed earlier; the
   same tracker runs over the whole file.
3. **Highlights.** One reel of every arrow: the flight slowed down, its path
   traced, its landing marked, ending on a frame with every landing
   numbered. It can be saved to Photos.
4. **Group size.** Mark the target face once per session and the app
   converts landings to centimetres from the centre: group size, group
   centre, misses and which way to move the sight.

Sign-in is optional. Sessions are kept on the phone, per account or as a
guest. There is no cloud sync, no social features and no scoring yet.

## Who uses it

Target archers (recurve, compound, barebow, traditional) practising alone
or with a club, usually at 18 m indoors or 30–70 m outdoors. They:

- Set the phone up once, on a tripod, a few metres behind and to the side
  of the shooting line, then walk away from it. They look at the screen
  between ends, often from arm's length, sometimes in bright sun or a dim
  hall, sometimes wearing a finger tab or glove.
- Care about consistency more than single shots: where the group is, how
  big it is, and whether it is drifting.
- Are not here to browse. They open the app to record or to review the last
  session, then put the phone away.

## Tone

Calm, plain and precise, like a good coach's notebook.

- Say what the app does and what it measured. Never overclaim: if a landing
  was estimated from the flight instead of seen, say so.
- Short sentences, sentence case, no exclamation marks, no slogans, no
  "unlock" or "level up". Numbers carry units.
- Name things by what the archer does: "Record a session", "Analyze a
  video", "Mark the target", "Save highlight".
- Empty states say what will appear and how to make it appear. They never
  show sample or fake data.

## Principles

1. **An app, not a website.** Native navigation, lists, sheets and
   controls, following Apple's Human Interface Guidelines. See `DESIGN.md`.
2. **Two jobs on the first screen.** Record, or analyze a video. Everything
   else is one tab away.
3. **Readable from a step back.** Dynamic Type everywhere, large touch
   targets, strong contrast in sun and in a dark hall.
4. **Honest data.** Only real sessions and real measurements appear.
5. **Private by default.** Video stays on the phone; Photos access is asked
   for only when it is needed, and denial is handled with a way forward.
