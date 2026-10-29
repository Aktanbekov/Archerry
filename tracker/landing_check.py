"""Checks the phone's landing finder on session1.mp4, with arrows drawn in.

The app finds where an arrow landed by comparing frames of the target from
before a shot with frames from after it (ios/Archerry/Services/
LandingFinder.swift). session1's own arrows are rarely visible where they
land: most miss the targets, and in many scenes the camera moves. So this
draws synthetic arrows into its frames instead. Each is a shaft 30-80 gray
levels darker or lighter than the scene, with fletching at one end, arriving
at a random moment 0.14-1.2 s after a random time at least 3 s from a real
shot. The same frames are also judged with nothing drawn, which counts false
landings. Two sets: the steady opening scene around the box target, and
times across the whole clip in the region the app's guide ring watches,
where cuts, camera movement and foliage make it harder.

It compiles the app's Swift code with ios/Tools/LandingCheck and compares
the result with tracker/regression/session1_landing_baseline.json. It exits
1 if fewer drawn arrows are found, or more false landings appear.

usage: .venv/bin/python tracker/landing_check.py [-v] [--update-baseline [--force]]
"""

import argparse
import json
import subprocess
import sys
import tempfile
from pathlib import Path

import cv2
import numpy as np

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
BASELINE = HERE / "regression" / "session1_landing_baseline.json"
TRUTH = HERE / "regression" / "session1_truth.json"
SWIFT = [ROOT / "ios/Archerry/Services" / name for name in
         ("GrayImage.swift", "LandingFinder.swift", "TargetWatch.swift")]
HARNESS = ROOT / "ios/Tools/LandingCheck/main.swift"

# name, region (x, y, width, height in the 1080x1920 frame), seconds to pick
# times from, trials. Frames are cut to the region and halved, as the app
# halves the guide ring's region.
SETS = [
    ("steady box scene", (150, 1200, 600, 600), (2.5, 30.0), 20),
    # An iPhone 14 Pro's guide ring, widened as the app widens it.
    ("whole clip, guide ring", (155, 460, 770, 770), (2.5, 201.0), 40),
]
FACTOR = 2
FPS = 10                        # frames the app judges per second


def compile_harness(directory):
    binary = Path(directory) / "LandingCheck"
    subprocess.run(["swiftc", "-O", *map(str, SWIFT), str(HARNESS), "-o", str(binary)],
                   check=True)
    return binary


def draw_arrow(image, tip, angle, length, width, delta):
    """A shaft from `tip` back along `angle`, fletching over its last quarter."""
    mask = np.zeros(image.shape, np.float32)
    ux, uy = np.cos(angle), np.sin(angle)
    tail = (tip[0] + ux * length, tip[1] + uy * length)
    fletch = (tip[0] + ux * length * 0.75, tip[1] + uy * length * 0.75)
    point = lambda p: (int(round(p[0] * 8)), int(round(p[1] * 8)))
    cv2.line(mask, point(tip), point(tail), 1.0, max(1, int(round(width))), cv2.LINE_AA, shift=3)
    cv2.line(mask, point(fletch), point(tail), 1.0, max(1, int(round(width * 2.5))),
             cv2.LINE_AA, shift=3)
    return np.clip(image.astype(np.float32) + delta * mask, 0, 255)


