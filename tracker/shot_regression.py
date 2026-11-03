#!/usr/bin/env python3
"""
Shot regression: run the tracker on a clip whose real shots are known and
check every one of them, not just the total.

A change that fixes one shot has repeatedly cost another that used to work,
and a shot count hides that: one miss plus one false detection still adds up
to the right number. So each real shot is matched to a detected flight, and
the result is compared shot by shot with the accepted baseline. Losing a shot
the baseline found, or reporting more false shots, is a regression.

Usage:
  python tracker/shot_regression.py                    # run session1 (~8 min)
  python tracker/shot_regression.py --report r.json    # score an existing report
  python tracker/shot_regression.py --update-baseline  # accept this result

Exit status: 0 no regression, 1 regression, 2 could not evaluate.
"""

import argparse
import json
import subprocess
import sys
from datetime import date
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))
from media import media_path  # noqa: E402
DEFAULT_TRUTH = HERE / "regression" / "session1_truth.json"
# A detected flight counts as a real shot when it starts within
# [shot - BEFORE_S, shot + AFTER_S], shot being the truth file's video_s --
# for all but one shot, the release sound. Measured on session1: every flight
# the tracker confirms starts 0.01-0.9 s after the release. The detections
# that start 0.29-1.07 s before it cannot be that shot's arrow; the two
# checked frame by frame were foliage and a flickering post.
BEFORE_S = 0.25
AFTER_S = 1.2
# --path: a detection is the shot's arrow only if most of its path lies within
# this many px of the arrow's labelled positions (arrow_px in the truth file),
# during the labelled flight.
PATH_PX = 25.0
PATH_SHARE = 0.6
PATH_SLACK_FRAMES = 3
# Labels often cover only part of a flight (a one-frame streak, the frames a
# tracker happened to follow). The labelled line is extended this far past
# each end, so a detection that follows the same arrow further still counts.
PATH_EXTEND_PX = 500.0


def load_truth(path):
    truth = json.loads(Path(path).read_text())
    shots = truth["shots"]
    if len(shots) != truth["expected_shots"]:
        raise ValueError(f"{path} lists {len(shots)} shots but "
                         f"expects {truth['expected_shots']}")
    times = [shot["video_s"] for shot in shots]
    if times != sorted(times):
        raise ValueError(f"{path}: shots are not in time order")
    return truth


def match(truth_times, spans, before=BEFORE_S, after=AFTER_S, allowed=None):
    """Pair real shots with detected flights, one to one and in time order.

    truth_times are sorted seconds; spans are (start, end) seconds sorted by
    start. A pair is allowed when the span starts within [t - before,
    t + after], and allowed(truth index, span index) holds if given. Returns
    {truth index: span index}, with as many pairs as possible and, among
    those, the smallest total gap between shot and start.
    """
    n, m = len(truth_times), len(spans)
    # best[i][j]: (pairs, -gap) over the first i shots and j spans
    best = [[(0, 0.0)] * (m + 1) for _ in range(n + 1)]
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            options = [best[i - 1][j], best[i][j - 1]]
            t, start = truth_times[i - 1], spans[j - 1][0]
            if t - before <= start <= t + after and (
                    allowed is None or allowed(i - 1, j - 1)):
                pairs, score = best[i - 1][j - 1]
                options.append((pairs + 1, score - abs(start - t)))
            best[i][j] = max(options)
    pairs = {}
    i, j = n, m
    while i and j:
        if best[i][j] == best[i - 1][j]:
            i -= 1
        elif best[i][j] == best[i][j - 1]:
            j -= 1
        else:
            pairs[i - 1] = j - 1
            i, j = i - 1, j - 1
    return pairs


def _distance_to_polyline(x, y, points):
    best = float("inf")
    for (x0, y0), (x1, y1) in zip(points, points[1:]):
        dx, dy = x1 - x0, y1 - y0
        length2 = dx * dx + dy * dy
        t = 0.0 if length2 == 0 else max(0.0, min(1.0, ((x - x0) * dx + (y - y0) * dy) / length2))
        best = min(best, ((x - x0 - t * dx) ** 2 + (y - y0 - t * dy) ** 2) ** 0.5)
    return best


