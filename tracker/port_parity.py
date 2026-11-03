#!/usr/bin/env python3
"""
Check that the phone's arrow engine still finds what the Python tracker finds.

The engine (ios/ArrowEngine, C++ on the same OpenCV) is a port of this
directory's motion_tracker.py, candidates.py and trajectory_finder.py, not a
separate design. Any change to detection or tracking is made here first, then
mirrored there, and this script is how the two are kept in step. It runs both
on session1.mp4 and the example clips (in ARCHERRY_MEDIA; see media.py), with
each acquisition (--acquire):

  beam        motion_tracker.py --acquire beam: flights grown frame by frame.
  trajectory  motion_tracker.py --acquire trajectory (Python's default for a
              video file): candidates.py gathers every frame's blobs,
              trajectory_finder.py finds whole flights among them, with the
              releases in captures/<clip>_sounds.json when there is one, and
              each flight seeds a Track for the landing search. The engine
              takes two passes over the clip, as the app does for an upload.

in these stages:

  A  (the port)   The engine is fed the Python tracker's own gray frames, so
                  nothing but the port can differ. Their per-frame traces
                  (motion_tracker.py --trace) must agree on every frame and
                  their reports must give the same shots. With trajectory, the
                  candidate tables must be identical and the finder must
                  choose the same flights, frame for frame and point for
                  point.
  B  (the phone)  The engine decodes the video itself, through AVFoundation,
                  and runs spread over threads (ArrowPipeline), as the app
                  does. It converts each frame to the player's gray exactly
                  (H.264 decoding is bit-exact, and the engine copies swscale's
                  BT.601 tables and the wheel's BGR2GRAY). So this stage too
                  must match the Python trace on every frame; it also scores
                  session1 with shot_regression.py, which must give the same
                  result for the engine's report as for Python's.
  S  (iOS)        Stage B again, but in the iOS simulator, through the
                  package's ParityClipTests: the engine linked against the iOS
                  OpenCV slice, which A and B (Mac builds) never touch. It is
                  built separately and without carotene, so it must be checked
                  the same way. The simulator runs arm64 code on this Mac.
  L  (live)       trajectory only: the single pass the app records with, the
                  tracking a few seconds behind a live finder that runs the
                  batch finder over a sliding window. Its flights must be the
                  batch finder's.

  .venv/bin/python tracker/port_parity.py              # all stages, all clips
  .venv/bin/python tracker/port_parity.py --stage A --clips EX1 EX2
  .venv/bin/python tracker/port_parity.py --stage A B  # Mac only, no simulator
  .venv/bin/python tracker/port_parity.py --acquire trajectory
  .venv/bin/python tracker/port_parity.py --no-build   # reuse the built engine

Python's results are cached in captures/parity/<blob hash of
motion_tracker.py>/ (trajectory: in trajectory-<candidates.py and
trajectory_finder.py hashes>/ under it), so a run after a C++-only change only
runs the engine. It exits 1 if any stage diverges from Python anywhere:
traces, shots, candidates, flights, or session1's regression score.
"""

import argparse
import json
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tracker"))
from media import media_path  # noqa: E402

TRACKER = ROOT / "tracker" / "motion_tracker.py"
CANDIDATES = ROOT / "tracker" / "candidates.py"
FINDER = ROOT / "tracker" / "trajectory_finder.py"
PACKAGE = ROOT / "ios" / "ArrowEngine"
ENGINE = PACKAGE / ".build" / "release" / "arrow-track"
PORT_VERSION = PACKAGE / "Sources" / "CArrowEngine" / "src" / "port_version.hpp"
CACHE = ROOT / "captures" / "parity"
PYTHON = sys.executable

CLIPS = {
    "session1": media_path("session1.mp4"),
    "EX1": media_path("example_videos/EX1/EX1-1.mp4"),
    "EX2": media_path("example_videos/EX2/EX2-1.mp4"),
    "EX3": media_path("example_videos/EX3/EX3-1.mp4"),
    "EX4": media_path("example_videos/EX4/EX4-1.mp4"),
}

