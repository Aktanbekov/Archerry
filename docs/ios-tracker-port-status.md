# iOS arrow tracker port: status and how to continue

Last updated 2026-11-02 (busy clips bounded, a memory guard, engine speed;
see "Busy clips, a memory guard and engine speed").

## What was asked

The iOS app counted shots by sound and returned no useful highlights. The
goal is for it to run the Python player's tracker (`tracker/motion_tracker.py`)
on the phone, both live while recording and on uploaded videos. It must
return a highlight clip: each arrow slowed down with its flight path traced
and its landing marked, then a summary frame with every landing numbered.
Sound is a hint only.

Decisions the user made:
- Port the tracker to C++ on the same OpenCV (5.0.0) and compile it into the
  app.
- Port first, at parity with the player. Then fix the example clips in
  Python and copy each fix into C++.

The full plan is in `~/.claude/plans/the-ios-version-is-bright-sketch.md`.

## Where it stands

### Done and verified

| Step | Result |
|---|---|
| Python tooling: `--trace`, `--stride`, `weak_acquisition` in the report | session1 regression unchanged: 28/42 found, 18 false, 0 lost, 0 gained |
| OpenCV 5.0.0 xcframework (iOS, iOS simulator, macOS; arm64) | Built by `ios/ArrowEngine/scripts/build-opencv.sh` as a static-library xcframework. Every slice is checked: optimised (`-O3`), no fast-math, LAPACK from Accelerate, carotene and KleidiCV, as the wheel is |
| C++ port of the detection and tracking (`ios/ArrowEngine/Sources/CArrowEngine/src/`) | Builds; 15/15 self-checks pass |
| Mac harness `arrow-track` | Runs the engine on a video file and writes the same report JSON as `motion_tracker.py --report` |
| Parity, all three stages (`tracker/port_parity.py`) | **PASS, traces identical on every frame of every clip.** session1: 46/46 Python shots, 0 extra, in stages B and S; regression 28 found, 18 false, 0 lost, 0 gained. EX1-EX4 match |
| Exact player gray on the phone | The engine converts YUV exactly as OpenCV/FFmpeg do. 100% pixel-identical to the player; also byte-identical between the Mac and the iOS simulator |
| App build | Builds for the simulator with no warnings in the app or engine |
| Highlight reel | Plays in the app with the path traced, the landing ringed and numbered, and the summary held. Export draws the same marks. Both checked by `HighlightReelTests` on the Mac and in the iOS 27 simulator |
| Simulator: upload EX1 | 1 arrow at 13.70 s, landing seen at (363, 1528) px on the bale; the reel plays |
| Simulator: live with the demo video | The counter showed 1 arrow live. See "Live rehearsal in the simulator" below for what happened after stop |
| Engine speed | Mac: 14.0 ms/frame on EX1 (9.2 stabiliser), 28.4 on session1 (18.3). The simulator runs the same code about 1.8x slower on the same Mac (25.9 and 50.1), so its timings say nothing about the phone |

### Found and fixed in the second session (2026-10-08)

1. **The app build failed at embedding** the deep `opencv2.framework`.
   `build-opencv.sh` now repackages the slices as a library-type
   xcframework, with each slice's own headers under `opencv2/` (`cvconfig.h`
   differs between iOS and macOS). The app's Swift changes then compiled
   with no errors.
2. **The iOS OpenCV slices were unoptimised** (`-O0`, no `NDEBUG`). The
   script set `IPHONEOS_DEPLOYMENT_TARGET` and `MACOSX_DEPLOYMENT_TARGET`
   together. xcodebuild refuses every iOS build in that case, so CMake could
   not identify the compiler and OpenCV configured no flags at all. EX1 took
   190.8 ms/frame in the simulator. The iOS and macOS slices are now built
   by separate runs, and the script fails if a slice's compiler is unknown or
   its modules are not built at `-O3`.
3. **The iOS slices did not give the player's results.** The new parity
   stage S, running the iOS slice in the simulator, diverged on 2200 session1
   frames: 45 of 46 Python shots, 2 extra, false +1. Gray frames, corners,
   optical flow and the RANSAC inliers were identical. Only the stabiliser
   matrix from `estimateAffinePartial2D` differed, by about 1e-8. Its
   refinement multiplies a 600x4 Jacobian. With LAPACK, OpenCV hands that to
   Accelerate's `cblas_dgemm`, as the wheel and the macOS slice do. OpenCV
   turns LAPACK off on iOS, so the iOS slices summed in their own order, and
   `warpAffine` then rounded some pixels the other way. `build-opencv.sh` now
   enables LAPACK on iOS, through the same Accelerate interface as macOS
   (`$NEWLAPACK$ILP64`). It also enables carotene, which the wheel has, for
   speed (it did not affect results). Stage S is now identical on every
   frame.
4. **Apps built with Xcode 27 cannot play a composition through a custom
   compositor.** The reel's player item failed with -11800 (underlying
   -12784) before its first frame, even for a pass-through compositor
   (developer.apple.com/forums/thread/837179, no fix yet). So the player now
   shows the composition plainly; the composition track carries the rotation.
   `ReelPlayerView` draws the marks over it with
   `HighlightReel.drawOverlay(in:at:)`, the code the compositor uses, at the
   player's time. Export and thumbnails still go through the compositor,
   which works.
5. OpenCV, linked statically, calls `stat()`. The app's privacy manifest now
   declares `NSPrivacyAccessedAPICategoryFileTimestamp` (C617.1), since
   OpenCV's own manifest does not travel with a static library.
6. `track.cpp`: OpenCV 5 deprecates the `Mat_ <<` initialiser; replaced with
   `float_mat` (same values).

### Live rehearsal in the simulator

With `ARCHERRY_DEMO_VIDEO` set to EX1, the live tracker counted the arrow.
But it ran at 48.6 ms/frame while recording and dropped 283 of 551 frames,
so the app re-analysed the recording, and the re-analysis found no arrow.
That is the tracker, not the port: Python finds no arrow in that recording
either. EX1's arrow is right on the weak-acquisition line. A track is weak
when one of its first points is fainter than 32, and a weak track needs 3
more points than EX1's flight has. EX1's third point measures 32.02 in the
original and 31.82 after the simulator re-encodes the demo clip. On a phone
the recording is the original capture, so this re-encode is a
simulator-only effect. But it shows how fragile EX1 is, which matters for
steps 5 and 6 below.

