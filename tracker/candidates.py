#!/usr/bin/env python3
"""
Candidate cache: every frame's motion blobs, computed once per clip.

The tracker decides what to look for while it looks: once a track exists it
searches a small window with relaxed gates, and while it has none it keeps
only the strongest blobs. A trajectory finder that weighs many hypotheses at
once needs the opposite: everything that moved, in every frame, with nothing
cut because of what the tracker happened to be doing. Decoding and
stabilising a clip is the slow part, so this does it once and writes the
blobs to captures/<clip stem>_candidates.npz, where a finder can read them in
seconds.

The preprocessing is the tracker's own, imported from motion_tracker.py: the
same blur, duplicate-frame test, stabiliser, pair difference, background
residual, adaptive threshold, and disturbed and hard-cut rules, so a frame
number, a pixel and a scene here mean what they mean in its report. Two
things differ on purpose:

- The background ignores track state. The tracker freezes it while a track
  is alive and resets it after each shot; here it is refreshed the way the
  tracker refreshes it while idle (every pixel, rate 0.25) on every new
  frame, and reset only on a hard cut.
- The gates are low. Blobs come from min(residual, pair difference), as in
  find_flight_candidates, kept from 4 px^2 with a peak (the blob's highest
  value of that minimum) of at least max(20, 1.5 x the pair difference's
  adaptive threshold). There is no area ceiling, no shape test and no top-N
  cut. Blobs whose residual is much weaker than their motion -- the place
  the arrow just left -- are kept but marked as ghosts.

  The peak is not find_flight_candidates' motion strength, the 85th
  percentile of the pair difference over the blob's bounding box. A thin
  diagonal streak fills too little of its box for that: EX1's arrow at
  frame 412 peaks at 139 but scores 17. It is stored as motion_strength.

Usage:
  python tracker/candidates.py session1.mp4
  python tracker/candidates.py example_videos/0908-*.mp4 --outdir captures

Reading a cache:
  import candidates
  cache = candidates.load("captures/session1_candidates.npz")
  cache.blobs_in(3766)        # rows of cache.blobs for frame 3766
"""

import argparse
import hashlib
import json
import time
from pathlib import Path

import cv2
import numpy as np

import motion_tracker as mt

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
VERSION = 1

# Running background rate, as the tracker uses while no track is forming.
BACKGROUND_RATE = 0.25
MIN_AREA = 4
PEAK_FLOOR = 20.0
PEAK_RATIO = 1.50
# find_flight_candidates rejects a blob whose residual median is below this
# fraction of its motion median: the arrow's previous position.
GHOST_RATIO = 0.65
# Everything find_candidates would otherwise filter on is opened up.
OPEN_GATES = {"min_area": MIN_AREA, "max_area": float("inf"),
              "min_aspect": 0, "max_aspect": float("inf")}

BLOB_FIELDS = (
    # frame (1-based, as the tracker's report) and scene (hard cuts so far)
    ("frame", np.int32), ("scene", np.int16),
    # moment centroid; contour area in px^2
    ("cx", np.float32), ("cy", np.float32), ("area", np.float32),
    # peak: highest min(residual, pair) over the box; mean: its mean above
    # the threshold (the tracker's strength); motion_strength: 85th
    # percentile of the pair difference over the box, and motion_fraction:
    # the box's share above the threshold in it (the tracker's two)
    ("peak", np.float32), ("mean", np.float32),
    ("motion_strength", np.float32), ("motion_fraction", np.float32),
    # median residual / median pair difference over the moving pixels;
    # ghost when below GHOST_RATIO
    ("fg_ratio", np.float32), ("ghost", np.bool_),
    # minAreaRect: long-axis angle in degrees, long and short side, and the
    # long axis's two ends -- the streak's endpoints when it is long and thin
    ("angle", np.float32), ("length", np.float32), ("width", np.float32),
    ("x1", np.float32), ("y1", np.float32),
    ("x2", np.float32), ("y2", np.float32),
    # axis-aligned bounding box
    ("bx", np.int16), ("by", np.int16), ("bw", np.int16), ("bh", np.int16),
)

