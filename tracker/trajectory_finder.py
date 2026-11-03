#!/usr/bin/env python3
"""
Trajectory finder: arrows found as whole flights over a window of frames.

The tracker acquires greedily: one chain of three blobs that pass its
per-blob gates becomes the track, and until that track ends nothing else can
start. The failure audit (tracker/failure_audit.py) showed what that costs on
session1: arrows lost because a false track was alive, because a distant
arrow's dots are too small or too round for the gates, or because a fast
arrow is a single streak. This finder looks at the candidate cache
(tracker/candidates.py) instead, where every blob of every frame is kept, and
asks a different question: which blobs, over a fraction of a second, line up
into one physically plausible flight?

A flight here is:
- points on distinct frames, at most MAX_GAP picture frames apart;
- on one straight line in the picture, allowing a slight curve (an arrow's
  path is a straight line in space bent a little by gravity, and a straight
  line projects to a straight line);
- moving steadily along it in one direction, where the step per frame may
  shrink or grow smoothly. An arrow flying away from the camera slows down in
  the picture -- 230, 160, 110, 80, 55 px per frame -- so a constant-velocity
  prediction is the wrong model; the position fits s(t) = (a + b t)/(1 + c t)
  instead, which covers constant speed and that perspective slow-down.

Every hypothesis is grown at once; nothing is locked and there is no
cooldown, so a false flight cannot hide a real one. Blobs that recur at one
place (leaves, flags, flickering posts) may join a flight but cannot seed
one, and they count against it.

Sound is a hint, as in the app's SoundHint: a strong flight always counts, a
medium one only when a release was heard near its start or the clip never
showed that its microphone hears releases.

  python tracker/trajectory_finder.py session1.mp4 --report captures/traj.json
  python tracker/shot_regression.py --report captures/traj.json --path -v
"""

import argparse
import json
import sys
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))
import candidates as candidate_cache  # noqa: E402

PARAMS = {
    # Picture frames (duplicates skipped) allowed between two points.
    "max_gap": 2,
    # Speed along the path between two points, px per source frame.
    "min_speed": 6.0,
    "max_speed": 700.0,
    # How far a point may sit off the line: a base plus a share of its
    # distance from the path's centre (curvature, blob centroid jitter).
    "perp_px": 5.0,
    "perp_share": 0.03,
    # One step's speed against the previous one.
    "step_ratio_min": 0.25,
    "step_ratio_max": 3.0,
    # Recurrence: a blob with a blob within this radius in at least this many
    # other frames of the surrounding window is scenery.
    "recur_px": 6.0,
    "recur_frames": 3,
    "recur_window": 45,
    # Only blobs this strong and this large seed a flight; any blob may join
    # one. On session1 the labelled arrows' blobs have peaks of 50 or more
    # 95% of the time (median 95) against a median of 23 for all blobs, and
    # areas of 29 px^2 or more, so three seedable points can be had from
    # nearly every flight while most of the clutter cannot seed at all.
    "seed_peak": 40.0,
    "seed_area": 16.0,
    "seed_min_speed": 10.0,
    # At most this many of a frame's seedable blobs seed, the strongest by
    # peak (ties in blob order). Seeding tries every triplet over three
    # frames, so its work goes with the cube of this. Steady footage has a
    # few seedable blobs a frame (session1: 4 or fewer in 99% of frames, at
    # most 382 in a one-frame burst), but a hand-held walk through brush
    # (IMG_0066) has about 700 in every frame: 1e9 triplets a frame, and
    # more memory than a phone has. The rest may still join a flight.
    "seed_max": 40,
    # A one-frame streak this long and thin is a flight on its own.
    "streak_length": 60.0,
    "streak_thinness": 6.0,
    # Score bars: strong always counts; medium needs the sound hint.
    "strong": 14.0,
    "medium": 4.5,
    # Sound window around a flight's first point, seconds (SoundHint's).
    "sound_before": 1.2,
    "sound_after": 0.3,
    # Flights starting this close together are one shot.
    "merge_s": 0.5,
    # A landing shakes the target face, its seams and the arrows already in
    # it for up to a second, and that motion lines up into short flights of
    # its own right where the arrow went in (0908-1, 0908-3). A flight that
    # starts within settle_s of another's last point and comes within this
    # share of the frame diagonal of it is that shaking (the tracker's
    # after_landing rule, applied to the finder's flights) -- if it is also
    # short. Shaking moves a seam or a shaft a little (65 and 135 px in those
    # clips); a real next arrow crosses the picture, and an earlier long
    # flight that was not an arrow must not hide it (session1's shot 10).
    "settle_s": 1.0,
    "settle_share": 0.09,
    "settle_length_share": 0.12,
    # An impact shakes the whole backstop: 0908-4's frames hold 2-15 blobs
    # while the arrow flies and 110-240 for the second after it lands. Grown
    # on into that clutter, the arrow's flight picked up a chance point that
    # spoiled its fit, and a chance chain in the clutter outscored it. So a
    # flight does not grow into a frame whose blob count, and the next
    # picture frame's, reach shake_ratio times the median of its own frames'
    # (and at least shake_floor). A one-frame burst is not the shake: the
    # dust session1's shot 10 kicks up as it lands is the last point of its
    # flight. A flight through steady clutter (session1's shots 41 and 42,
    # 160-830 blobs a frame) is measured against its own frames, so it is
    # not affected.
    "shake_floor": 50,
    "shake_ratio": 4.0,
}


