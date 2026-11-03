#!/usr/bin/env python3
"""
Landing check: run the tracker on short clips whose one arrow, and where it
landed, are known, and score each clip.

session1 (tracker/shot_regression.py) checks that shots are found; its
arrows rarely show where they land. These clips do: each arrow arrives in a
handful of frames, lands in a backstop, wobbles and shakes the panels around
it. For each clip this reports whether the arrow was found, how far the
reported landing is from its tip, and how many other shots were reported,
and compares that with tracker/regression/landing_clips_baseline.json.

The clips are example_videos/0908-1.mp4 to 0908-4.mp4 in the media folder
(not in git; see media.py); the
truth is tracker/regression/landing_clips_truth.json.

Usage:
  python tracker/landing_clips.py                    # run all clips (~30 s)
  python tracker/landing_clips.py --update-baseline  # accept this result
  python tracker/landing_clips.py --tracker old.py   # score another copy

Exit status: 0 no regression, 1 regression, 2 could not evaluate.
"""

import argparse
import json
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))
from media import media_path  # noqa: E402
TRUTH = HERE / "regression" / "landing_clips_truth.json"
BASELINE = HERE / "regression" / "landing_clips_baseline.json"
CLIPS = media_path("example_videos")
# A reported flight is the clip's arrow when it starts no earlier than this
# many seconds before the first flight frame, and no later than the impact.
BEFORE_S = 0.25
# A landing this many pixels further from the tip than in the baseline is a
# regression.
LANDING_SLACK_PX = 10.0


def run_clip(clip, directory, tracker):
    report = Path(directory) / (Path(clip).stem + ".json")
    done = subprocess.run(
        [sys.executable, str(tracker), "--source",
         str(CLIPS / clip), "--headless", "--report", str(report)],
        cwd=ROOT, capture_output=True, text=True,
    )
    if done.returncode != 0:
        raise RuntimeError(f"tracker failed on {clip}:\n" +
                           "\n".join(done.stdout.splitlines()[-10:] +
                                     done.stderr.splitlines()[-10:]))
    return json.loads(report.read_text())


def score(truth, report):
    fps = report["fps"]
    first = truth["flight"][0] - round(BEFORE_S * fps)
    ours = [shot for shot in report["shots"]
            if first <= shot["start_frame"] <= truth["impact"]]
    ours.sort(key=lambda shot: shot["start_frame"])
    arrow = ours[0] if ours else None
    error = None
    if arrow is not None and truth.get("tip"):
        x, y = arrow["landing_px"]
        error = round(((x - truth["tip"][0]) ** 2 +
                       (y - truth["tip"][1]) ** 2) ** 0.5, 1)
    return {
        "found": arrow is not None,
        "landing_px": None if arrow is None else arrow["landing_px"],
        "confidence": None if arrow is None else arrow["confidence"],
        "found_by": None if arrow is None else arrow.get("found_by"),
        "landing_error_px": error,
        "false_starts": sorted(shot["start_frame"] for shot in report["shots"]
                               if shot is not arrow),
    }


def compare(results, baseline):
    worse = []
    for clip, now in results.items():
        before = baseline.get(clip)
        if before is None:
            continue
        if before["found"] and not now["found"]:
            worse.append(f"{clip}: the arrow is no longer found")
        if (before["landing_error_px"] is not None and
                now["landing_error_px"] is not None and
                now["landing_error_px"] >
                before["landing_error_px"] + LANDING_SLACK_PX):
            worse.append(f"{clip}: landing {now['landing_error_px']} px from "
                         f"the tip, was {before['landing_error_px']}")
    false_now = sum(len(r["false_starts"]) for r in results.values())
    false_before = sum(len(baseline[c]["false_starts"])
                       for c in results if c in baseline)
    if baseline and false_now > false_before:
        worse.append(f"false shots rose from {false_before} to {false_now}")
    return worse


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--tracker", default=str(HERE / "motion_tracker.py"),
                    help="score another copy of the tracker, e.g. an older one")
    ap.add_argument("--update-baseline", action="store_true")
    ap.add_argument("--force", action="store_true",
                    help="write the baseline even over a regression")
    args = ap.parse_args()

    truth = {item["clip"]: item
             for item in json.loads(TRUTH.read_text())["clips"]}
    missing = [clip for clip in truth if not (CLIPS / clip).exists()]
    if missing:
        print("missing clips: " + ", ".join(missing))
        return 2
    with tempfile.TemporaryDirectory() as directory, ThreadPoolExecutor() as pool:
        reports = dict(zip(truth, pool.map(
            lambda clip: run_clip(clip, directory, args.tracker), truth)))
    results = {clip: score(truth[clip], reports[clip]) for clip in truth}

    for clip, result in results.items():
        if not result["found"]:
            what = "arrow MISSED"
        elif result["landing_error_px"] is None:
            what = (f"arrow found ({result['found_by']}), landing "
                    f"{result['landing_px']} {result['confidence']}, tip not visible")
        else:
            what = (f"arrow found ({result['found_by']}), landing "
                    f"{result['landing_error_px']} px from the tip "
                    f"({result['confidence']})")
        false = result["false_starts"]
        print(f"{clip}: {what}; "
              f"{len(false)} false" + (f" (start frames {false})" if false else ""))
    found = sum(r["found"] for r in results.values())
    false = sum(len(r["false_starts"]) for r in results.values())
    print(f"found {found}/{len(results)} arrows, {false} false shots")

    baseline = json.loads(BASELINE.read_text()) if BASELINE.exists() else {}
    worse = compare(results, baseline)
    for line in worse:
        print("WORSE than baseline: " + line)
    if baseline and not worse:
        print("No worse than the baseline.")
    if args.update_baseline:
        if worse and not args.force:
            print("Not updating the baseline over a regression (use --force).")
            return 1
        BASELINE.write_text(json.dumps(results, indent=2, sort_keys=True) + "\n")
        print(f"Baseline written to {BASELINE.relative_to(ROOT)}.")
    return 1 if worse else 0


if __name__ == "__main__":
    sys.exit(main())