# Stage B tolerances: decoders differ by about one gray level.
FRAME_TOLERANCE = 1
LANDING_TOLERANCE_PX = 3.0
LANDING_SHARE = 0.9
# Flight points are float32 blob centroids, compared exactly in stage A.
POINT_TOLERANCE_PX = 1e-3

GRAY_DUMPER = """
import sys, cv2
cap = cv2.VideoCapture(sys.argv[1])
out = sys.stdout.buffer
while True:
    ok, frame = cap.read()
    if not ok:
        break
    out.write(cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY).tobytes())
"""


def blob_hash(path):
    return subprocess.run(["git", "hash-object", str(path)], cwd=ROOT,
                          capture_output=True, text=True, check=True).stdout.strip()


def ported_hashes():
    """{constant name: blob hash} from port_version.hpp."""
    found = {}
    for line in PORT_VERSION.read_text().splitlines():
        match = re.search(r"(kPortOf\w+)\s*=\s*\"([0-9a-f]+)\"", line)
        if match:
            found[match.group(1)] = match.group(2)
    return found


def probe(path):
    import cv2
    cap = cv2.VideoCapture(str(path))
    ok, frame = cap.read()
    fps = cap.get(cv2.CAP_PROP_FPS) or 30.0
    if not 1.0 <= fps <= 1000.0:
        fps = 30.0
    cap.release()
    if not ok:
        raise SystemExit(f"cannot read {path}")
    return frame.shape[1], frame.shape[0], fps


def sounds_file(path):
    """The release times the app's detector heard, as motion_tracker.py
    --acquire trajectory reads them by default; None when there are none."""
    candidate = ROOT / "captures" / f"{path.stem}_sounds.json"
    return candidate if candidate.is_file() else None


