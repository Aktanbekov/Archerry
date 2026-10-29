# Agent notes

## Tracker changes must pass the shot regression

`session1.mp4` (repo root, not in git) has 42 real arrow shots, listed in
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