### Live tracking keeps up (2026-10-11)

The user found that after recording, the app made them wait on "Finding
Arrows". The live tracker ran one frame at a time on one queue: about 28
ms/frame on the Mac for 1080p, using OpenCV's threads over 10 cores. The
phone has two fast cores. Any frame that arrived while the tracker was busy
was dropped, so the app re-analysed the whole file after stop.

The engine's per-frame work is now split in three, with no change to what is
computed:

- `Engine::prepare`: gray, blur, and the stabiliser's corners and
  optical-flow pyramid. It depends on the frame alone.
- `MotionStage`: the duplicate check, LK and RANSAC, the aligned previous
  frame and the pair difference. It runs in order but holds no tracking state.
- `Engine::push(frame, motion)`: the tracking.

`Pipeline` (C++) and `ArrowPipeline` (Swift) run these stages on threads of
their own:

- 2 worker threads prepare frames (3 on a Mac).
- 1 thread runs the motion stage, in order.
- 1 thread tracks, in order.

Frames are copied into a queue. Live recording never waits: the queue holds
300 MB of frames, about 3 s of 1080p. A frame is dropped only when the queue
is full.

The LK pyramids are now built once per frame, not four times per pair. Given
the pyramid, `calcOpticalFlowPyrLK` returns exactly what it returns given the
image: points, status and errors matched bit for bit on 149 frame pairs.

`ArrowAnalysis` (uploads and re-analysis) uses the same pipeline.
`RecordingPipeline` lets the tracker catch up while the writer closes the
file.

Results are unchanged:

- `port_parity.py` passes all stages. Stages B and S now run through the
  pipeline, as the app does.
- Traces are identical on every frame of every clip.
- session1: 28 found, 18 false, 0 lost, 0 gained.
- Engine traces and reports are also byte-identical to the previous engine
  binary on all clips and on the user's 2026-10-09 recording (12 s, HEVC,
  60 fps).

Speed on the Mac (M1 Pro):

| | Before | Now |
|---|---|---|
| session1 file analysis | 177 s | 58 s |
| The 12 s recording | 11.2 s | 4.2 s |

The pipeline's speed is set by its slowest in-order stage. Per frame on the
recording (3 workers):

| Stage | ms per frame |
|---|---|
| Tracking | 11 |
| Motion | 4 |
| Prepare (in parallel) | 15 |

Simulator rehearsal of the 12 s recording (the simulator runs about 1.8x
slower than the Mac):

- 0 frames dropped.
- The arrow was found at 9.10 s, as before.
- The result was ready 0.73 s after stop.
- About 1 frame waited at a time, except after the landing, when the queue
  peaked at 65 frames.

The landing search makes tracking slow for about a second after each arrow.
`HoughLinesP` in `observe_impact_wobble` takes about 57 ms per frame on the
Mac. The queue exists to absorb this.

**Not measured on the phone yet.** The user skipped the device test on
2026-10-11. Debug builds have a rehearsal mode that plays a clip through the
real writer and live tracker in real time, then analyses it as an upload. It
prints both results and writes `Documents/Rehearsal/<clip>.result.json`:

```bash
xcrun devicectl device copy to --device <udid> --domain-type appDataContainer \
  --domain-identifier com.archerry.app --source session1.mp4 --destination Documents/Rehearsal/session1.mp4
xcrun devicectl device process launch --console --device <udid> com.archerry.app -rehearse session1.mp4
```

The phone must be unlocked. These debug knobs can be added to the launch
command:

- `-ArrowWorkers N`
- `-ArrowCapacity N` (frames)
- `-ArrowOpenCVThreads N`

The debug line on the highlights screen now shows:

- per-stage ms/frame
- the most frames queued
- frames dropped
- how long after stop the result was ready

4K records 4x the pixels and cannot be tracked live. It still drops frames
and falls back to analysis after stop, which is now about 3x faster.

### Trajectory acquisition on the phone: design (2026-10-29)

On 2026-10-29 the Python tracker got a second way to find arrows, now its
default for video files: `tracker/candidates.py` keeps every frame's motion
blobs, `tracker/trajectory_finder.py` finds whole flights among them, and
`motion_tracker.py --acquire trajectory` seeds a Track from each flight and
hands it to the landing code. On session1 it finds 41/42 with 5 false,
against 32/42 with 28 false for the beam. The user accepted it as the
default the same day. This section is how the engine runs it.

**How far ahead the finder looks.** The plan estimated 0.6 s. Reading the
finder, its decision about a flight depends on more than that:

| What | Frames after the flight's start |
|---|---|
| The flight itself, until no point is found for `max_gap` (2) frames | about 15 |
| Recurrence: a blob is scenery if blobs recur near it within ±45 picture frames | 45 after each point |
| Merging: of flights starting within 0.5 s, the higher score wins | 15, plus that flight's own length and recurrence |
| Sound: `hears` is true once *any* strong flight in the clip was heard | the whole clip |

So a flight starting at frame s is settled once the candidates reach about
s + 90 picture frames (3 s at 30 fps), except for the sound rule, which is
clip-wide.

**Two stages.** The engine gets two new parts, mirroring the Python:

- `CandidateStage` (`candidates.py`'s `build`): in order, after
  `MotionStage`, with its own background (rate 0.25 on every frame, reset
  only on a hard cut), the low-gate blobs of min(residual, pair difference),
  and each frame's row. Its rows and blobs are stored as the `.npz` stores
  them (float32 positions, `width = length / aspect` in float32), so a
  Track seeded from them gets the numbers Python's `cached_candidate` gives.
- The finder (`trajectory_finder.py`'s `find`, as `find_flights` in
  `trajectory_finder.cpp`): the batch finder over a table of those rows. One
  implementation serves both uses below.

The `Engine` gets an acquisition mode. With `trajectory`, it takes flights
ordered by seed frame and does what `main()` does with them: seeds a Track at
the flight's third point (earlier points brought into that frame by the
recent matrices), feeds the later points as measurements, ends a waiting
track when the next flight begins, skips `credible_flight` for finder
tracks, and runs the beam not at all. `LandingWatch` only runs in beam mode,
as in Python.