# --------------------------------------------------------------------------
# Python
# --------------------------------------------------------------------------
def python_run(name, path, out, acquire, extra=()):
    out.mkdir(parents=True, exist_ok=True)
    report, trace = out / f"{name}.json", out / f"{name}.trace"
    if not (report.exists() and trace.exists()):
        print(f"  python tracker ({acquire}) on {name} ...", flush=True)
        subprocess.run([PYTHON, str(TRACKER), "--source", str(path), "--headless",
                        "--acquire", acquire, *extra,
                        "--report", str(report), "--trace", str(trace)],
                       cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
    return json.loads(report.read_text()), trace


def python_trajectory(name, path, out):
    """Python's candidate cache, finder flights, report and trace."""
    sys.path.insert(0, str(ROOT / "tracker"))
    import candidates as candidate_cache
    import trajectory_finder

    out.mkdir(parents=True, exist_ok=True)
    cache_path = out / f"{name}_candidates.npz"
    if not cache_path.exists():
        print(f"  python candidates on {name} ...", flush=True)
        candidate_cache.save(cache_path, *candidate_cache.build(path, progress=False))
    cache = candidate_cache.load(cache_path)
    sounds = sounds_file(path)
    flights_path = out / f"{name}.flights.json"
    if not flights_path.exists():
        shots = trajectory_finder.find(cache, trajectory_finder.PARAMS,
                                       trajectory_finder.load_sounds(sounds))
        flights = [{
            "frames": shot["path_frames"],
            "points": [[float(cache.blobs["cx"][i]), float(cache.blobs["cy"][i])]
                       for i in shot["blob_index"]],
            "score": shot["score"], "heard": shot["heard"], "scene": shot["scene"],
        } for shot in shots]
        flights_path.write_text(json.dumps({"flights": flights}))
    extra = ["--candidates", str(cache_path)]
    if sounds is not None:
        extra += ["--sounds", str(sounds)]
    report, trace = python_run(name, path, out, "trajectory", extra)
    return {"report": report, "trace": trace, "cache": cache_path, "sounds": sounds,
            "flights": json.loads(flights_path.read_text())["flights"]}


# --------------------------------------------------------------------------
# The engine
# --------------------------------------------------------------------------
def gray_frames(path):
    return subprocess.Popen([PYTHON, "-c", GRAY_DUMPER, str(path)], stdout=subprocess.PIPE)


def engine_raw(name, path, width, height, fps, workdir, args=(), tag="A", stdin_frames=True):
    """arrow-track fed the Python tracker's gray frames."""
    report, trace = workdir / f"{name}.{tag}.json", workdir / f"{name}.{tag}.trace"
    dumper = gray_frames(path)
    subprocess.run([str(ENGINE), "--raw-gray", str(width), str(height), "--fps", repr(fps),
                    "--source-name", str(path.relative_to(ROOT) if path.is_relative_to(ROOT) else path),
                    *args, "--report", str(report), "--trace", str(trace)],
                   stdin=dumper.stdout, check=True, stdout=subprocess.DEVNULL)
    dumper.stdout.close()
    dumper.wait()
    return json.loads(report.read_text()), trace


def engine_raw_first_pass(name, path, width, height, fps, workdir, sounds):
    """Stage A, trajectory: the first pass, its candidates and flights."""
    table, flights = workdir / f"{name}.TA.bin", workdir / f"{name}.TA.flights.json"
    dumper = gray_frames(path)
    command = [str(ENGINE), "--raw-gray", str(width), str(height), "--fps", repr(fps),
               "--acquire", "trajectory", "--candidates-out", str(table), "--flights-out", str(flights)]
    if sounds is not None:
        command += ["--finder-sounds", str(sounds)]
    subprocess.run(command, stdin=dumper.stdout, check=True, stdout=subprocess.DEVNULL)
    dumper.stdout.close()
    dumper.wait()
    return table, json.loads(flights.read_text())["flights"]


def engine_decoded(name, path, fps, workdir, tag="B", args=()):
    report, trace = workdir / f"{name}.{tag}.json", workdir / f"{name}.{tag}.trace"
    subprocess.run([str(ENGINE), "--source", str(path), "--fps", repr(fps), "--pipeline",
                    "--source-name", path.name, *args, "--report", str(report), "--trace", str(trace)],
                   check=True, stdout=subprocess.DEVNULL)
    return json.loads(report.read_text()), report, trace


def default_simulator():
    """An available iPhone simulator on the newest iOS runtime."""
    listing = json.loads(subprocess.run(["xcrun", "simctl", "list", "devices", "available", "-j"],
                                        capture_output=True, text=True, check=True).stdout)
    best = None
    for runtime, devices in listing["devices"].items():
        if ".iOS-" not in runtime:
            continue
        version = tuple(int(p) for p in runtime.rsplit(".iOS-", 1)[1].split("-") if p.isdigit())
        for device in devices:
            if device["name"].startswith("iPhone") and (best is None or version > best[0]):
                best = (version, device["udid"], device["name"])
    return best


def engine_simulator(jobs, workdir, simulator):
    """Stage S: run ParityClipTests in the simulator on every job at once.
    A job is (name, path, fps, acquire, sounds file or None). Returns the
    xcodebuild output if it failed, else None."""
    for name, _, _, acquire, _ in jobs:
        tag = "S" if acquire == "beam" else "TS"
        for suffix in ("json", "trace", "txt", "flights.json"):
            (workdir / f"{name}.{tag}.{suffix}").unlink(missing_ok=True)
    env = dict(os.environ)
    # xcodebuild passes TEST_RUNNER_<NAME> to the tests as <NAME>.
    env["TEST_RUNNER_ARROW_PARITY_JOBS"] = ";".join(
        f"{name}|{path}|{fps!r}|{acquire}|{sounds or ''}" for name, path, fps, acquire, sounds in jobs)
    env["TEST_RUNNER_ARROW_PARITY_OUT"] = str(workdir)
    result = subprocess.run(["xcodebuild", "test", "-scheme", "ArrowEngine-Package",
                             "-destination", f"id={simulator}",
                             "-derivedDataPath", str(PACKAGE / ".build" / "xcode"),
                             "-only-testing:ArrowEngineTests/ParityClipTests"],
                            cwd=PACKAGE, env=env, capture_output=True, text=True)
    return None if result.returncode == 0 else result.stdout + result.stderr


# --------------------------------------------------------------------------
# Comparisons
# --------------------------------------------------------------------------
def close(a, b):
    if isinstance(a, bool) or isinstance(b, bool):
        return a == b
    if isinstance(a, float) or isinstance(b, float):
        if a is None or b is None:
            return a is b
        return abs(a - b) <= 1e-3 * max(1.0, abs(a))
    if isinstance(a, list) and isinstance(b, list):
        return len(a) == len(b) and all(close(x, y) for x, y in zip(a, b))
    if isinstance(a, dict) and isinstance(b, dict):
        return a.keys() == b.keys() and all(close(a[k], b[k]) for k in a)
    return a == b


def compare_traces(py_trace, cpp_trace, verbose):
    py = py_trace.read_text().splitlines()
    cpp = cpp_trace.read_text().splitlines()
    problems = []
    if len(py) != len(cpp):
        problems.append(f"{len(py)} python frames, {len(cpp)} engine frames")
    divergent = 0
    first = None
    previous = []
    for line_py, line_cpp in zip(py, cpp):
        a, b = json.loads(line_py), json.loads(line_cpp)
        if not close(a, b):
            divergent += 1
            if first is None:
                first = (a, b, list(previous))
        previous = (previous + [(a, b)])[-2:]
    if divergent:
        a, b, before = first
        fields = [k for k in a if not close(a.get(k), b.get(k))]
        problems.append(f"{divergent} frames diverge, first at frame {a['frame']}: "
                        + ", ".join(f"{k} python={a.get(k)} engine={b.get(k)}" for k in fields))
        if verbose:
            for pa, pb in before:
                print(f"      before: python {pa}\n              engine {pb}")
    return problems


def compare_shots(py_shots, cpp_shots, frame_tol, landing_tol):
    """Pair shots by start frame; return (pairs, unmatched python, unmatched engine)."""
    pairs, used = [], set()
    for a in py_shots:
        best = None
        for j, b in enumerate(cpp_shots):
            if j in used:
                continue
            if abs(a["start_frame"] - b["start_frame"]) <= frame_tol:
                best = j
                break
        if best is not None:
            used.add(best)
            pairs.append((a, cpp_shots[best]))
    missed = [a for a in py_shots if all(a is not p[0] for p in pairs)]
    extra = [b for j, b in enumerate(cpp_shots) if j not in used]
    return pairs, missed, extra


def landing_distance(a, b):
    ax, ay = a["landing_px"]
    bx, by = b["landing_px"]
    return ((ax - bx) ** 2 + (ay - by) ** 2) ** 0.5


def compare_flights(py_flights, cpp_flights, tolerance=POINT_TOLERANCE_PX):
    """The finder's chosen flights: the same frames and points, in order."""
    problems = []
    if len(py_flights) != len(cpp_flights):
        problems.append(f"{len(py_flights)} python flights, {len(cpp_flights)} engine flights")
    py_by_start = {f["frames"][0]: f for f in py_flights}
    cpp_by_start = {f["frames"][0]: f for f in cpp_flights}
    for start in sorted(set(py_by_start) | set(cpp_by_start)):
        a, b = py_by_start.get(start), cpp_by_start.get(start)
        if a is None:
            problems.append(f"engine flight at frame {start} ({len(b['frames'])} points) not in python")
        elif b is None:
            problems.append(f"python flight at frame {start} ({len(a['frames'])} points) not found")
        elif a["frames"] != b["frames"]:
            problems.append(f"flight at frame {start}: python frames {a['frames']}, engine {b['frames']}")
        else:
            worst = max(max(abs(p[0] - q[0]), abs(p[1] - q[1])) for p, q in zip(a["points"], b["points"]))
            if worst > tolerance:
                problems.append(f"flight at frame {start}: points differ by up to {worst:.4f} px")
            elif a["heard"] != b["heard"]:
                problems.append(f"flight at frame {start}: heard python {a['heard']} engine {b['heard']}")
    return problems


TABLE_FRAME = [("frame", "<i4"), ("time_s", "<f8"), ("first", "u1"), ("duplicate", "u1"),
               ("stabilised", "u1"), ("disturbed", "u1"), ("hard_cut", "u1"), ("scene", "<i4"),
               ("adaptive", "<i4"), ("pair_threshold", "<i4"), ("changed_fraction", "<f4"),
               ("blob_start", "<i4"), ("blob_count", "<i4"), ("has_matrix", "u1"), ("matrix", "<f8", (6,))]
TABLE_BLOB = [("frame", "<i4"), ("scene", "<i4"), ("cx", "<f4"), ("cy", "<f4"), ("area", "<f4"),
              ("peak", "<f4"), ("mean", "<f4"), ("motion_strength", "<f4"), ("motion_fraction", "<f4"),
              ("fg_ratio", "<f4"), ("ghost", "u1"), ("angle", "<f4"), ("length", "<f4"), ("width", "<f4"),
              ("x1", "<f4"), ("y1", "<f4"), ("x2", "<f4"), ("y2", "<f4"),
              ("bx", "<i2"), ("by", "<i2"), ("bw", "<i2"), ("bh", "<i2")]


def read_engine_table(path):
    """The engine's candidate table (CandidateTable::save) as numpy records."""
    import numpy as np
    raw = Path(path).read_bytes()
    if raw[:4] != b"AECT":
        raise ValueError(f"{path} is not an engine candidate table")
    head = np.frombuffer(raw, np.dtype([("version", "<u4"), ("fps", "<f8"), ("width", "<i4"),
                                        ("height", "<i4"), ("frames", "<u4"), ("blobs", "<u4")]),
                         count=1, offset=4)[0]
    frame_type, blob_type = np.dtype(TABLE_FRAME), np.dtype(TABLE_BLOB)
    at = 4 + head.dtype.itemsize
    frames = np.frombuffer(raw, frame_type, count=int(head["frames"]), offset=at)
    blobs = np.frombuffer(raw, blob_type, count=int(head["blobs"]),
                          offset=at + frame_type.itemsize * int(head["frames"]))
    return frames, blobs


def compare_tables(py_cache_path, engine_table_path):
    """candidates.py's cache against the engine's: every row and blob."""
    import numpy as np
    sys.path.insert(0, str(ROOT / "tracker"))
    import candidates as candidate_cache
    cache = candidate_cache.load(py_cache_path)
    frames, blobs = read_engine_table(engine_table_path)
    problems = []
    if len(frames) != len(cache.frames["frame"]):
        problems.append(f"{len(cache.frames['frame'])} python frames, {len(frames)} engine frames")
    n = min(len(frames), len(cache.frames["frame"]))
    for name in ("first", "duplicate", "stabilised", "disturbed", "hard_cut", "scene", "adaptive",
                 "pair_threshold", "blob_count"):
        a, b = cache.frames[name][:n].astype(np.int64), frames[name][:n].astype(np.int64)
        diff = np.flatnonzero(a != b)
        if len(diff):
            i = diff[0]
            problems.append(f"{len(diff)} frames differ in {name}, first at frame "
                            f"{cache.frames['frame'][i]}: python {a[i]}, engine {b[i]}")
    if not problems:
        for name in blobs.dtype.names:
            a, b = cache.blobs[name].astype(np.float64), blobs[name].astype(np.float64)
            diff = np.flatnonzero(a != b)
            if len(diff):
                i = diff[0]
                problems.append(f"{len(diff)} blobs differ in {name}, first in frame "
                                f"{cache.blobs['frame'][i]}: python {a[i]}, engine {b[i]}")
    return problems, len(cache.blobs["frame"])


def regression_summary(report_path):
    """shot_regression.py's found / missed / false lines for a report."""
    result = subprocess.run([PYTHON, str(ROOT / "tracker" / "shot_regression.py"),
                             "--report", str(report_path)], cwd=ROOT, capture_output=True, text=True)
    lines = result.stdout.splitlines()
    summary = {}
    for line in lines:
        word = line.strip().split(" ", 1)[0]
        if word in ("found", "missed", "false") and word not in summary:
            summary[word] = line.strip()
        if line.startswith("against baseline"):
            break
    baseline = [l.strip() for l in lines if l.strip().startswith(("lost", "gained", "REGRESSION"))]
    return summary, baseline


def check_decoded(stage, name, py_report, py_report_path, py_trace, cpp_report, cpp_path, cpp_trace,
                  verbose):
    """Stages B and S: the engine decoded the clip itself. Returns True on failure."""
    failed = False
    py_shots = py_report["shots"]
    problems = compare_traces(py_trace, cpp_trace, verbose)
    print(f"  {stage}  traces {'identical' if not problems else 'DIVERGE'}")
    for p in problems:
        print(f"     {p}")
    failed |= bool(problems)
    pairs, missed, extra = compare_shots(py_shots, cpp_report["shots"], FRAME_TOLERANCE,
                                         LANDING_TOLERANCE_PX)
    near = sum(1 for a, b in pairs if landing_distance(a, b) <= LANDING_TOLERANCE_PX)
    impact_ok = sum(1 for a, b in pairs
                    if abs(a["impact_frame"] - b["impact_frame"]) <= FRAME_TOLERANCE)
    print(f"  {stage}  {len(pairs)} of {len(py_shots)} python shots found by the engine, "
          f"{len(extra)} extra; impact within {FRAME_TOLERANCE} frame for {impact_ok}, "
          f"landing within {LANDING_TOLERANCE_PX:g} px for {near}")
    if verbose:
        for a, b in pairs:
            print(f"     frame {a['start_frame']}: python {a['landing_px']} {a['confidence']}, "
                  f"engine {b['landing_px']} {b['confidence']} "
                  f"({landing_distance(a, b):.1f} px)")
        for a in missed:
            print(f"     missed python shot at frame {a['start_frame']} ({a['start_seconds']}s)")
        for b in extra:
            print(f"     extra engine shot at frame {b['start_frame']} ({b['start_seconds']}s)")
    if name == "session1":
        # The engine is judged against Python, not against the regression
        # baseline, which is about the tracker: both reports must score alike.
        engine, baseline = regression_summary(cpp_path)
        python, _ = regression_summary(py_report_path)
        for word in ("found", "missed", "false"):
            same = engine.get(word) == python.get(word)
            failed |= not same
            print(f"     {engine.get(word, word + ' ?')}"
                  + ("" if same else f"   (python: {python.get(word, '?')})"))
        for line in baseline:
            print(f"     baseline: {line}")
    failed |= bool(missed or extra)
    return failed


def check_raw(name, py_shots, py_trace, cpp_report, cpp_trace, verbose):
    """Stage A: identical traces and shots. Returns the problems."""
    problems = compare_traces(py_trace, cpp_trace, verbose)
    pairs, missed, extra = compare_shots(py_shots, cpp_report["shots"], 0, 0.01)
    for a, b in pairs:
        if (a["impact_frame"] != b["impact_frame"] or landing_distance(a, b) > 0.011 or
                a["confidence"] != b["confidence"] or a.get("found_by") != b.get("found_by")):
            problems.append(f"shot at frame {a['start_frame']}: python impact {a['impact_frame']} "
                            f"{a['confidence']} {a['landing_px']} {a.get('found_by')}, engine impact "
                            f"{b['impact_frame']} {b['confidence']} {b['landing_px']} {b.get('found_by')}")
    problems += [f"python shot at frame {a['start_frame']} not found" for a in missed]
    problems += [f"engine shot at frame {b['start_frame']} not in python" for b in extra]
    return problems


def report(stage, label, problems):
    print(f"  {stage}  {label} {'identical' if not problems else 'DIFFER'}")
    for p in problems:
        print(f"     {p}")
    return bool(problems)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--clips", nargs="+", default=list(CLIPS), choices=list(CLIPS))
    ap.add_argument("--stage", nargs="+", choices=("A", "B", "S", "L"), default=["A", "B", "S", "L"])
    ap.add_argument("--acquire", nargs="+", choices=("beam", "trajectory"),
                    default=["beam", "trajectory"])
    ap.add_argument("--simulator", help="simulator UDID for stage S (default: an iPhone on the "
                                        "newest iOS runtime)")
    ap.add_argument("--no-build", action="store_true")
    ap.add_argument("-v", "--verbose", action="store_true")
    args = ap.parse_args()

    version = blob_hash(TRACKER)
    trajectory_key = f"trajectory-{blob_hash(CANDIDATES)[:12]}-{blob_hash(FINDER)[:12]}"
    ported = ported_hashes()
    for constant, path in (("kPortOfPython", TRACKER), ("kPortOfCandidates", CANDIDATES),
                           ("kPortOfFinder", FINDER)):
        if ported.get(constant) != blob_hash(path):
            print(f"WARNING: the engine mirrors {path.name} {ported.get(constant)}, the file is now "
                  f"{blob_hash(path)}.\n  Mirror the changes (git diff of the file since that blob) "
                  f"and update port_version.hpp.\n")
    if not args.no_build:
        print("building the engine ...", flush=True)
        subprocess.run(["swift", "build", "-c", "release", "--package-path", str(PACKAGE)],
                       check=True, stdout=subprocess.DEVNULL)
    workdir = CACHE / version / "engine"
    workdir.mkdir(parents=True, exist_ok=True)
    beam = "beam" in args.acquire
    trajectory = "trajectory" in args.acquire

    failed = False
    simulator_failure = None
    if "S" in args.stage:
        simulator = args.simulator
        if simulator is None:
            found = default_simulator()
            if found is None:
                raise SystemExit("stage S needs an iPhone simulator: none is available")
            _, simulator, simulator_name = found
            print(f"stage S on {simulator_name} ({simulator})")
        jobs = []
        for name in args.clips:
            if CLIPS[name].exists():
                fps = probe(CLIPS[name])[2]
                for acquire in args.acquire:
                    jobs.append((name, CLIPS[name], fps, acquire,
                                 sounds_file(CLIPS[name]) if acquire == "trajectory" else None))
        print("running the engine in the simulator ...", flush=True)
        simulator_failure = engine_simulator(jobs, workdir, simulator)
        if simulator_failure is not None:
            print("  the simulator tests failed:")
            for line in simulator_failure.splitlines()[-25:]:
                print(f"    {line}")
            failed = True

    for name in args.clips:
        path = CLIPS[name]
        if not path.exists():
            print(f"{name}: {path} is missing, skipped")
            continue
        width, height, fps = probe(path)
        print(f"{name}: {width}x{height} at {fps:g} fps")

        if beam:
            print(" beam")
            py_report, py_trace = python_run(name, path, CACHE / version, "beam")
            py_report_path = CACHE / version / f"{name}.json"
            if "A" in args.stage:
                cpp_report, cpp_trace = engine_raw(name, path, width, height, fps, workdir,
                                                   ["--acquire", "beam"])
                problems = check_raw(name, py_report["shots"], py_trace, cpp_report, cpp_trace,
                                     args.verbose)
                print(f"  A  {'identical' if not problems else 'DIVERGES'}: "
                      f"{len(py_report['shots'])} python shots, {len(cpp_report['shots'])} engine shots")
                for p in problems:
                    print(f"     {p}")
                failed |= bool(problems)
            if "B" in args.stage:
                cpp_report, cpp_path, cpp_trace = engine_decoded(name, path, fps, workdir, "B",
                                                                 ["--acquire", "beam"])
                failed |= check_decoded("B", name, py_report, py_report_path, py_trace, cpp_report,
                                        cpp_path, cpp_trace, args.verbose)
            if "S" in args.stage:
                result, trace = workdir / f"{name}.S.json", workdir / f"{name}.S.trace"
                if simulator_failure is not None or not result.exists():
                    print("  S  no result from the simulator")
                    failed = True
                else:
                    timing = workdir / f"{name}.S.txt"
                    if timing.exists():
                        print(f"  S  {timing.read_text().strip()}")
                    failed |= check_decoded("S", name, py_report, py_report_path, py_trace,
                                            json.loads(result.read_text()), result, trace, args.verbose)

        if trajectory:
            print(" trajectory")
            py = python_trajectory(name, path, CACHE / version / trajectory_key)
            py_report, py_trace = py["report"], py["trace"]
            py_report_path = CACHE / version / trajectory_key / f"{name}.json"
            sounds = py["sounds"]
            sound_args = ["--finder-sounds", str(sounds)] if sounds is not None else []
            print(f"  python: {len(py['flights'])} flights, {len(py_report['shots'])} shots"
                  f"{'' if sounds else ', no sounds file'}")
            if "A" in args.stage:
                table, flights = engine_raw_first_pass(name, path, width, height, fps, workdir, sounds)
                problems, blob_count = compare_tables(py["cache"], table)
                failed |= report("A", f"candidates ({blob_count} blobs)", problems)
                failed |= report("A", f"flights ({len(flights)})", compare_flights(py["flights"], flights))
                cpp_report, cpp_trace = engine_raw(
                    name, path, width, height, fps, workdir,
                    ["--acquire", "trajectory", "--candidates", str(table), *sound_args], tag="TA")
                problems = check_raw(name, py_report["shots"], py_trace, cpp_report, cpp_trace,
                                     args.verbose)
                print(f"  A  {'identical' if not problems else 'DIVERGES'}: "
                      f"{len(py_report['shots'])} python shots, {len(cpp_report['shots'])} engine shots")
                for p in problems:
                    print(f"     {p}")
                failed |= bool(problems)
            if "B" in args.stage:
                table, flights = workdir / f"{name}.TB.bin", workdir / f"{name}.TB.flights.json"
                cpp_report, cpp_path, cpp_trace = engine_decoded(
                    name, path, fps, workdir, "TB",
                    ["--acquire", "trajectory", *sound_args, "--candidates-out", str(table),
                     "--flights-out", str(flights)])
                problems, blob_count = compare_tables(py["cache"], table)
                failed |= report("B", f"candidates ({blob_count} blobs)", problems)
                failed |= report("B", "flights",
                                 compare_flights(py["flights"], json.loads(flights.read_text())["flights"]))
                failed |= check_decoded("B", name, py_report, py_report_path, py_trace, cpp_report,
                                        cpp_path, cpp_trace, args.verbose)
            if "S" in args.stage:
                result, trace = workdir / f"{name}.TS.json", workdir / f"{name}.TS.trace"
                flights = workdir / f"{name}.TS.flights.json"
                if simulator_failure is not None or not result.exists():
                    print("  S  no result from the simulator")
                    failed = True
                else:
                    timing = workdir / f"{name}.TS.txt"
                    if timing.exists():
                        print(f"  S  {timing.read_text().strip()}")
                    failed |= report("S", "flights",
                                     compare_flights(py["flights"],
                                                     json.loads(flights.read_text())["flights"]))
                    failed |= check_decoded("S", name, py_report, py_report_path, py_trace,
                                            json.loads(result.read_text()), result, trace, args.verbose)
            if "L" in args.stage:
                flights = workdir / f"{name}.TL.flights.json"
                cpp_report, cpp_path, _ = engine_decoded(
                    name, path, fps, workdir, "TL",
                    ["--acquire", "trajectory", "--live", *sound_args, "--flights-out", str(flights)])
                failed |= report("L", "live flights",
                                 compare_flights(py["flights"], json.loads(flights.read_text())["flights"]))
                pairs, missed, extra = compare_shots(py_report["shots"], cpp_report["shots"], 0, 0.01)
                print(f"  L  {len(pairs)} of {len(py_report['shots'])} python shots, {len(extra)} extra")
                failed |= bool(missed or extra)
    print("\nFAIL" if failed else "\nPASS")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