def _extended(points, reach):
    """The polyline with its first and last segments carried on by reach px."""
    def carry(a, b):
        dx, dy = b[0] - a[0], b[1] - a[1]
        length = (dx * dx + dy * dy) ** 0.5
        if length == 0:
            return b
        return (b[0] + dx / length * reach, b[1] + dy / length * reach)
    return [carry(points[1], points[0])] + points + [carry(points[-2], points[-1])]


def follows_arrow(shot, detection):
    """True when a detection's path is the labelled arrow's, or the shot has
    no labels to check against."""
    labels = shot.get("arrow_px")
    if not labels:
        return True
    first = labels[0][0] - PATH_SLACK_FRAMES
    last = labels[-1][0] + PATH_SLACK_FRAMES
    points = [(x, y) for (f, (x, y)) in zip(detection["path_frames"],
                                             detection["path_px"])
              if first <= f <= last]
    if not points:
        return False
    line = [(x, y) for _, x, y in labels]
    if len(line) == 1:
        line = line * 2
    else:
        line = _extended(line, PATH_EXTEND_PX)
    near = sum(1 for x, y in points
               if _distance_to_polyline(x, y, line) <= PATH_PX)
    return near >= PATH_SHARE * len(points)


def evaluate(truth, report, path=False):
    shots = truth["shots"]
    found = sorted(report["shots"], key=lambda s: s["start_seconds"])
    allowed = ((lambda i, j: follows_arrow(shots[i], found[j]))
               if path else None)
    pairs = match([s["video_s"] for s in shots],
                  [(s["start_seconds"], s["impact_seconds"]) for s in found],
                  allowed=allowed)
    used = set(pairs.values())
    return {
        "found": len(found),
        "matched": sorted(shots[i]["id"] for i in pairs),
        "missed": [s["id"] for i, s in enumerate(shots) if i not in pairs],
        "false_s": [round(s["start_seconds"], 2)
                    for j, s in enumerate(found) if j not in used],
        "detected_s": {shots[i]["id"]: round(found[j]["start_seconds"], 2)
                       for i, j in pairs.items()},
    }


def compare(result, baseline):
    """Shots lost and gained against the baseline, and the false-shot change."""
    before, after = set(baseline["matched"]), set(result["matched"])
    return (sorted(before - after), sorted(after - before),
            len(result["false_s"]) - len(baseline["false_s"]))


def run_tracker(video, report_path, log_path, acquire="trajectory"):
    command = [sys.executable, str(HERE / "motion_tracker.py"),
               "--source", str(video), "--headless",
               "--report", str(report_path), "--acquire", acquire]
    report_path.parent.mkdir(parents=True, exist_ok=True)
    print(f"running the tracker on {video.name} (about 8 minutes); "
          f"log: {log_path}", flush=True)
    with open(log_path, "w") as log:
        done = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT,
                              cwd=ROOT)
    if done.returncode != 0:
        tail = log_path.read_text().splitlines()[-15:]
        raise RuntimeError("tracker failed:\n" + "\n".join(tail))