def run(binary, video, region, span, trials, verbose):
    shots = [s["video_s"] for s in json.loads(TRUTH.read_text())["shots"]]
    capture = cv2.VideoCapture(str(video))
    fps = capture.get(cv2.CAP_PROP_FPS)
    x0, y0, w, h = region
    size = (w // FACTOR, h // FACTOR)

    def regions(stamps):
        """The region of the frames nearest each time, read in order."""
        index = int(round(stamps[0] * fps))
        capture.set(cv2.CAP_PROP_POS_FRAMES, index)
        out = []
        for stamp in stamps:
            want = int(round(stamp * fps))
            while index <= want:
                ok, frame = capture.read()
                if not ok:
                    raise RuntimeError(f"cannot read {video} at {stamp:.2f} s")
                index += 1
            out.append(cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)[y0:y0 + h, x0:x0 + w])
        return out

    def shrink(image):
        small = cv2.resize(np.asarray(image, np.float32), size, interpolation=cv2.INTER_AREA)
        return np.clip(np.round(small), 0, 255).astype(np.uint8)

    picker = np.random.default_rng(1)
    times = []
    while len(times) < trials:
        t = picker.uniform(*span)
        if all(abs(t - s) > 3 for s in shots):
            times.append(t)

    counts = dict(tip=0, shaft=0, elsewhere=0, missed=0, unknown=0, false=0, unknown_empty=0)
    rng = np.random.default_rng(2)

    def judge(frames):
        out = subprocess.run(
            [str(binary), str(size[0]), str(size[1]), str(FPS), "judge", "1.9", "0"],
            input=b"".join(f.tobytes() for f in frames), capture_output=True, check=True,
        ).stdout.decode().strip()
        return json.loads(out)

    for t in sorted(times):
        stamps = np.round(np.arange(t - 1.9, t + 2.3 + 1e-6, 1 / FPS), 3)
        raw = regions(stamps)
        margin = 40 + 20 * FACTOR
        tip = (rng.uniform(margin, w - margin), rng.uniform(margin, h - margin))
        angle = rng.uniform(0, 2 * np.pi)
        length = rng.uniform(15, 60) * FACTOR / 2
        width = rng.uniform(2, 4) * FACTOR / 2
        delta = rng.choice([-1, 1]) * rng.uniform(30, 80)
        arrival = t + rng.uniform(0.14, 1.2)
        drawn = [shrink(draw_arrow(r, tip, angle, length, width, delta)) if s >= arrival
                 else shrink(r) for s, r in zip(stamps, raw)]
        empty = [shrink(r) for r in raw]

        found = judge(drawn)
        truth = (tip[0] / FACTOR, tip[1] / FACTOR, length / FACTOR)
        if found["verdict"] == "landed":
            miss = float(np.hypot(found["x"] - truth[0], found["y"] - truth[1]))
            outcome = "tip" if miss <= 6 else "shaft" if miss <= truth[2] + 6 else "elsewhere"
        else:
            miss = None
            outcome = "missed" if found["verdict"] == "nothing" else "unknown"
        counts[outcome] += 1
        nothing = judge(empty)
        if nothing["verdict"] == "landed":
            counts["false"] += 1
        elif nothing["verdict"] == "unknown":
            counts["unknown_empty"] += 1
        if verbose:
            where = f"{miss:.0f} px from the tip" if miss is not None else ""
            print(f"  {t:6.2f} s  drawn: {outcome:9s} {where:18s} "
                  f"none drawn: {nothing['verdict']}")
    counts["on_arrow"] = counts["tip"] + counts["shaft"]
    counts["trials"] = trials
    return counts


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--video", default=ROOT / "session1.mp4", type=Path)
    parser.add_argument("-v", "--verbose", action="store_true")
    parser.add_argument("--update-baseline", action="store_true")
    parser.add_argument("--force", action="store_true")
    args = parser.parse_args()

    results = {}
    with tempfile.TemporaryDirectory() as directory:
        binary = compile_harness(directory)
        for name, region, span, trials in SETS:
            print(f"{name}:")
            result = run(binary, args.video, region, span, trials, args.verbose)
            results[name] = result
            print(f"  {result['trials']} arrows drawn: {result['on_arrow']} found on the arrow "
                  f"({result['tip']} within 6 px of the tip), {result['elsewhere']} found elsewhere, "
                  f"{result['missed']} missed, {result['unknown']} could not be judged")
            print(f"  {result['trials']} with nothing drawn: {result['false']} false landings, "
                  f"{result['unknown_empty']} could not be judged")

    baseline = json.loads(BASELINE.read_text()) if BASELINE.exists() else {}
    worse = []
    for name, result in results.items():
        before = baseline.get(name)
        if not before or before.get("trials") != result["trials"]:
            continue
        if result["on_arrow"] < before["on_arrow"]:
            worse.append(f"{name}: arrows found fell from {before['on_arrow']} to {result['on_arrow']}")
        if result["false"] > before["false"]:
            worse.append(f"{name}: false landings rose from {before['false']} to {result['false']}")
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
