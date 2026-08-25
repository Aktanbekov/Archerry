# Archerry

Find the arrows you shot.

Shoot half a dozen arrows in a row and the ones that miss are gone — into the
grass, into the dirt, into the treeline — and by the fifth arrow nobody
remembers which way any of them went. Archerry records the session and
afterwards shows you where each arrow ended up.

This repository currently contains **`ArcherryCore`**, the measurement engine.
No camera, no UI, no ARKit — just the arithmetic, in plain Swift over
Foundation, so all of it can be built and tested without a device.

## Building

```sh
swift build
swift test
```

Works on macOS and on Linux. There are no dependencies.

## What it does

| Module | Job |
| --- | --- |
| `Math` | `Vec3`, `Quat`, and an `Angle` type so degrees and radians cannot be confused |
| `Geometry` | Camera model, ground-plane solving, one-tap range calibration, two-sighting triangulation |
| `Geodesy` | Local metres to and from latitude/longitude |
| `Ballistics` | Arrow flight with drag, for shots nobody saw land |
| `Audio` | Finds the shots in the recording, so a ten-arrow session becomes ten numbered chapters |
| `Detection` | Frame differencing, blob shape, camera-motion classification |
| `Model` | Sessions, shots, marks, and JSON storage |
| `Finder` | Directions to walk, and a nearest-first pickup route |

## How it works

The archer stands a phone at the shooting line and records. Afterwards:

1. **Audio chapters the recording.** A bow release and an arrow strike are sharp
   broadband clicks against a quiet range, and finding those is far easier and
   more reliable than finding an arrow in the video. Ten arrows become ten
   timestamps to jump to.
2. **One calibration tap.** Tap the foot of a target you know the distance to.
   That solves out the camera pitch error, which is the difference between a
   useful answer and a useless one.
3. **Tap each arrow on a still.** The pixel is the record; the world position is
   derived from it. People find things from a photograph far better than from a
   coordinate, so the app's main answer is a picture of the range with pins on
   it.
4. **Walk back to them.** Nearest first, with a distance, a turn, and a search
   pattern.

## The accuracy you should expect

A camera pins a point on the ground precisely *across* the line of sight and
poorly *along* it. From a 1.5 m tripod at 50 m, one pixel is worth about 5 cm
sideways and about 1.7 m in depth. That ratio is geometry, not a bug, and it is
never better than 2:1.

So the app does not show a confident dot. It shows a long thin search region and
says "walk out on this line and sweep", which is what is actually true. Three
things tighten it, in order of effect:

- **Mark the arrow twice, from ten paces apart.** Crossing two of the *precise*
  directions collapses the weak axis. This is worth more than any amount of
  refinement to a single mark.
- **Mount the camera higher.** The depth error falls roughly as `1/h`.
- **Calibrate against a known distance.** One tap, and it removes the largest
  systematic error.

## Status

The manual path — record, chapter, tap, retrieve — is complete and tested.

Automatic arrow detection is deliberately unfinished. `BackgroundModel`,
`BlobExtractor` and `CameraMotionClassifier` are the pieces it needs, and the
plan is frame differencing against a static background, then filtering blobs for
the long thin shape an arrow streak makes. Linking those candidates into a
flight track wants real footage to tune against, so it waits — and the app is
useful without it.

The iOS app shell is not written yet.