FRAME_FIELDS = (
    ("frame", np.int32), ("time_s", np.float64),
    ("first", np.bool_), ("duplicate", np.bool_),
    ("stabilised", np.bool_), ("disturbed", np.bool_), ("hard_cut", np.bool_),
    ("scene", np.int16),
    # the tracker's adaptive threshold (on the residual), and the pair
    # difference's, which sets the blob threshold and peak gate
    ("adaptive", np.int16), ("pair_threshold", np.int16),
    ("changed_fraction", np.float32),
    ("blob_start", np.int32), ("blob_count", np.int32),
)


def blob_threshold(pair_threshold):
    """Binarisation level and peak gate, as find_flight_candidates sets them."""
    level = max(8, int(pair_threshold))
    return level, max(PEAK_FLOOR, PEAK_RATIO * level)


def frame_blobs(residual, pair_diff, pair_threshold):
    """All blobs of min(residual, pair_diff) that pass the low gates."""
    level, peak_gate = blob_threshold(pair_threshold)
    gates = dict(OPEN_GATES, thresh=level)
    current_motion = cv2.min(residual, pair_diff)
    candidates, _ = mt.find_candidates(current_motion, gates)
    rows = []
    for cand in candidates:
        x, y, w, h = cand.box
        motion = pair_diff[y:y + h, x:x + w]
        foreground = residual[y:y + h, x:x + w]
        active = motion > level
        if not active.any():
            continue
        peak = float(current_motion[y:y + h, x:x + w].max())
        if peak < peak_gate:
            continue
        motion_median = float(np.median(motion[active]))
        fg_ratio = float(np.median(foreground[active])) / max(motion_median, 1.0)
        rows.append((
            cand.cx, cand.cy, cand.area, peak, cand.strength,
            float(np.percentile(motion, 85)), float(np.mean(active)),
            fg_ratio, fg_ratio < GHOST_RATIO,
            cand.angle, cand.length, cand.length / cand.aspect,
            cand.p1[0], cand.p1[1], cand.p2[0], cand.p2[1], x, y, w, h,
        ))
    return rows


def tracker_params(gray_probe, fps):
    """The resolution-scaled parameters motion_tracker.main() derives."""
    cx0, cy0, cx1, cy1 = mt.content_bounds(gray_probe)
    res = np.hypot(cx1 - cx0, cy1 - cy0) / mt.REF_DIAG
    params = dict(mt.DEFAULTS)
    params["min_area"] = max(3, int(params["min_area"] * res * res))
    params["max_area"] = max(16, int(params["max_area"] * res * res))
    params["search_px"] = max(10, int(params["search_px"] * res))
    params["blur"] = max(3, int(round(params["blur"] * res)) | 1)
    border = max(2, int(mt.BORDER_PX * res))
    return params, border, res


def valid_bounds_for(gray, border):
    bx0, by0, bx1, by1 = mt.content_bounds(gray)
    return (
        min(bx0 + border, bx1 - 1), min(by0 + border, by1 - 1),
        max(bx1 - border, bx0 + border + 1),
        max(by1 - border, by0 + border + 1),
    )