CONTRAST_REF = 70.0


class Segment:
    """One scene of a clip: its picture frames, blobs and a common frame of
    reference for their positions."""

    def __init__(self, cache, rows):
        frames = cache.frames
        blobs = cache.blobs
        self.rows = rows
        self.frame = frames["frame"][rows].astype(int)
        self.time = frames["time_s"][rows]
        # Map every frame's pixels into the first frame's: the stabiliser's
        # prev->current affines, chained and inverted.
        to_ref = []
        chain = np.eye(3)
        for k, row in enumerate(rows):
            matrix = cache.matrix[row]
            if k and not np.isnan(matrix).any():
                chain = np.vstack([matrix, [0, 0, 1]]) @ chain
            to_ref.append(np.linalg.inv(chain))
        self.points = []   # per frame: (n, 2) positions in the reference
        self.index = []    # per frame: indices into the cache's blob columns
        for k, row in enumerate(rows):
            start = int(frames["blob_start"][row])
            idx = np.arange(start, start + int(frames["blob_count"][row]))
            idx = idx[~blobs["ghost"][idx]]
            xy = np.column_stack([blobs["cx"][idx], blobs["cy"][idx],
                                  np.ones(len(idx))])
            self.points.append((xy @ to_ref[k].T)[:, :2])
            self.index.append(idx)
        self.count = np.array([len(idx) for idx in self.index])
        self.recurrent = self._recurrence(cache.params)
        params = cache.params
        self.seedable = []
        for rec, idx in zip(self.recurrent, self.index):
            peak = blobs["peak"][idx]
            seedable = ~rec & (peak >= params["seed_peak"]) & \
                (blobs["area"][idx] >= params["seed_area"])
            strong = np.flatnonzero(seedable)
            if len(strong) > params["seed_max"]:
                order = np.argsort(-peak[strong], kind="stable")
                seedable[strong[order[params["seed_max"]:]]] = False
            self.seedable.append(seedable)

    def _recurrence(self, params):
        radius, window = params["recur_px"], params["recur_window"]
        cells = {}
        for k, pts in enumerate(self.points):
            for x, y in pts:
                cells.setdefault((int(x // radius), int(y // radius)), []).append(
                    (k, x, y))
        out = []
        for k, pts in enumerate(self.points):
            flags = np.zeros(len(pts), bool)
            for i, (x, y) in enumerate(pts):
                cx, cy = int(x // radius), int(y // radius)
                seen = set()
                for dx in (-1, 0, 1):
                    for dy in (-1, 0, 1):
                        for g, u, v in cells.get((cx + dx, cy + dy), ()):
                            if g != k and abs(g - k) <= window and \
                                    (u - x) ** 2 + (v - y) ** 2 <= radius ** 2:
                                seen.add(g)
                flags[i] = len(seen) >= params["recur_frames"]
            out.append(flags)
        return out


def fit_line(xy):
    """Centre and unit direction of the points' principal axis, oriented
    from the first point to the last."""
    centre = xy.mean(axis=0)
    _, _, vt = np.linalg.svd(xy - centre, full_matrices=False)
    direction = vt[0]
    if np.dot(xy[-1] - xy[0], direction) < 0:
        direction = -direction
    return centre, direction


def projective_residual(t, s):
    """RMS error of s(t) = (a + b t)/(1 + c t), fitted linearly."""
    if len(t) < 4:
        return 0.0
    t = t - t[0]
    design = np.column_stack([np.ones_like(t), t, -t * s])
    coef, *_ = np.linalg.lstsq(design, s, rcond=None)
    a, b, c = coef
    denominator = 1 + c * t
    if np.any(denominator <= 0.05):
        return float("inf")
    return float(np.sqrt(np.mean(((a + b * t) / denominator - s) ** 2)))


class Flight:
    __slots__ = ("seg", "chain", "score", "features")

    def __init__(self, seg, chain):
        self.seg = seg
        self.chain = chain  # [(frame position in segment, point index)]

    def xy(self):
        return np.array([self.seg.points[k][i] for k, i in self.chain])

    def frames(self):
        return [int(self.seg.frame[k]) for k, _ in self.chain]


def _candidates_along(seg, k, centre, direction, s_last, v_last, dt,
                      params, curve=None):
    """Points of frame k that continue the path one step past s_last."""
    pts = seg.points[k]
    if not len(pts):
        return None
    rel = pts - centre
    s = rel @ direction
    perp = rel @ np.array([-direction[1], direction[0]])
    if curve is not None:
        perp = perp - np.polyval(curve, s)
    step = (s - s_last) / dt
    tol = params["perp_px"] + params["perp_share"] * np.abs(s)
    ok = ((np.abs(perp) <= tol) & (step >= params["min_speed"]) &
          (step <= params["max_speed"]))
    if v_last is not None:
        ratio = step / max(v_last, 1e-6)
        ok &= (ratio >= params["step_ratio_min"]) & (ratio <= params["step_ratio_max"])
    if not ok.any():
        return None
    if v_last is None:
        cost = np.abs(perp) / tol
    else:
        cost = np.abs(perp) / tol + np.abs(step - v_last) / max(v_last, 6.0)
    cost = np.where(ok, cost, np.inf)
    return int(np.argmin(cost))


def grow(seg, chain, params):
    """Extend a chain forwards and backwards in time, one point per frame."""
    for direction_in_time in (1, -1):
        while True:
            ordered = chain if direction_in_time == 1 else chain[::-1]
            xy = np.array([seg.points[k][i] for k, i in ordered])
            times = np.array([seg.frame[k] for k, _ in ordered], float)
            centre, axis = fit_line(xy)
            s = (xy - centre) @ axis
            curve = None
            if len(xy) >= 5:
                perp = (xy - centre) @ np.array([-axis[1], axis[0]])
                curve = np.polyfit(s, perp, 2)
            dts = np.abs(np.diff(times))
            v_last = (s[-1] - s[-2]) / dts[-1] if len(s) >= 2 else None
            last_k = ordered[-1][0]
            shaken = max(params["shake_floor"], params["shake_ratio"] *
                         np.median(seg.count[[k for k, _ in chain]]))
            added = False
            for gap in range(1, params["max_gap"] + 1):
                k = last_k + gap * direction_in_time
                if not 0 <= k < len(seg.frame):
                    break
                if np.all(seg.count[k:k + 2] >= shaken):
                    continue  # the target shaking, not this flight
                dt = abs(seg.frame[k] - times[-1])
                pick = _candidates_along(seg, k, centre, axis, s[-1], v_last,
                                         dt, params, curve)
                if pick is not None:
                    if direction_in_time == 1:
                        chain = chain + [(k, pick)]
                    else:
                        chain = [(k, pick)] + chain
                    added = True
                    break
            if not added:
                break
    return chain


def seeds(seg, params):
    """Triplets of seedable points, one per frame, that line up, yielded as
    they are found (a busy segment has far too many to hold at once)."""
    n = len(seg.frame)
    gap = params["max_gap"]
    pts = [seg.points[k][seg.seedable[k]] for k in range(n)]
    ids = [np.flatnonzero(seg.seedable[k]) for k in range(n)]
    for a in range(n):
        A, ia = pts[a], ids[a]
        if not len(A):
            continue
        for b in range(a + 1, min(n, a + gap + 1)):
            B, ib = pts[b], ids[b]
            if not len(B):
                continue
            dt1 = seg.frame[b] - seg.frame[a]
            ab = B[None, :, :] - A[:, None, :]
            dist = np.hypot(ab[..., 0], ab[..., 1])
            speed = dist / dt1
            pa, pb = np.nonzero((speed >= params["seed_min_speed"]) &
                                (speed <= params["max_speed"]))
            if not len(pa):
                continue
            u = ab[pa, pb] / dist[pa, pb, None]
            for c in range(b + 1, min(n, b + gap + 1)):
                C, ic = pts[c], ids[c]
                if not len(C):
                    continue
                dt2 = seg.frame[c] - seg.frame[b]
                bc = C[None, :, :] - B[pb][:, None, :]
                along = np.einsum("pcj,pj->pc", bc, u)
                perp = np.abs(bc[..., 0] * u[:, None, 1] - bc[..., 1] * u[:, None, 0])
                ratio = (along / dt2) / speed[pa, pb][:, None]
                tol = params["perp_px"] + params["perp_share"] * dist[pa, pb][:, None]
                hit_p, hit_c = np.nonzero(
                    (perp <= tol) & (ratio >= params["step_ratio_min"]) &
                    (ratio <= params["step_ratio_max"]) &
                    (along / dt2 >= params["seed_min_speed"]))
                for p, q in zip(hit_p, hit_c):
                    yield [(a, int(ia[pa[p]])), (b, int(ib[pb[p]])),
                           (c, int(ic[q]))]


def describe(flight, cache, params):
    seg = flight.seg
    xy = flight.xy()
    times = np.array(flight.frames(), float)
    centre, axis = fit_line(xy)
    s = (xy - centre) @ axis
    perp = (xy - centre) @ np.array([-axis[1], axis[0]])
    if len(xy) >= 5:
        perp = perp - np.polyval(np.polyfit(s, perp, 2), s)
    steps = np.diff(s) / np.maximum(np.diff(times), 1)
    idx = np.array([seg.index[k][i] for k, i in flight.chain])
    recurrent = np.array([seg.recurrent[k][i] for k, i in flight.chain])
    peak = cache.blobs["peak"][idx]
    return {
        "points": len(xy),
        "span_frames": int(times[-1] - times[0]) + 1,
        "length_px": float(s[-1] - s[0]),
        "peak_speed": float(steps.max()) if len(steps) else 0.0,
        "perp_rms": float(np.sqrt(np.mean(perp ** 2))),
        "model_rms": projective_residual(times, s),
        "mean_peak": float(peak.mean()),
        "recurrent_share": float(recurrent.mean()),
    }


def score(features):
    """One number for how much a flight looks like an arrow."""
    n = features["points"]
    value = float(n)
    value -= 2.0 * features["recurrent_share"] * n
    value -= 0.25 * max(0.0, features["perp_rms"] - 2.0)
    value -= 0.10 * min(features["model_rms"], 40.0)
    value += 0.5 * min(features["length_px"] / 150.0, 3.0)
    # Contrast: on session1 a real arrow's blobs average a peak of about 84
    # against about 47 for the flights that are not arrows (leaves, posts,
    # shadows on dim grass), so a faint chain needs more points to count.
    return value * float(np.clip(features["mean_peak"] / CONTRAST_REF,
                                 0.3, 1.8)) ** 1.5


def streak_flights(seg, cache, params):
    """Single frames holding one long thin streak, as fast arrows leave."""
    out = []
    blobs = cache.blobs
    for k, idx in enumerate(seg.index):
        for i, b in enumerate(idx):
            if seg.recurrent[k][i]:
                continue
            length, width = float(blobs["length"][b]), float(blobs["width"][b])
            if length >= params["streak_length"] and \
                    length / max(width, 1.0) >= params["streak_thinness"]:
                out.append((k, i, b))
    return out


def find(cache, params=PARAMS, sounds=None):
    """All flights in a cached clip, scored, merged into shots."""
    return shots_from(all_flights(cache, params), cache, params, sounds)


def all_flights(cache, params=PARAMS):
    """Every grown flight in a cached clip, scored, before any is chosen."""
    cache.params = params
    frames = cache.frames
    picture = np.flatnonzero(~frames["duplicate"] & ~frames["first"])
    flights = []
    for scene in np.unique(frames["scene"][picture]):
        rows = picture[frames["scene"][picture] == scene]
        rows = rows[~frames["hard_cut"][rows]]
        if len(rows) < 2:
            continue
        seg = Segment(cache, rows)
        grown = set()
        for chain in seeds(seg, params):
            if all(link in grown for link in chain):
                continue
            chain = grow(seg, chain, params)
            grown.update(chain)
            flight = Flight(seg, chain)
            flight.features = describe(flight, cache, params)
            flight.score = score(flight.features)
            flights.append(flight)
        for k, i, b in streak_flights(seg, cache, params):
            if (k, i) in grown:
                continue
            flight = Flight(seg, [(k, i)])
            length = float(cache.blobs["length"][b])
            flight.features = {
                "points": 1, "span_frames": 1, "length_px": length,
                "peak_speed": length, "perp_rms": 0.0, "model_rms": 0.0,
                "mean_peak": float(cache.blobs["peak"][b]),
                "recurrent_share": 0.0, "streak": True,
            }
            # Scored like any flight. A streak with nothing after it is one
            # observation; session1's one-frame streak (shot 6) carries on
            # as a dotted flight, which is how it is found. A fixed pass for
            # every heard streak added eight false shots.
            flight.score = score(flight.features)
            flights.append(flight)
    return flights


def heard(start_s, sounds, params):
    return any(start_s - params["sound_before"] <= t <= start_s + params["sound_after"]
               for t in sounds)


def shots_from(flights, cache, params, sounds):
    fps = cache.fps
    flights = sorted(flights, key=lambda f: -f.score)
    sounds = sounds or []
    # SoundHint's rule: sound can only speak against a flight once some
    # strong flight was heard -- otherwise the microphone may hear nothing.
    hears = any(f.score >= params["strong"] and
                heard((f.frames()[0] - 1) / fps, sounds, params) for f in flights)
    kept = []
    for flight in flights:
        start_s = (flight.frames()[0] - 1) / fps
        if flight.score < params["medium"]:
            continue
        if flight.score < params["strong"] and hears and \
                not heard(start_s, sounds, params):
            continue
        if any(abs(start_s - (other.frames()[0] - 1) / fps) <= params["merge_s"]
               for other in kept):
            continue
        kept.append(flight)
    kept.sort(key=lambda f: f.frames()[0])
    diagonal = float(np.hypot(cache.meta.get("width", 1080),
                              cache.meta.get("height", 1920)))
    reach = params["settle_share"] * diagonal
    settled = []
    for flight in kept:
        start = flight.frames()[0]
        points = flight_points(flight, cache)
        short = flight.features["length_px"] <= params["settle_length_share"] * diagonal
        shaking = short and any(
            0 <= (start - earlier.frames()[-1]) / fps <= params["settle_s"] and
            any(np.hypot(x - end[0], y - end[1]) <= reach for x, y in points)
            for earlier in settled
            for end in [flight_points(earlier, cache)[-1]]
        )
        if not shaking:
            settled.append(flight)
    kept = settled
    shots = []
    for number, flight in enumerate(kept, 1):
        frames_ = flight.frames()
        idx = [flight.seg.index[k][i] for k, i in flight.chain]
        path = [[round(float(cache.blobs["cx"][b]), 1),
                 round(float(cache.blobs["cy"][b]), 1)] for b in idx]
        start_s = (frames_[0] - 1) / fps
        shots.append({
            "shot": number,
            "start_frame": frames_[0],
            "end_frame": frames_[-1],
            "start_seconds": round(start_s, 4),
            "impact_seconds": round(frames_[-1] / fps, 4),
            "path_frames": frames_,
            "path_px": path,
            # Rows of the candidate cache's blob columns, one per point, so
            # motion_tracker.py --acquire trajectory can seed a Track.
            "blob_index": [int(b) for b in idx],
            "visible_points": len(frames_),
            "peak_speed_px_per_frame": round(flight.features["peak_speed"], 2),
            "score": round(flight.score, 3),
            "heard": heard(start_s, sounds, params),
            "features": {k: (round(v, 3) if isinstance(v, float) else v)
                         for k, v in flight.features.items()},
            "scene": int(cache.frames["scene"][flight.seg.rows[0]]),
            "found_by": "trajectory",
        })
    return shots


def flight_points(flight, cache):
    """A flight's points in each frame's own pixels, as the report gives them."""
    return [(float(cache.blobs["cx"][flight.seg.index[k][i]]),
             float(cache.blobs["cy"][flight.seg.index[k][i]]))
            for k, i in flight.chain]


def load_sounds(path):
    if not path or not Path(path).is_file():
        return []
    data = json.loads(Path(path).read_text())
    return data["sounds"] if isinstance(data, dict) else data


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("source", help="video file (its cache must exist)")
    ap.add_argument("--cache", default=None,
                    help="candidate cache (default captures/<stem>_candidates.npz)")
    ap.add_argument("--sounds", default=None,
                    help="release times (default captures/<stem>_sounds.json)")
    ap.add_argument("--no-sound", action="store_true")
    ap.add_argument("--report", required=True)
    args = ap.parse_args()
    source = Path(args.source)
    cache_path = Path(args.cache or ROOT / "captures" / f"{source.stem}_candidates.npz")
    cache = candidate_cache.load(cache_path)
    sounds = [] if args.no_sound else load_sounds(
        args.sounds or ROOT / "captures" / f"{source.stem}_sounds.json")
    shots = find(cache, PARAMS, sounds)
    report = {
        "source": str(source),
        "fps": cache.fps,
        "frames_read": int(cache.frames["frame"][-1]),
        "finder_params": PARAMS,
        "shots": shots,
    }
    Path(args.report).parent.mkdir(parents=True, exist_ok=True)
    Path(args.report).write_text(json.dumps(report, indent=1))
    print(f"{source.name}: {len(shots)} shots -> {args.report}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
