# Archerry

Analyses archery shots from video: where each arrow landed, how it flew, and
whether groups are tightening over time.

## Layout

| Path | What it is |
| --- | --- |
| `tracker/` | The detection algorithm — Python + OpenCV. `motion_tracker.py`, plus the test suite. |
| `ios/` | The iPhone app — SwiftUI, follows system appearance, portrait. See [ios/README.md](ios/README.md). |
| `docs/` | Architecture and cost notes. |

The phone runs the same tracker, ported to C++ on the same OpenCV
(`ios/ArrowEngine`), on recordings and uploads; sound is only a hint. Both
write the same report JSON (`--report`), and `tracker/port_parity.py` checks
that they agree.

The test videos (`session1.mp4`, `example_videos/`, `IMG_*.MOV`) are not in
git. The scripts look for them in `$ARCHERRY_MEDIA`, else in
`~/Code/code/archerry-media`, else in the repo root (`tracker/media.py`).

## Running the tracker

```bash
.venv/bin/python tracker/motion_tracker.py --source path/to/video.mp4
```

The player opens in a large, laptop-friendly primary view. Use the visible
buttons or keyboard shortcuts in the right-hand control rail:

- `f` toggles full screen.
- `1` shows the original video with tracking overlays.
- `2` shows the stabilised previous frame.
- `3` shows the background residual.
- `4` shows the current grayscale frame.
- `5` shows all four diagnostic views together; `v` cycles through them.
- `space` pauses or resumes; `.` advances one frame while paused.
- `j` / `l` or the arrow keys seek backward / forward five seconds.

When a file finishes playing (or you quit after detecting shots), the tracker
saves a short recap to `captures/<video-name>_landings.mp4`. It shows every
detected landing on the last frame of its scene. If the clip changes camera
views, the recap includes one segment for each view that contains shots. Each
marker shows the shot number. Red marks are confirmed landings; orange marks
are estimates. The saved path is printed.

To launch directly in full screen or in the diagnostic grid:

```bash
.venv/bin/python tracker/motion_tracker.py --source path/to/video.mp4 --fullscreen
.venv/bin/python tracker/motion_tracker.py --source path/to/video.mp4 --view grid
```

For a headless run that writes the report instead of opening a window:

```bash
.venv/bin/python tracker/motion_tracker.py --source path/to/video.mp4 --headless --report shots.json
```

To create the landing recap during a headless run, give it an output path:

```bash
.venv/bin/python tracker/motion_tracker.py --source path/to/video.mp4 --headless --report shots.json --landings-output captures/landings.mp4
```

`--output` still writes the full annotated playback video as shots are found.

### How flights are found

For a video file the tracker finds flights with the trajectory finder
(`tracker/trajectory_finder.py`). The finder looks at about 0.6 s of frames
at a time, so it can follow an arrow that slows as it flies away from the
camera. Each flight it finds starts a track, and that track's landing is then
searched for as before. Before the first run on a clip, the tracker builds the
clip's candidate cache, `captures/<video-name>_candidates.npz`. This means one
extra pass over the whole video before anything is shown; later runs reuse
the cache. When `captures/<video-name>_sounds.json` exists, the finder uses
its release times as a hint.

A camera (`--source 0`), or a run with `--scale` or `--stride`, uses the older
frame-by-frame beam, which is also what the phone's engine runs. Choose either
one with `--acquire trajectory` or `--acquire beam`.

## Tests

```bash
.venv/bin/python -m unittest discover -s tracker
```

### Shot regression

`session1.mp4` (in the media folder, not in git) has 42 real shots, listed in
`tracker/regression/session1_truth.json`. After any change to detection or
tracking, run:

```bash
.venv/bin/python tracker/shot_regression.py
```

It runs the tracker on the clip (about 8 minutes) and matches each real shot
to a detected flight. It then compares the result with
`tracker/regression/session1_baseline.json`. It exits 1 if a shot the
baseline found is now missed, or if false detections went up. A shot count
alone would hide a trade: one new miss plus one new false detection leaves
the total unchanged. Options:

- `--report path.json` scores an existing report instead of running the tracker.
- `-v` lists every shot.
- `--update-baseline` records a result that lost nothing. It refuses a
  regression unless `--force` is also given.

## Running the app

```bash
cd ios && xcodegen generate && open Archerry.xcodeproj
```

The Xcode project is generated from `ios/project.yml`, so it is not tracked —
run `xcodegen generate` after cloning or after adding files.