def build(source, max_frames=0, progress=True, inspect=None):
    """Decode a clip and return (meta, frames, blobs, matrices).

    ``inspect``, if given, is called on every analysed frame as
    inspect(frame_idx, gray, residual, pair_diff, row) -- for contact sheets
    and debugging.
    """
    cap = cv2.VideoCapture(str(source))
    if not cap.isOpened():
        raise SystemExit(f"could not open source: {source}")
    fps = cap.get(cv2.CAP_PROP_FPS) or 30.0
    if not 1.0 <= fps <= 1000.0:
        fps = 30.0
    total = int(cap.get(cv2.CAP_PROP_FRAME_COUNT))

    stabiliser = mt.Stabiliser(max_corners=300)
    params = border = res = None
    valid_bounds = None
    prev_gray = background = None
    scene = 0
    frame_rows, matrices, blob_rows = [], [], []
    timing = {"decode": 0.0, "stabilise": 0.0, "difference": 0.0,
              "blobs": 0.0}
    started = time.time()
    frame_idx = 0
    while max_frames == 0 or frame_idx < max_frames:
        t = time.time()
        ok, frame = cap.read()
        if not ok:
            break
        frame_idx += 1
        if params is None:
            probe = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)
            params, border, res = tracker_params(probe, fps)
            valid_bounds = valid_bounds_for(probe, border)
        blur = max(1, params["blur"] | 1)
        gray = cv2.GaussianBlur(
            cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY), (blur, blur), 0
        )
        timing["decode"] += time.time() - t

        row = {"frame": frame_idx, "time_s": (frame_idx - 1) / fps,
               "first": False, "duplicate": False, "stabilised": False,
               "disturbed": False, "hard_cut": False, "scene": scene,
               "adaptive": 0, "pair_threshold": 0, "changed_fraction": 0.0,
               "blob_start": len(blob_rows), "blob_count": 0}
        matrix = None
        if prev_gray is None:
            prev_gray = gray
            background = gray.astype(np.float32)
            row["first"] = True
        elif mt.is_duplicate_frame(prev_gray, gray):
            # Nothing new to detect, and the background is not aged towards
            # a repeated image -- as in the tracker.
            row["duplicate"] = True
        else:
            t = time.time()
            matrix, _ = stabiliser.estimate(prev_gray, gray)
            if matrix is not None:
                aligned = stabiliser.warp(prev_gray, matrix, gray.shape)
                background = stabiliser.warp(background, matrix, gray.shape)
            else:
                aligned = prev_gray
            timing["stabilise"] += time.time() - t

            t = time.time()
            pair_diff = cv2.absdiff(aligned, gray)
            bg_u8 = np.clip(background, 0, 255).astype(np.uint8)
            residual = cv2.absdiff(bg_u8, gray)
            keep = np.zeros_like(residual)
            vx0, vy0, vx1, vy1 = valid_bounds
            keep[vy0:vy1, vx0:vx1] = residual[vy0:vy1, vx0:vx1]
            residual = keep

            adaptive = mt.adaptive_diff_threshold(
                residual, valid_bounds, params["thresh"]
            )
            pair_threshold = mt.adaptive_diff_threshold(
                pair_diff, valid_bounds, params["thresh"]
            )
            valid_pair = pair_diff[vy0:vy1, vx0:vx1]
            disturbance_level = max(22, adaptive)
            changed_fraction = (float(np.mean(valid_pair > disturbance_level))
                                if valid_pair.size else 1.0)
            alignment_failed = matrix is None
            hard_cut = (changed_fraction > 0.18 or
                        (alignment_failed and changed_fraction > 0.055))
            disturbed = changed_fraction > 0.025 or hard_cut
            timing["difference"] += time.time() - t

            t = time.time()
            blobs = frame_blobs(residual, pair_diff, pair_threshold)
            timing["blobs"] += time.time() - t

            if hard_cut:
                # As in the tracker, the cut frame opens the new scene.
                background = gray.astype(np.float32)
                valid_bounds = valid_bounds_for(gray, border)
                scene += 1
            else:
                cv2.accumulateWeighted(gray, background, BACKGROUND_RATE)

            row.update(scene=scene, stabilised=matrix is not None,
                       disturbed=disturbed,
                       hard_cut=hard_cut, adaptive=adaptive,
                       pair_threshold=pair_threshold,
                       changed_fraction=changed_fraction,
                       blob_count=len(blobs))
            blob_rows.extend((frame_idx, scene) + b for b in blobs)
            if inspect is not None:
                inspect(frame_idx, gray, residual, pair_diff, row)
            prev_gray = gray

        frame_rows.append(row)
        matrices.append(np.full((2, 3), np.nan) if matrix is None
                        else np.asarray(matrix, np.float64))
        if progress and frame_idx % 500 == 0:
            elapsed = time.time() - started
            print(f"  frame {frame_idx}/{total}: {len(blob_rows)} blobs, "
                  f"{1000 * elapsed / frame_idx:.1f} ms/frame", flush=True)
    cap.release()
    if params is None:
        raise SystemExit(f"no frames could be read from: {source}")

    seconds = time.time() - started
    frames = {name: np.array([r[name] for r in frame_rows], dtype=dtype)
              for name, dtype in FRAME_FIELDS}
    columns = list(zip(*blob_rows)) if blob_rows else [[]] * len(BLOB_FIELDS)
    blobs = {name: np.asarray(column, dtype=dtype)
             for (name, dtype), column in zip(BLOB_FIELDS, columns)}
    meta = {
        "version": VERSION,
        "source": str(source),
        "source_bytes": Path(source).stat().st_size,
        "fps": fps,
        "width": int(prev_gray.shape[1]),
        "height": int(prev_gray.shape[0]),
        "frames": frame_idx,
        "params": dict(params),
        "resolution_scale": float(res),
        "border": border,
        "background_rate": BACKGROUND_RATE,
        "min_area": MIN_AREA,
        "peak_gate": f"max({PEAK_FLOOR:g}, {PEAK_RATIO:g} x pair_threshold)",
        "ghost_ratio": GHOST_RATIO,
        "matrix": "prev->current affine of the previous non-duplicate "
                  "frame; NaN where none was estimated",
        "motion_tracker_sha1": hashlib.sha1(
            (HERE / "motion_tracker.py").read_bytes()).hexdigest(),
        "build_seconds": round(seconds, 2),
        "timing_seconds": {k: round(v, 2) for k, v in timing.items()},
    }
    return meta, frames, blobs, np.stack(matrices)