**Uploads: two passes, exactly as Python.** `ArrowAnalysis` and
`arrow-track --source`:

1. Candidate pass: decode, prepare, motion, `CandidateStage`, on the
   pipeline's threads. The table stays in memory (session1: about 160k blobs,
   a few MB).
2. Sounds from the file's sound track (`ShotSoundDetector.sounds(in:)`),
   rounded to the millisecond as `captures/<clip>_sounds.json` is.
3. The finder over the whole table, with those sounds.
4. Tracking pass: decode again, prepare, motion, `Engine` in trajectory mode.
   (Built: this pass reuses the first pass's camera motion, below.)

`SoundHint` is not applied after this: the finder already applied the same
rule with the flight's score as its strength, as the Python report has it.

**Live: one pass, the tracker running about 3 s behind.**
`LiveArrowTracker` / `RecordingPipeline`:

- The engine's in-order thread runs `CandidateStage` on every frame as it
  arrives. (The design said the motion thread; the tracking thread was
  simpler and is not the bottleneck: 4-5 ms a frame on the Mac.)
- On the same thread, `LiveFinder` keeps the table and, every 10 frames,
  runs the batch finder over its last 300 rows (positions in each scene's
  own reference, chained from the scene's first frame as the batch chains
  them, so the numbers are the batch's). A flight is committed once its seed
  frame is 90 frames behind the newest frame, and never withdrawn; a flight
  starting within `merge_s` of a committed one is not committed. At the end
  of the recording, everything left is decided.
- Frames wait in a delay line until every flight that could seed at them is
  committed, then go to the `Engine`. The line keeps only the blurred gray
  frame, the matrix and the frame kind (about 2 MB at 1080p, so about
  180 MB for 90 frames); the `Engine` stage rebuilds the aligned frame and
  pair difference from the previous gray frame and the matrix, which gives
  the same pixels `MotionStage` gave.
- Releases heard so far are passed to the finder as the microphone hears
  them, so `hears` is causal: a medium flight committed before the first
  heard strong flight is kept. This is the one rule that differs from an
  upload, apart from the camera frames themselves (the file is a re-encode).
  (Built: at stop the rule is applied to the whole recording after all; see
  "what was measured" below.)
- The live counter therefore lags the arrow by about 3 s plus the landing
  wait (up to 1.2 s). At stop, the delay line drains: up to 100 frames of
  tracking (90, plus up to 10 since the finder last ran).

**What parity checks.** `port_parity.py --acquire trajectory` compares the
candidate tables and the finder's flights (frames and points) between Python
and the engine on every clip, then the trajectory-mode traces and reports,
in stages A, B and S. Stage L checks the live pass's flights and shots
against Python's batch.

### Trajectory acquisition on the phone: what was built (2026-10-29)

**1. The beam path caught up.** The engine mirrored motion_tracker.py blob
`0231160`; it now mirrors `93e6261`. What was ported:

- `LandingWatch` (`landing_watch.cpp`): the second, wide beam that finds an
  arrow by its landing, with `after_landing` and `already_reported`.
  Python tells beam hypotheses apart by object identity; `Tracklet` now
  carries an `id` and the `parent` it was extended from to stand for it.
- The wobble search: up to 6 lines a frame, either end may be the pivot, the
  "nothing past the tip" test, `_wobble_consensus`, the robust tip quarter,
  and `_trace_tip` (cv::remap of float32 points, as cv2.remap).
- `FramePatch.residual` with a shake tolerance (`impact_tolerance`).
- Completed shots now follow camera motion (`ShotResult::apply_affine`),
  since `after_landing` and `already_reported` ask where they are now.
- The report's `found_by` and `acquire`, and the trace's `landing_searches`.

numpy's NEP 50 rules decide many roundings here: a Python float meeting a
float32 array or scalar is float32, comparisons included. The port follows
them line by line.

**2. The trajectory finder.** As designed above:

| File | What it is |
|---|---|
| `candidates.hpp/.cpp` | `CandidateStage` and `CandidateTable` (with a binary save/load for `arrow-track`) |
| `trajectory_finder.hpp/.cpp` | The batch finder (segments, recurrence, seeds, growth with the shake rule, scoring, sound and merge and settle rules), `seedings` (finder_flights), and `LiveFinder` |
| `engine.hpp/.cpp` | `Acquire::Trajectory` and `Pass::{Track, Candidates, Live}`; flight seeding and hand-over; the live delay line |
| `include/arrow_engine.h`, `c_api.cpp` | `AEConfig.acquire`/`.pass`; `ae_find_flights`, `ae_give_flights`, `ae_flights_json`, `ae_save_candidates`, `ae_load_candidates`, `ae_add_sound`; new stats |
| `ArrowTracker.swift` | `Configuration.acquire`/`.pass`, `findFlights`, `giveFlights(to:)`, `flightsJSON`, `addSound(at:)` |
| `ArrowAnalysis.swift` | Uploads: sounds, two passes, no `SoundHint` for trajectory shots (`heardAt` is still set) |
| `LiveArrowTracker.swift` | Live pass by default; `heard(at:)` passes releases to the finder |
| `arrow-track` | `--acquire`, `--finder-sounds`, `--flights-out`, `--candidates-out`/`--candidates` (two runs for `--raw-gray`), `--live` |
| App: `RecordingPipeline.swift`, `AnalyzingView.swift` | Releases go to the live tracker as heard; `SoundHint` only for beam shots; debug lines show the finder |

The default acquisition is now `trajectory` everywhere in the engine's Swift
API except `ArrowTracker.Configuration` itself (`.beam`, so a bare
configuration still means the original engine).

**3. Parity.** `tracker/port_parity.py` now takes `--acquire beam
trajectory` (both by default) and a fourth stage, L (live). For
trajectory, stages A and B also compare the candidate tables with
`candidates.py`'s cache, row by row and blob by blob, and the finder's
flights, frame by frame and point by point. session1's regression is now
judged by the engine's report scoring exactly as Python's own report does,
not by the regression baseline: the baseline is now the trajectory result
(41 found, 5 false), so the beam path always "regresses" against it.

### Trajectory acquisition on the phone: what was measured (2026-10-29)

**Parity** (`port_parity.py`, engine mirroring motion_tracker.py `93e6261`,
candidates.py `159ab19`, trajectory_finder.py `776ae20`):

| Clip | beam A / B | trajectory A / B | trajectory L (live) |
|---|---|---|---|
| session1 | traces identical; 60/60 shots, landings to 0.0 px; regression 32/42 found, 10 missed, 28 false, as Python's | 160,088 blobs identical; 47/47 flights identical; traces identical; 46/46 shots; regression 41/42 found, 1 missed, 5 false, as Python's (0 lost, 0 gained against the baseline) | flights identical; 46/46 shots, all identical to the two-pass shots |
| EX1 | identical, 1 shot | 101 blobs, 2 flights, 2 shots, identical | identical; trace byte-identical to the two-pass trace |
| EX2 | identical, 1 shot | 462 blobs, 1 flight, 1 shot (landing seen), identical | identical; trace byte-identical |
| EX3 | identical, 0 shots | 87 blobs, 3 flights, 3 shots, identical | identical |
| EX4 | identical, 1 shot | 221 blobs, 2 flights, 2 shots, identical | identical |

Stage S (iOS simulator, iOS OpenCV slice): identical for both
acquisitions on every clip. session1: beam traces identical, 60/60 shots;
trajectory flights and traces identical, 46/46 shots; both score as
Python's reports do. (6,113 frames took 161 s for the beam and 247 s for
the two trajectory passes in the simulator.)

**The live finder's one difference, and its fix.** Live, the sound rule can
only use what has been heard so far. On session1 the first strong heard
flight starts at frame 1914, so the live pass first committed three medium
flights nobody heard (frames 290, 845 and 947, scores 12.3, 8.7 and 6.3)
that the batch drops; they became three extra shots. `LiveFinder::finish`
now applies the rule to the whole recording at stop and withdraws such
flights, and the engine drops their shots and renumbers the rest. With that,
the live pass ends with exactly the batch's 47 flights and 46 shots. While
recording, those shots were counted (as the beam's unheard shots were
before `SoundHint` ran at stop), and the trace differs from frame 292 on.

**Speed on the Mac (M1 Pro), session1, 6,113 frames, `arrow-track
--pipeline`:**

| Run | Wall time | Per frame |
|---|---|---|
| Beam (for comparison) | 85 s | prepare 19.5 ms (parallel), motion 5.2, tracking 13.4 |
| Trajectory upload, two passes | 123 s (first pass 53 s); 105 s once the second pass reuses the motion | second pass: motion 5.1, tracking 10.9; reusing: motion 2.4, tracking 9.0, stabiliser 0 |
| Trajectory live, one pass | 114 s | motion 5.1, tracking thread 17.6 (candidates 7.7, finder 0.6, tracking the rest); at most 100 frames waited for the finder |

The beam took 58 s on 2026-10-11; LandingWatch is most of the difference.
Live, the tracking thread now carries the candidate stage too. It is the
pipeline's slowest in-order stage, at 17.6 ms on the Mac against a 33 ms
budget at 30 fps. Moving the candidate stage to the motion thread (5 ms)
would balance them. Not measured on the phone.

**Simulator (iPhone 18 Pro, iOS 27).** The app builds with no warnings from
the app or the engine. Uploading EX2 ran both passes (552 frames, 32.6 s in
the simulator): "1 arrow, landings seen", one flight. The reel played the
shot ("SHOT 1 OF 1"), then the summary with the landing ringed and
numbered on the near bale's target face. Live recording was not tried in
the simulator.

### The upload's second pass reuses the camera motion (2026-10-29)

The first pass already measures every frame's camera motion: the table keeps
each frame's kind (first, duplicate, moved) and stabiliser matrix. The
tracking pass now takes them from there (`MotionStage::replay`, given by
`ae_give_flights` / `giveFlights(to:)`) instead of running the stabiliser
again: no feature detection in the workers, no optical flow or RANSAC in the
motion stage. The aligned frame and the pair difference are still built,
from the same matrix, so they are the same pixels. The duplicate test still
runs on every frame and must agree with the record, which shows the second
decode gave the first's frames; a frame that disagrees fails the analysis.
Both passes must use the same stabilise setting.

Measured on the Mac:
- EX1: the tracking pass went from about 6 s to 2.8 s, with a trace and
  report byte-identical to before.
- session1: the whole upload went from 123 s to 105 s (first pass 50 s,
  tracking pass 70 s to 55 s), report byte-identical. The tracking pass is
  now limited by the tracking itself (9 ms a frame, in order).
- port_parity.py (all clips, both acquisitions, stages A, B, S and L)
  passes with no difference anywhere; the simulator's tracking pass shows
  stabiliser and preparation time near zero (prepare 0.5 ms a frame).

### Uploads larger than 1080p are analysed at 1080p (2026-10-29)

On the user's iPhone 14 Pro, analysing a 12 s 4K library video took 308%
CPU and 1.24 GB. Three changes to `ArrowAnalysis`, mirrored in `arrow-track`
so that it still analyses as the app does:

1. **Decode at 1080p.** A video whose shorter side is over 1080 is decoded
   at 1080, scaled by the decoder itself (`kCVPixelBufferWidthKey` and
   `HeightKey` on the track output; `ArrowAnalysis.maximumShortSide`,
   `VideoTrackInfo.reducedSize`). 1080p and smaller decode with the same
   settings as before.
   - Why this keeps accuracy: the motion detector's settings already scale
     with the picture diagonal, but the trajectory finder has fixed pixel
     settings tuned on 1080p (`recur_px`, `seed_area`, `seed_min_speed`).
     Every regression and parity clip is 1080x1920.
   - `arrow-track --full-size` decodes at the file's own size, for
     comparison.
2. **Release the first pass early.** The first pass's pipeline is released
   once its flights and camera motion are copied to the second. Before,
   it held up to 32 frame copies through the second pass, at 12 MB each
   at 4K.
3. **Shorter queue.** The analysis queue holds `workers + 4` frames instead
   of 32 (`ArrowAnalysis.queueCapacity`). A file waits for room, so a deep
   queue only held memory. Live recording keeps its own queue.

**Speed and memory.** Measured on the Mac (M1 Pro, 3 workers) on the user's
three 4K HEVC iPhone clips: `IMG_0064.MOV` to `IMG_0066.MOV`, 30 fps
portrait, in the repo root and not in git.

| Clip | Before: wall, CPU, peak | After: wall, CPU, peak |
|---|---|---|
| IMG_0064 (14.6 s, 1 arrow) | 26.6 s, 128 s, 1.94 GB | 8.2 s, 33 s, 0.38 GB |
| IMG_0065 (11.9 s, 1 arrow) | 21.1 s, 104 s, 1.93 GB | 6.6 s, 27 s, 0.39 GB |
| IMG_0066 (7.2 s, no archery) | 493 s, 431 s, 24.7 GB; 6 false shots | 82 s, 88 s, 8.0 GB; 8 false shots |

Peak memory on IMG_0064, adding one change at a time:

| Change | Peak memory |
|---|---|
| Before | 1.94 GB |
| Release the first pass early | 1.53 GB |
| Plus the shorter queue | 1.19 GB, still at 4K |
| Plus 1080p | 0.41 GB |

The shot was identical at every step except the switch to 1080p.

The shorter queue costs no time. At 1080p, IMG_0064 and IMG_0065 take
the same wall time (within 0.3 s over two runs each) with 7 or 32
frames, and about 70 MB less memory.

**On the phone.** The user ran a debug build from Xcode on an iPhone 14 Pro
and uploaded 4K library videos. These figures are read off Xcode's gauges
(two uploads):

| | Before | After |
|---|---|---|
| Peak memory | 1.24 GB | 258 MB |
| CPU per upload | not timed | up to about 330%, for about 25-29 s |
| Energy impact | Very High | High |

The thermal state stayed nominal. The phone runs about 4x slower than the
M1 Pro, which takes 6.6-8.2 s on these clips. The debug line's exact
analysis time was not collected.

**Checks.**
- `port_parity.py --stage A B L` passes on every clip for both
  acquisitions, with identical traces. session1's trajectory regression
  is 41/42 found, 5 false, 0 lost, 0 gained.
- `swift test` passes 28 tests; 1 is skipped (the simulator parity test).
- Stage S was not rerun. `ParityClipTests` decodes without a size, as
  before.

**Accuracy.** Both arrows are found at 1080p.
- IMG_0065: same impact frame. The landing is 5.7 px away, and the path
  is a median 4.9 px away (1080p pixels).
- IMG_0064: the path is a median 8.7 px away (max 31.5), and the impact is
  3 frames earlier (395 against 398).
  - At 4K the landing was estimated. Mapped onto frame 415 by aligning
    the frames, it falls on bare grass in front of the backstop, where
    nothing changed.
  - At 1080p it is a persistent landing on the backstop curtain, next to
    where the curtain moved.

**Fixed 2026-11-02 (see the next section): the finder blew up on a cluttered, shaking clip at any size.**
IMG_0066 is a hand-held walk through brush: 69 scenes at 1080p, 139 at
4K.
- Blobs per usable frame: a median of 725 and up to 2171; session1
  averages 26. 617 of the 725 are seedable.
- `seeds()` tries every seedable triplet over three frames, up to about
  4e10 here. `all_flights` holds the time and memory, as sampled.
- At 8 GB even at 1080p, a phone would kill the app.
- Bounding this changes the finder, so it goes into
  `trajectory_finder.py` first, with `shot_regression.py`, then into the
  port, with `port_parity.py`.

### Busy clips, a memory guard and engine speed (2026-11-02)

**1. The finder is bounded on busy frames.** `seeds()` tried every triplet
of seedable blobs over three frames and kept them all. Now:

- At most `seed_max` (40) of a frame's seedable blobs seed: the strongest
  by peak, ties in blob order (`np.argsort(-peak, kind="stable")`, a
  `std::stable_sort` in C++). The others may still join a flight.
- Seeds are yielded (Python) or visited (C++) as they are found, not
  stored. The order is unchanged, so this part alone changes nothing.

Steady clips rarely come near 40. Most seedable blobs in one frame:

| Clip | Most | 99th percentile |
|---|---|---|
| session1 | 382, in one-frame bursts | 4 |
| IMG_0064 | 130 | 6 |
| IMG_0065 | 50 | 14 |
| EX1-4, 0908-1..4 | 33 | 15 |
| IMG_0066 (1080p) | 1531 | 1365 |

So the chosen flights are the same as before on session1, EX1-4, 0908-1..4,
IMG_0064 and IMG_0065; only flights that were never chosen differ.
session1's flights that differ all come from a burst at frames 2683-2687
(89.5 s), between shots 12 and 13.

- `shot_regression.py --path`: 46 reported, 41/42 found, 1 missed (#16),
  5 false, path 40/42. Against the baseline: 0 lost, 0 gained, false +0.
  The report's shots are identical to the previous finder's. The baseline
  file is unchanged; nothing in it moved.
- `test_trajectory_finder.py` has a test with 150 seedable blobs a frame
  and an arrow among them.

Measured at 1080p with `arrow-track --pipeline` and `/usr/bin/time -l`, with
everything in this section (the speed changes below too). Before and after
ran side by side on the same Mac, which other sessions kept busy (load
average 400-600), so the wall times are rough:

| Clip | Peak memory | Instructions retired | CPU time | Wall time | Shots |
|---|---|---|---|---|---|
| IMG_0064 (1 arrow) | 376 -> 374 MB | 286e9 -> 259e9 | 28.9 -> 27.1 s | 46.2 -> 43.3 s | 1 -> 1, identical |
| IMG_0065 (1 arrow) | 375 -> 366 MB | 237e9 -> 216e9 | 24.5 -> 22.6 s | 25.8 -> 23.8 s | 1 -> 1, identical |
| IMG_0066 (no archery) | 5.60 GB -> 467 MB | 913e9 -> 175e9 | 82.8 -> 18.4 s | 189 -> 20.5 s | 8 -> 7, all false |

The Python finder needs 143k seeds and 4.3k growths on it (12.7 s in
Python). Without the bound it cannot run.

**2. A memory guard.** The candidate table grows with the clip, about 80
bytes a blob. It now stops at `kCandidateLimit` (`engine.hpp`): 4 million
blobs, about 320 MB.
- That is over an hour of session1-like footage (26 blobs a frame), but
  about 3 minutes of IMG_0066.
- An upload's first pass stops decoding once the table is full, and
  `ArrowAnalysis` throws `Failure.tooMuchMotion` ("Too much movement to
  find arrows"), which conforms to `LocalizedError`.
- A live recording stops finding new flights. Frames no longer wait for
  the finder, and the shots already committed are kept.
- C API: `ae_candidates_full` (safe from any thread), `ae_find_flights`
  returns -2, `AEStats.candidates_full`, and `ae_set_candidate_limit` for
  tests. Swift: `ArrowTracker.candidatesFull`, `Stats.candidatesFull`,
  `setCandidateLimit`. `arrow-track --candidate-limit N` exits 3.
- IMG_0066 with `--candidate-limit 50000`: the upload stops at frame 79
  with the error, at 0.40 GB. Live runs to the end and reports the full
  table.
- Normal clips never reach the limit, so their output is unchanged.
- The app shows any analysis error other than `.noVideo` as "Couldn't read
  this video". It could show `Failure.tooMuchMotion`'s own text instead.
  That is in `AnalyzingView.swift`, which this change does not touch.

**3. Engine speed, output byte for byte.** Two changes, both in the
tracking stage, the pipeline's slowest in-order step:

- `bounded_residual` (`detection.cpp`) builds main()'s residual in one
  vectorisable pass: truncating the float background, the absolute
  difference and the valid-bounds mask. It used to take a scalar loop over
  every pixel, a full-frame `absdiff`, a zeroed frame and a copy, in both
  the tracker and the candidate stage. `fraction_above` compares bytes
  (a whole pixel is above `level` exactly when it is above
  `floor(level)`), and its two copies are now one.
- `find_candidates` checks the area gate with `contourArea` before building
  the `Candidate`, so specks skip the moments and `minAreaRect`.

Reports, traces and flights are byte-identical to the previous engine
(`arrow-track --pipeline`) on EX1-4, session1, IMG_0064 and IMG_0065. On
IMG_0066 they are identical to the bounded finder's without these two
changes. Per-frame tracking, both runs side by side on the same busy
machine:

| Clip | Tracking, ms a frame | Instructions retired |
|---|---|---|
| session1 | 15.7 -> 13.0 | 4077e9 -> 3799e9 (-7%) |
| EX1 | 10.4 -> 9.1 | -5% |
| EX2 | 6.5 -> 4.3 | -5% |
| EX3 | 7.1 -> 6.1 | -4% |
| EX4 | 9.8 -> 6.7 | -5% |
| IMG_0065 | 21.7 -> 16.9 | -9% |

Most of the remaining work is decoding, optical flow and other OpenCV
calls.

Looked at and left alone:
- `HoughLinesP` in the landing search: 43 of about 15,000 samples on
  IMG_0064, and an OpenCV call whose result depends on its input's origin.
- Copies between stages: each frame is copied once, into the queue.
- Decoding: already 420v without copying, scaled by the decoder.
- Fresh frame buffers each frame, such as the 8 MB float background warp:
  about 143 page reclaims a frame on EX1 and 4 s of system time against
  38 s of user time. Reusing them is possible but a small gain.

**4. Test videos.** `tracker/media.py` finds them in `$ARCHERRY_MEDIA`,
else `~/Code/code/archerry-media`, else the repo root. `shot_regression.py`,
`port_parity.py`, `failure_audit.py` and `landing_clips.py` use it.

**5. Removed.** `TargetWatch.swift`, `LandingFinder.swift` and
`GrayImage.swift` were compiled into the app but used only by each other.
They are gone, with `ios/Tools/LandingCheck`, `tracker/landing_check.py` and
its baseline. `ios/README.md` still describes them in its feature table;
it describes the sound-only design throughout and needs rewriting as a
whole.

### Running the checks

```bash
.venv/bin/python tracker/port_parity.py            # both acquisitions, stages A, B, S and L, all clips
.venv/bin/python tracker/port_parity.py --stage A B L  # Mac only, no simulator
.venv/bin/python tracker/port_parity.py --acquire trajectory --clips EX1 EX2 EX3 EX4
cd ios/ArrowEngine && swift test                   # engine and reel tests on the Mac
cd ios/ArrowEngine && xcodebuild test -scheme ArrowEngine-Package \
  -destination 'id=D663B1E6-62EB-4D0B-9782-ECBD1FB45B9F' -derivedDataPath .build/xcode   # same, iOS simulator
```

Stage S picks an iPhone simulator on the newest iOS runtime (`--simulator`
overrides). The videos come from `$ARCHERRY_MEDIA` (see `tracker/media.py`).
The app build:

```bash
cd ios && xcodegen generate && xcodebuild -project Archerry.xcodeproj -scheme Archerry \
  -sdk iphonesimulator -destination 'id=D663B1E6-62EB-4D0B-9782-ECBD1FB45B9F' -derivedDataPath build build
```

The destination is the iPhone 18 Pro simulator (iOS 27). "iPhone 17 Pro" is
ambiguous on this Mac, so use the id. Rebuilding OpenCV from scratch takes
about 30 minutes; a slice group whose flags are unchanged is reused.

## Files

### New: the engine package, `ios/ArrowEngine/`

| File | What it is |
|---|---|
| `Package.swift` | C++ target (`-O2 -ffp-contract=off` even in Debug), Swift API, `arrow-track` CLI, tests |
| `scripts/build-opencv.sh` | Builds OpenCV 5.0.0 from source into `Vendor/` (gitignored) as a static-library xcframework. iOS and macOS are separate builds; iOS gets LAPACK and carotene; every slice is checked to be built as the wheel is |
| `Sources/CArrowEngine/include/arrow_engine.h` | The C API: `ae_create`, `ae_push`, `ae_push_ycbcr`, `ae_skip`, `ae_finish`, shots, report, trace, stats, self-test |
| `Sources/CArrowEngine/src/*.cpp` | The port. Each function names the Python function and line it mirrors. `port_version.hpp` holds the blob hashes of the three Python files it mirrors (motion_tracker.py `93e62619…`, candidates.py `159ab198…`, trajectory_finder.py `2b6ffb27…`) |
| `Sources/CArrowEngine/src/landing_watch.cpp`, `candidates.cpp`, `trajectory_finder.cpp` | LandingWatch; the candidate stage and table; the trajectory finder and `LiveFinder` (2026-10-29) |
| `Sources/CArrowEngine/src/player_gray.cpp` | The exact YUV-to-gray conversion |
| `Sources/ArrowEngine/ArrowTracker.swift` | Swift wrapper |
| `Sources/ArrowEngine/VideoFrameReader.swift` | AVAssetReader decode (420v), rotation from the track transform; optionally scaled by the decoder (`reducedSize`) |
| `Sources/ArrowEngine/ArrowAnalysis.swift` | Whole-file analysis for uploads; stride 2 above 45 fps; larger than 1080p decoded at 1080p; a queue of `workers + 4` frames |
| `Sources/CArrowEngine/src/pipeline.cpp` | `Pipeline`: worker threads prepare frames, one thread runs `MotionStage`, one tracks; frames wait in a queue of copies. `ae_pipeline_*` in the C API |
| `Sources/CArrowEngine/src/frame_convert.cpp` | Camera/decoder planes to the upright gray (player gray with chroma, the fitted LUT without) |
| `Sources/ArrowEngine/ArrowPipeline.swift` | Swift wrapper for the pipeline; `push(pixelBuffer:wait:)`, `finish()`, shots handed over on the tracking thread |
| `Sources/ArrowEngine/LiveArrowTracker.swift` | Live tracking. It takes one frame per 1/30 s slot and copies it into an `ArrowPipeline`; frames queue (300 MB, about 3 s of 1080p) while the tracker is busy. Only when the queue is full is a frame dropped; `needsReanalysis` is set if a run of 2+ frames, or more than 1%, was dropped |
| `Sources/ArrowEngine/TrackedShot.swift` | The app's shot model: times in seconds, positions as fractions of the upright picture, path, `landingSeen` |
| `Sources/ArrowEngine/HighlightReel.swift` | Composition plus custom compositor. Per shot: 1 s lead-in, the flight 4x slower, a 1.2 s tail. Then a 3 s summary. `playerItem()` is the plain composition (Xcode 27 bug, above) and `drawOverlay(in:at:)` draws the marks for any reel time; export and still images use the compositor |
| `Sources/arrow-track/main.swift` | Mac harness: `--source`, `--raw-gray W H`, `--report`, `--trace`, `--stride`, `--fps`, `--highlight`, `--dump-gray`, `--sounds` (applies `SoundHint` to the report), `--pipeline [--workers N] [--capacity N]` (as the app runs it), `--full-size` (no 1080p limit), `--selftest` |
| `Tests/ArrowEngineTests/HighlightReelTests.swift` | A synthetic portrait clip: the reel's plan, the overlay, that the player item plays upright, and that the export is upright with the landing drawn in. Run on the Mac and in the simulator |
| `Tests/ArrowEngineTests/ParityClipTests.swift` | Stage S of `port_parity.py`, through `ArrowPipeline`; skipped unless it sets `ARROW_PARITY_JOBS` |
| `Tests/ArrowEngineTests/PipelineTests.swift`, `LiveArrowTrackerTests.swift` | A synthetic shaking scene with one arrow: the pipeline (1 and 3 workers, a full queue) and the live tracker (30 and 60 fps) give the single-threaded trace and report exactly |
| `Sources/ArrowEngine/ShotSoundDetector.swift`, `AudioSamples.swift` | Moved from the app unchanged, made public |
| `Sources/ArrowEngine/SoundHint.swift` | The sound rule (step 5), and `ShotSoundDetector.sounds(in:)` for a file's sound track |
| `Tests/ArrowEngineTests/SoundHintTests.swift` | The rule's window, weakness and strong-shot condition |

### New: `tracker/port_parity.py`

Stages A, B, S and L, for `--acquire beam` and `trajectory`, cached in
`captures/parity/<motion_tracker.py hash>/` (trajectory: under
`trajectory-<candidates.py hash>-<trajectory_finder.py hash>/`).

### Changed: Python, `tracker/motion_tracker.py`

Adds `--trace`, `--stride` and `weak_acquisition`. No detection change.

### Changed: app, `ios/Archerry/`

| File | Change |
|---|---|
| `project.yml` | Adds the local `ArrowEngine` package |
| `Models/RecordedSession.swift` | `shots: [TrackedShot]` replaces `shotTimes`/`landings`; `SessionShot` removed |
| `Models/ProfileSessionStore.swift` | Sessions store `shots` and `engineVersion`; `setShots(_:forAsset:)`; `addRecorded(..., shots:)` |
| `Services/LibraryVideo.swift` | Renamed from `VideoShotFinder.swift`. Loads library videos; the sound counting is gone |
| `Services/RecordingPipeline.swift` | Live tracker fed after each frame is written. TargetWatch is gone. Sound applies `SoundHint` to the shots after stop. At stop, the tracker catches up while the writer closes the file |
| `App/Rehearsal.swift` | Debug builds: `-rehearse <clip>` plays a clip from Documents/Rehearsal through the writer and live tracker, then analyses it as an upload, and quits |
| `Services/SessionRecorder.swift` | Shots come only from the tracker. `stopRecording()` returns a `Recording` (session, `needsReanalysis`, debug note, report) |
| `Features/Analysis/AnalyzingView.swift` | Runs `ArrowAnalysis` (tracker, then `SoundHint`) for library videos and for re-analysing recordings |
| `Features/Highlights/HighlightsView.swift` | Plays the reel. The shot strip seeks. Buttons: Save Highlight (export to Photos), and Save Full Video for recordings. Debug builds also show the engine's ms/frame and a share button for the report |
| `Features/Highlights/ReelPlayer.swift` | New. Looping AVPlayer that follows the current shot; `ReelView` draws the reel's marks over the plain picture at the player's time |
| `Features/Capture/CameraStageView.swift` | Toast and counter per tracked arrow; landing marked on the preview |
| `Features/Capture/RecordSessionView.swift` | Re-analyses the file when live tracking fell behind; saves shots with the session |
| `Features/Profile/ProfileView.swift` | An analysed saved session reopens as its highlights |
| `Resources/PrivacyInfo.xcprivacy` | Declares the file-timestamp API for OpenCV's `stat()` |

`TargetWatch.swift`, `LandingFinder.swift` and `GrayImage.swift`, with
`ios/Tools/LandingCheck` and `tracker/landing_check.py`, were removed on
2026-11-02.

## What is left, in order

1. ~~Get the app building.~~ Done.
2. ~~Simulator check.~~ Done. The upload and the reel work. Live works
   until it falls behind; see "Live rehearsal in the simulator". Save
   Highlight was not pressed in the simulator, because it asks for Photos
   access; the export it runs is covered by `HighlightReelTests`.
3. **Device benchmark (on the iPhone 14 Pro).** Now two passes for an
   upload, and live a candidate stage, the finder and a delay line of about
   100 gray frames (about 200 MB at 1080p) on top of the 300 MB frame
   queue. Measure memory as well as time. Run the rehearsal on
   session1 (see "Live tracking keeps up"), or upload session1 and read the
   debug line on the highlights screen. What matters now is the tracking
   stage's ms/frame (the pipeline's bottleneck) and the most frames queued.
   The LK pyramids are already reused.
   - Tracking at 25 ms/frame or less, nothing dropped: live is fine.
   - Above that, or frames dropped: try `-ArrowWorkers`/`-ArrowOpenCVThreads`,
     or skip stabilisation on a tripod (check that in Python on EX1-4 first).
   - The phone's results must match the Mac's. Score the shared session1
     report with `.venv/bin/python tracker/shot_regression.py --report <file>`
     and compare its shots with `captures/parity/<hash>/engine/session1.B.json`.
     The simulator proves the iOS build matches, but on the Mac's CPU.
     Accelerate's `cblas_dgemm` (the stabiliser's refinement) runs on the
     phone's own CPU, which is the one link not yet checked.
4. **Live test on device.** Record on a tripod. Check the debug line for
   dropped frames, the most queued, the most frames waiting for the finder
   and the time from stop to ready, and that toasts and markers appear (now
   about 3 s after each arrow). Not done in the simulator either for the
   trajectory finder: the live pass is checked by stage L and
   `LiveArrowTrackerTests`, from files. Pull the .mov with devicectl and compare
   against `arrow-track --stride 2 --pipeline`.
5. ~~Sound hint rule (phase 7).~~ Done, with one change to the planned
   rule. `ShotSoundDetector` and `AudioSamples` are now in the package, and
   `SoundHint` applies the rule. A shot is weak when it has
   `weakAcquisition` or 4 or fewer visible points. A weak shot is kept only
   if a release was heard within [start−1.2 s, start+0.3 s]; strong shots
   are always kept. **The change:** sound only counts against shots when
   at least one strong shot in the same recording was heard. As planned,
   the rule dropped the real arrow in EX1, EX2 and EX4. Each is a single
   weak shot. EX2 and EX4 hear no sound, because the detector's bar stays at
   38.75 dB until it hears a first shot. EX1 hears its release 1.28 s before
   the arrow comes into view.
   - session1 (`arrow-track --sounds`, scored by `shot_regression.py`): 33
     shots reported, 28/42 found, 0 lost, 0 gained, false 18 -> 5. All 13
     dropped shots were false: 65.40, 86.80, 87.80, 106.60, 108.00, 112.37,
     116.60, 127.00, 157.23, 178.60, 179.33, 184.53 and 199.17 s.
   - EX1, EX2 and EX4 keep their arrow; EX3 has none, as before.
   - Other options measured: a 1.6 s window without the strong-shot
     condition gave false 18 -> 7 but kept only EX1; 2.0 s gave 18 -> 9.
   - The app applies it to uploads and re-analysis (`ArrowAnalysis`, using
     the sensitivity setting) and to live recordings after stop
     (`RecordingPipeline`). The live counter during recording still counts
     every tracked flight. The debug line shows the sounds heard and how
     many shots were dropped.
   - The Python player does not apply it; it is not a tracker change, so
     the regression baseline is unchanged.
6. **Example clips (phase 8).** Python misses EX3 (birds in the sky during
   the flight). EX2 and EX4 put the landing on a swaying wire beside the
   bale; session1 shots 2-3 land on the same wire. EX1 is found, but only
   just: its third flight point measures 32.02 against the weak line of 32
   (see above). To fix:
   - Add `tracker/regression/examples_truth.json`: one shot per clip,
     landing on the bale at x 255-665, y 1480-1745.
   - Add `tracker/examples_check.py`.
   - Fix in Python, with `shot_regression.py` showing nothing lost.
   - Mirror each fix into C++, then run `port_parity.py`.
7. Clean up dead code and update the READMEs and AGENTS.md: a Python
   detection change must be mirrored in C++ and pass `port_parity.py`,
   all three stages. Both READMEs still describe the sound-only design.

## Rules that still apply

- Every change to detection or tracking must pass
  `.venv/bin/python tracker/shot_regression.py` (about 8 min). Report found,
  missed and false, plus lost and gained. Never lose a baseline shot without
  the user agreeing.
- A tracker change goes into Python first, then C++, then `port_parity.py`
  must pass (both acquisitions, all stages, traces identical), then
  `port_version.hpp` is updated to the new `git hash-object` of each of
  `tracker/motion_tracker.py`, `tracker/candidates.py` and
  `tracker/trajectory_finder.py`. port_parity.py warns for each file whose
  hash has moved.
- A change to the OpenCV build must pass stage S too: the iOS slice is a
  separate build, and the Mac stages never run it.
- `xcodegen generate` after adding files. `DEVELOPMENT_TEAM` is now in
  `project.yml`, so regenerating no longer wipes it.
- A speed change in the engine alone must leave `arrow-track --trace` and
  `--report` byte-identical on session1 and the example clips.
- Commit only when the user asks.