def git_version():
    try:
        return subprocess.run(
            ["git", "describe", "--always", "--dirty"], cwd=ROOT,
            capture_output=True, text=True, check=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return "unknown"


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--truth", default=str(DEFAULT_TRUTH),
                    help="ground-truth shots for one clip")
    ap.add_argument("--report", default=None,
                    help="score this tracker report instead of running it")
    ap.add_argument("--update-baseline", action="store_true",
                    help="record this result as the accepted baseline")
    ap.add_argument("--force", action="store_true",
                    help="with --update-baseline: accept a regression "
                         "(only with the user's agreement)")
    ap.add_argument("-v", "--verbose", action="store_true",
                    help="list every real shot, not just the misses")
    ap.add_argument("--acquire", choices=("beam", "trajectory"),
                    default="trajectory",
                    help="run the tracker with this acquisition "
                         "(motion_tracker.py --acquire); beam is the one the "
                         "phone's engine runs")
    ap.add_argument("--path", action="store_true",
                    help="also count a shot found only when the detection's "
                         "path follows the arrow's labelled positions; the "
                         "timing result and baseline check are unchanged")
    args = ap.parse_args()

    truth_path = Path(args.truth)
    truth = load_truth(truth_path)
    baseline_path = truth_path.with_name(
        truth_path.name.replace("_truth", "_baseline"))
    video = media_path(truth["video"])

    if args.report:
        report_path = Path(args.report)
    else:
        if not video.is_file():
            print(f"{video} not found; it is not in git: put it there, or set "
                  f"ARCHERRY_MEDIA to the folder that holds it")
            return 2
        suffix = "" if args.acquire == "trajectory" else f"_{args.acquire}"
        report_path = ROOT / "captures" / f"{video.stem}_regression{suffix}.json"
        try:
            run_tracker(video, report_path,
                        report_path.with_suffix(".log"), args.acquire)
        except RuntimeError as error:
            print(error)
            return 2
    report = json.loads(report_path.read_text())
    if Path(report["source"]).name != video.name:
        print(f"{report_path} is a report for {report['source']}, "
              f"not {video.name}")
        return 2
    covered = report["frames_read"] / report["fps"]
    if covered < truth["shots"][-1]["video_s"]:
        print(f"{report_path} covers only {covered:.1f} s of {video.name}; "
              "the regression needs a full run")
        return 2

    result = evaluate(truth, report)
    by_id = {shot["id"]: shot for shot in truth["shots"]}

    def describe(shot_id):
        shot = by_id[shot_id]
        return f"#{shot_id} {shot['timeline']} ({shot['video_s']:.2f}s)"

    real = len(truth["shots"])
    print(f"\n{video.name}: {result['found']} shots reported, {real} real")
    print(f"  found   {len(result['matched'])}/{real} real shots")
    print(f"  missed  {len(result['missed'])}")
    for shot_id in result["missed"]:
        print(f"            {describe(shot_id)}")
    print(f"  false   {len(result['false_s'])}   " +
          "  ".join(f"{t:.2f}s" for t in result["false_s"]))
    if args.path:
        checked = evaluate(truth, report, path=True)
        labelled = sum(1 for shot in truth["shots"] if shot.get("arrow_px"))
        print(f"  path    {len(checked['matched'])}/{real} found with the path "
              f"on the arrow ({labelled} shots labelled); "
              f"{len(checked['false_s'])} false")
        for shot_id in sorted(set(result["matched"]) - set(checked["matched"])):
            print(f"            timing only: {describe(shot_id)}")
    if args.verbose:
        print("\n  every real shot (detected flight start):")
        for shot in truth["shots"]:
            seen = result["detected_s"].get(shot["id"])
            print(f"    {describe(shot['id']):28}"
                  f"{f'{seen:.2f}s' if seen is not None else 'MISSED'}")

    regressed = False
    if baseline_path.is_file():
        baseline = json.loads(baseline_path.read_text())
        lost, gained, false_change = compare(result, baseline)
        regressed = bool(lost) or false_change > 0
        print(f"\nagainst baseline {baseline['version']} ({baseline['date']}, "
              f"{baseline.get('acquire', 'beam')}):"
              f" {len(baseline['matched'])} found, "
              f"{len(baseline['false_s'])} false")
        print(f"  lost    {len(lost)}")
        for shot_id in lost:
            print(f"            {describe(shot_id)}")
        print(f"  gained  {len(gained)}")
        for shot_id in gained:
            print(f"            {describe(shot_id)}")
        print(f"  false   {false_change:+d}")
        print("\nREGRESSION: a shot the baseline found was lost or false "
              "shots increased" if regressed else
              "\nPASS: nothing the baseline found was lost and false shots "
              "did not increase")
    else:
        print(f"\nno baseline at {baseline_path}; "
              "--update-baseline records this result")

    if args.update_baseline:
        if regressed and not args.force:
            print("baseline NOT updated: this result is a regression. Get the "
                  "user's agreement to the trade, then add --force.")
            return 1
        fields = {
            "version": git_version(),
            "date": date.today().isoformat(),
            "acquire": report.get("acquire", "beam"),
            "window_s": [-BEFORE_S, AFTER_S],
            "found": result["found"],
            "matched": result["matched"],
            "missed": result["missed"],
            "false_s": result["false_s"],
        }
        # One field per line keeps a baseline change readable in a diff.
        baseline_path.write_text("{\n" + ",\n".join(
            f"  {json.dumps(key)}: {json.dumps(value)}"
            for key, value in fields.items()) + "\n}\n")
        print(f"baseline updated: {baseline_path}")
        return 0
    return 1 if regressed else 0


if __name__ == "__main__":
    sys.exit(main())