def save(path, meta, frames, blobs, matrices):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    arrays = {f"frame_{k}": v for k, v in frames.items()}
    arrays.update({f"blob_{k}": v for k, v in blobs.items()})
    np.savez_compressed(path, meta=np.array(json.dumps(meta)),
                        matrix=matrices, **arrays)


class Cache:
    """A loaded candidate cache: per-frame and per-blob columns."""

    def __init__(self, path):
        with np.load(path) as data:
            self.meta = json.loads(str(data["meta"]))
            self.matrix = data["matrix"]
            self.frames = {k[len("frame_"):]: data[k] for k in data.files
                           if k.startswith("frame_")}
            self.blobs = {k[len("blob_"):]: data[k] for k in data.files
                          if k.startswith("blob_")}
        self.fps = self.meta["fps"]

    def row(self, frame):
        """Index of a 1-based frame number in the per-frame columns."""
        return int(frame) - int(self.frames["frame"][0])

    def blobs_in(self, frame):
        """Indices into the blob columns for one frame."""
        i = self.row(frame)
        start = int(self.frames["blob_start"][i])
        return np.arange(start, start + int(self.frames["blob_count"][i]))


def load(path):
    return Cache(path)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("sources", nargs="+", help="video files")
    ap.add_argument("--outdir", default=str(ROOT / "captures"))
    ap.add_argument("--max-frames", type=int, default=0,
                    help="stop after this many frames (0: the whole clip)")
    args = ap.parse_args()
    for source in args.sources:
        source = Path(source)
        out = Path(args.outdir) / f"{source.stem}_candidates.npz"
        print(f"{source}: building candidate cache", flush=True)
        meta, frames, blobs, matrices = build(source, args.max_frames)
        save(out, meta, frames, blobs, matrices)
        n = meta["frames"]
        dup = int(frames["duplicate"].sum())
        timing = ", ".join(f"{k} {v:.1f}s"
                           for k, v in meta["timing_seconds"].items())
        print(f"{source.name}: {n} frames ({dup} duplicate, "
              f"{int(frames['disturbed'].sum())} disturbed, "
              f"{int(frames['hard_cut'].sum())} hard cuts), "
              f"{len(blobs['frame'])} blobs "
              f"({int(blobs['ghost'].sum())} ghosts) in "
              f"{meta['build_seconds']:.1f}s = "
              f"{1000 * meta['build_seconds'] / max(n, 1):.1f} ms/frame "
              f"[{timing}] -> {out} "
              f"({out.stat().st_size / 1e6:.1f} MB)", flush=True)


if __name__ == "__main__":
    main()
