# Agent notes

## Test videos

`session1.mp4`, `example_videos/` and the `IMG_*.MOV` clips are not in git.
The scripts find them through `tracker/media.py`: in `$ARCHERRY_MEDIA` when
it is set, else in `~/Code/code/archerry-media`, else in the repo root.

## Tracker changes must pass the shot regression

`session1.mp4` (in the media folder, not in git) has 42 real arrow shots, listed in
`tracker/regression/session1_truth.json`. Fixes for one shot have repeatedly
broken others that used to work. So every change to detection or tracking in
`tracker/motion_tracker.py`, `tracker/trajectory_finder.py` or
`tracker/candidates.py` must be checked before it is called an improvement:

```bash
.venv/bin/python tracker/shot_regression.py
```

It takes about 8 minutes. It matches every real shot individually and
compares with `tracker/regression/session1_baseline.json`. It exits 1 if a
shot the baseline found is now missed, or if false detections increased.
It runs the default acquisition, the trajectory finder; the baseline records
which acquisition produced it. Add `--path` to also check that each detection
follows the arrow's labelled positions.

After changing `candidates.py`, delete `captures/session1_candidates.npz`
so that the regression rebuilds it. A cache is reused as long as it was made
from a file with the same name and size.

- Report its numbers with the change: shots reported, real shots found,
  missed, false, and any shot lost or gained against the baseline.
- A bare shot count is not evidence. One new miss plus one new false
  detection leaves the total unchanged.
- Do not trade away a shot the baseline found without the user agreeing to
  it. `--update-baseline` refuses a regression unless `--force` is given.
  Use `--force` only after the user has agreed.
- Refresh the baseline after a result that loses nothing, and commit it with
  the change.
- The user's timestamps for session1 come from a player whose clock runs at
  twice the file's. Halve them to get video seconds; the truth file keeps
  both.

## The phone's engine mirrors the Python tracker

`ios/ArrowEngine` is a C++ port of `motion_tracker.py`, `candidates.py` and
`trajectory_finder.py` on the same OpenCV. A detection or tracking change
goes into Python first and passes the shot regression; then it is mirrored
in C++, and `port_parity.py` must pass on every stage for both acquisitions:

```bash
.venv/bin/python tracker/port_parity.py --simulator <iPhone simulator UDID>
```

- Then set the hashes in `Sources/CArrowEngine/src/port_version.hpp` to
  `git hash-object` of the three Python files.
- Stage S runs the iOS OpenCV slice in the simulator. The Mac stages never
  touch it, and it is built separately, so it can differ.
- A speed change in the engine alone must keep the output byte for byte:
  compare `arrow-track --trace` and `--report` before and after on session1
  and the example clips. The machine is often busy, so compare work
  (`/usr/bin/time -l`: instructions retired, peak memory) rather than wall
  time.
