#!/usr/bin/env python3
"""
Failure audit: why each real shot was missed and what each false shot was.

Reads the tracker's `--audit` log (every blob with the acquisition gates it
fails, the beam, and why tracks ended), its report, and the truth file. For
each missed shot it follows the arrow's labelled positions (`arrow_px`)
through the log and names the first thing that lost it. For each false shot
it says where the track was and what the frames held. Contact sheets with the
blobs, beam and tracks drawn over the frames go to captures/audit/.

  python tracker/motion_tracker.py --source session1.mp4 --headless \\
      --acquire beam --report captures/session1_audit_report.json \\
      --audit captures/session1_audit.jsonl
  python tracker/failure_audit.py                     # table + sheets
  python tracker/failure_audit.py --propose-labels    # suggest arrow_px

Frame numbers are the tracker's: 1-based, frame f is at (f - 1) / fps.
"""

import argparse
import json
import sys
from collections import Counter
from pathlib import Path

import cv2
import numpy as np

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))
import motion_tracker as mt  # noqa: E402
import shot_regression as sr  # noqa: E402
from media import media_path  # noqa: E402

DEFAULT_TRUTH = HERE / "regression" / "session1_truth.json"
DEFAULT_AUDIT = ROOT / "captures" / "session1_audit.jsonl"
DEFAULT_REPORT = ROOT / "captures" / "session1_audit_report.json"
SHEETS = ROOT / "captures" / "audit"
# A blob within this many px of a labelled arrow position is that arrow.
NEAR_PX = 18.0
# Frames searched for a shot's arrow: from just before its release to the
# end of the regression's matching window.
BEFORE_FRAMES = 8
AFTER_FRAMES = int(round(sr.AFTER_S * 30)) + 6

# Blob row layout written by motion_tracker.audit_blobs.
CX, CY, AREA, ASPECT, ANGLE, LENGTH, STRENGTH, GATES = range(8)


class _Blob:
    """Just enough of a Candidate for TrajectoryAcquirer's static checks."""

    def __init__(self, row):
        self.cx, self.cy = row[CX], row[CY]
        self.area, self.aspect, self.angle = row[AREA], row[ASPECT], row[ANGLE]
        self.strength = row[STRENGTH]


def transition_failure(observations, cand, frame, min_speed, max_speed, diag,
                       observed=()):
    """Why TrajectoryAcquirer._transition rejects this extension, or None.

    Mirrors `_transition` gate for gate; tests check the two agree.
    """
    last = observations[-1]
    dt = frame - last.frame
    if not 1 <= dt <= 2:
        return "gap"
    dx, dy = cand.cx - last.cx, cand.cy - last.cy
    speed = float(np.hypot(dx, dy) / dt)
    if speed < min_speed:
        return "too_slow"
    if speed > min(max_speed, 0.8 * diag):
        return "too_fast"
    if mt.TrajectoryAcquirer._still_occupied(observed, last,
                                             float(np.hypot(dx, dy))):
        return "still_occupied"
    move_angle = float(np.degrees(np.arctan2(dy, dx)))
    if mt.angle_difference(cand.angle, move_angle) > 60.0:
        return "axis_current"
    if mt.angle_difference(last.angle, move_angle) > 75.0:
        return "axis_previous"
    if len(observations) >= 2:
        vx, vy = mt.Tracklet(observations).velocity
        old_speed = max(float(np.hypot(vx, vy)), 1e-6)
        direction_error = abs((move_angle - np.degrees(np.arctan2(vy, vx))
                               + 180.0) % 360.0 - 180.0)
        if direction_error > 45.0:
            return "turn"
        if not 0.30 <= speed / old_speed <= 3.0:
            return "speed_ratio"
        pred_x, pred_y = last.cx + vx * dt, last.cy + vy * dt
        if float(np.hypot(cand.cx - pred_x, cand.cy - pred_y)) > \
                max(12.0, old_speed * 0.9 * dt):
            return "prediction"
    return None


def load_audit(path, windows):
    """Frame records inside any window, and every event."""
    frames, events = {}, []
    with open(path) as handle:
        for line in handle:
            record = json.loads(line)
            if "event" in record:
                events.append(record)
            elif any(a <= record["frame"] <= b for a, b in windows):
                frames[record["frame"]] = record
    return frames, events


def release_frame(seconds, fps):
    return int(round(seconds * fps)) + 1


def nearest(rows, x, y, limit=NEAR_PX):
    best, best_d = None, limit
    for row in rows:
        d = float(np.hypot(row[CX] - x, row[CY] - y))
        if d <= best_d:
            best, best_d = row, d
    return best


def path_near(path, labels, limit=2 * NEAR_PX):
    """True when a track or beam path follows the labelled arrow."""
    by_frame = {f: (x, y) for f, x, y in labels}
    hits = sum(1 for f, x, y in path
               if f in by_frame and
               np.hypot(x - by_frame[f][0], y - by_frame[f][1]) <= limit)
    return hits >= 2


def classify_miss(shot, frames, events, fps, min_speed, diag):
    """Name what lost a real shot, with the evidence behind it."""
    labels = shot.get("arrow_px") or []
    if not labels:
        return "unlabelled", "no arrow_px in the truth file", {}
    lf = [f for f, _, _ in labels]
    states = Counter(frames[f]["state"] for f in lf if f in frames)
    dup = [f for f in lf if f not in frames]
    seen, gates, observed = [], Counter(), {}
    for f, x, y in labels:
        record = frames.get(f)
        if record is None:
            continue
        blob = nearest(record["blobs"], x, y)
        motion = nearest(record["motion"], x, y)
        seen.append((f, blob, motion, record["state"]))
        if blob is not None:
            gates.update(blob[GATES] or ["pass"])
    detail = {"states": dict(states), "duplicates": len(dup),
              "gates": dict(gates)}

    tracks = [e for e in events if e.get("event") == "track_start"]
    own = [e for e in tracks if path_near(e["track"]["path"], labels)]
    if own:
        start = own[0]
        end = next((e for e in events if e.get("event") in
                    ("track_end", "cut_kill", "video_end") and
                    e["track"]["start"] == start["track"]["start"]), None)
        detail["track_start"] = start["track"]["start"]
        if end is None:
            return "ended_early", "track on the arrow never ended", detail
        if end["event"] == "cut_kill":
            return "ended_early", f"track killed by a hard cut at {end['frame']}", detail
        if not end.get("shot", False):
            return "ended_early", f"track on the arrow ended: {end.get('failure')}", detail
        return "matched_late", ("a shot was made from the arrow but outside "
                                "the matching window"), detail

    busy = [f for f, _, _, s in seen if s in ("track", "cooldown", "not_ready")]
    if seen and len(busy) >= max(1, len(seen) - 2):
        blocker = next((frames[f]["track"] for f in busy
                        if frames[f]["track"] is not None), None)
        why = (f"tracker busy ({', '.join(sorted(set(frames[f]['state'] for f in busy)))})"
               + (f" with the track started at {blocker['start']}" if blocker else ""))
        return "blocked", why, detail
    if seen and all(s == "disturbed" for _, _, _, s in seen):
        return "disturbed", "every arrow frame was marked disturbed", detail

    usable = [(f, b) for f, b, _, s in seen
              if s == "acquire" and b is not None and not b[GATES]]
    if not any(b is not None for _, b, _, _ in seen):
        has_motion = sum(1 for _, _, m, _ in seen if m is not None)
        if has_motion:
            return "no_candidate", (f"no residual blob on the arrow; the small "
                                    f"motion detector saw it in {has_motion} "
                                    f"frames"), detail
        return "no_candidate", "nothing on the arrow in either difference", detail
    if len(usable) < 3:
        top = gates.most_common()
        named = ", ".join(f"{g} x{n}" for g, n in top if g != "pass")
        return "filtered", f"only {len(usable)} arrow blobs passed: {named}", detail

    # Enough clean blobs in acquisition frames: replay the beam's transitions
    # along the arrow and report the first rejection.
    max_speed = 12.0 * min_speed
    chain, reasons = [], Counter()
    for f, b in usable:
        cand = _Blob(b)
        if chain:
            observed_blobs = [_Blob(r) for r in frames[f]["blobs"]
                              if not {"area_small", "area_large", "aspect_low",
                                      "aspect_high"} & set(r[GATES])]
            failure = transition_failure(chain, cand, f, min_speed, max_speed,
                                         diag, observed_blobs)
            if failure:
                reasons[failure] += 1
                chain = [mt.Observation(f, cand)]
                continue
        chain.append(mt.Observation(f, cand))
        if len(chain) >= 3:
            break
    detail["transitions"] = dict(reasons)
    if len(chain) >= 3:
        return "confirm_rejected", ("3 arrow blobs chain, but no track started "
                                    "(linearity, score or clutter needing 5)"), detail
    return "chain_rejected", ("arrow blobs pass the gates but the beam drops "
                              "them: " + ", ".join(f"{r} x{n}" for r, n in
                                                   reasons.most_common())), detail


def shot_scene_note(record):
    if record is None:
        return "duplicate frame"
    return f"{record['state']}, changed {record['changed']:.3f}"


def describe_false(shot, frames, events, sounds, fps):
    """What a false shot's track followed."""
    start = shot["start_frame"]
    record = frames.get(start)
    path = shot["path_px"]
    length = float(np.hypot(path[-1][0] - path[0][0], path[-1][1] - path[0][1]))
    heard = any(shot["start_seconds"] - 1.2 <= s <= shot["start_seconds"] + 0.3
                for s in sounds)
    return {
        "points": shot["visible_points"],
        "speed": round(shot["peak_speed_px_per_frame"], 1),
        "path_len": round(length, 1),
        "landing": shot["confidence"],
        "found_by": shot.get("found_by", "flight"),
        "cluttered": (shot.get("acquisition") or {}).get("cluttered"),
        "on_screen": shot_scene_note(record),
        "heard": heard,
    }


def propose_labels(shot, frames, fps, window=None):
    """Suggest an arrow path from the motion blobs: the longest straight,
    monotonic chain near the release. A human confirms it on the sheet."""
    first = release_frame(shot["video_s"], fps) - BEFORE_FRAMES
    last = release_frame(shot["video_s"], fps) + AFTER_FRAMES
    if window:
        first, last = window
    points = []
    for f in range(first, last + 1):
        record = frames.get(f)
        if record is None or record["cut"]:
            continue
        for row in record["motion"]:
            if row[STRENGTH] >= 25 and row[AREA] >= 3:
                points.append((f, row[CX], row[CY], row[STRENGTH]))
    if not points:
        return None
    # Something lit in many frames at one place is scenery, not an arrow.
    static = set()
    for i, (f, x, y, _) in enumerate(points):
        frames_there = {g for g, u, v, _ in points
                        if g != f and abs(u - x) < 5 and abs(v - y) < 5}
        if len(frames_there) >= 3:
            static.add(i)
    points = [p for i, p in enumerate(points) if i not in static]
    by_frame = {}
    for p in points:
        by_frame.setdefault(p[0], []).append(p)
    best, best_score = None, 0.0
    for a in points:
        for gap in (1, 2):
            for b in by_frame.get(a[0] + gap, []):
                step = np.hypot(b[1] - a[1], b[2] - a[2])
                if not 8 <= step / gap <= 700:
                    continue
                ux, uy = (b[1] - a[1]) / step, (b[2] - a[2]) / step
                chain = [a, b]
                for direction in (1, -1):
                    edge = chain[-1] if direction == 1 else chain[0]
                    f = edge[0] + direction
                    misses = 0
                    while first <= f <= last and misses <= 2:
                        options = []
                        for p in by_frame.get(f, []):
                            rx, ry = p[1] - a[1], p[2] - a[2]
                            along = rx * ux + ry * uy
                            across = abs(-rx * uy + ry * ux)
                            edge_along = (edge[1] - a[1]) * ux + (edge[2] - a[2]) * uy
                            ahead = (along - edge_along) * direction
                            if across <= 6 + 0.02 * abs(along) and 2 <= ahead <= 700:
                                options.append((across, p))
                        if options:
                            edge = min(options)[1]
                            chain = chain + [edge] if direction == 1 else [edge] + chain
                            misses = 0
                        else:
                            misses += 1
                        f += direction
                score = len(chain) + 0.001 * sum(p[3] for p in chain)
                if len(chain) >= 3 and score > best_score:
                    best, best_score = chain, score
    if best is None:
        return None
    return [[p[0], round(p[1], 1), round(p[2], 1)] for p in best]


def render_sheet(video, out_path, frames, f0, f1, labels=(), title="",
                 tracks=()):
    """Frames f0..f1 cropped around the arrow, with blobs and paths drawn."""
    xs = [x for _, x, _ in labels] + [x for t in tracks for _, x, _ in t]
    ys = [y for _, _, y in labels] + [y for t in tracks for _, _, y in t]
    cap = cv2.VideoCapture(str(video))
    width = int(cap.get(cv2.CAP_PROP_FRAME_WIDTH))
    height = int(cap.get(cv2.CAP_PROP_FRAME_HEIGHT))
    if xs:
        cx0, cx1 = max(0, int(min(xs)) - 140), min(width, int(max(xs)) + 140)
        cy0, cy1 = max(0, int(min(ys)) - 140), min(height, int(max(ys)) + 140)
    else:
        cx0, cy0, cx1, cy1 = 0, 0, width, height
    if cx1 - cx0 < 320:
        mid = (cx0 + cx1) // 2
        cx0, cx1 = max(0, mid - 160), min(width, mid + 160)
    if cy1 - cy0 < 320:
        mid = (cy0 + cy1) // 2
        cy0, cy1 = max(0, mid - 160), min(height, mid + 160)
    tile_h = 300
    scale = tile_h / float(cy1 - cy0)
    tiles = []
    for f in range(f0, f1 + 1):
        cap.set(cv2.CAP_PROP_POS_FRAMES, f - 1)
        ok, image = cap.read()
        if not ok:
            break
        crop = image[cy0:cy1, cx0:cx1].copy()
        crop = cv2.resize(crop, None, fx=scale, fy=scale)

        def at(x, y):
            return int(round((x - cx0) * scale)), int(round((y - cy0) * scale))

        record = frames.get(f)
        state = "dup" if record is None else record["state"]
        if record is not None:
            for row in record["blobs"][:60]:
                if not (cx0 <= row[CX] < cx1 and cy0 <= row[CY] < cy1):
                    continue
                colour = (0, 220, 0) if not row[GATES] else (0, 0, 255)
                r = max(3, int(row[LENGTH] * scale / 2))
                cv2.circle(crop, at(row[CX], row[CY]), r, colour, 1)
                if row[GATES]:
                    cv2.putText(crop, ",".join(g[:4] for g in row[GATES]),
                                at(row[CX] + 6, row[CY]), cv2.FONT_HERSHEY_PLAIN,
                                0.8, colour, 1)
            for hypothesis in record["beam"]:
                if len(hypothesis) >= 2:
                    pts = np.int32([at(x, y) for _, x, y in hypothesis])
                    cv2.polylines(crop, [pts], False, (255, 200, 0), 1)
            if record["track"] is not None:
                pts = np.int32([at(x, y) for _, x, y in record["track"]["path"]])
                cv2.polylines(crop, [pts], False, (255, 0, 255), 2)
        for t in tracks:
            pts = np.int32([at(x, y) for g, x, y in t if g <= f])
            if len(pts) >= 2:
                cv2.polylines(crop, [pts], False, (255, 0, 255), 2)
        for g, x, y in labels:
            if g == f:
                cv2.drawMarker(crop, at(x, y), (0, 255, 255),
                               cv2.MARKER_CROSS, 14, 2)
        cv2.rectangle(crop, (0, 0), (crop.shape[1], 18), (0, 0, 0), -1)
        cv2.putText(crop, f"f{f} {state}", (3, 13), cv2.FONT_HERSHEY_PLAIN,
                    1.0, (255, 255, 255), 1)
        tiles.append(crop)
    cap.release()
    if not tiles:
        return
    per_row = 8
    blank = np.zeros_like(tiles[0])
    while len(tiles) % per_row:
        tiles.append(blank)
    sheet = np.vstack([np.hstack(tiles[i:i + per_row])
                       for i in range(0, len(tiles), per_row)])
    header = np.zeros((26, sheet.shape[1], 3), np.uint8)
    cv2.putText(header, title, (4, 18), cv2.FONT_HERSHEY_SIMPLEX, 0.55,
                (255, 255, 255), 1)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    cv2.imwrite(str(out_path), np.vstack([header, sheet]),
                [cv2.IMWRITE_JPEG_QUALITY, 85])


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--truth", default=str(DEFAULT_TRUTH))
    ap.add_argument("--audit", default=str(DEFAULT_AUDIT))
    ap.add_argument("--report", default=str(DEFAULT_REPORT))
    ap.add_argument("--sounds", default=None,
                    help="JSON list of release times in seconds, to say "
                         "whether each false shot was heard")
    ap.add_argument("--sheets", default=str(SHEETS))
    ap.add_argument("--propose-labels", default=None, metavar="OUT",
                    help="write suggested arrow_px for every shot to OUT and "
                         "draw them for review")
    ap.add_argument("--no-sheets", action="store_true")
    args = ap.parse_args()

    truth = sr.load_truth(args.truth)
    report = json.loads(Path(args.report).read_text())
    fps = report["fps"]
    video = media_path(truth["video"])
    width, height = report["working_size"]
    diag = float(np.hypot(width, height))
    min_speed = max(2.0, 15.0 * (diag / np.hypot(2160, 3840)) * 60.0 / fps)
    result = sr.evaluate(truth, report)
    found = sorted(report["shots"], key=lambda s: s["start_seconds"])
    used = {round(s["start_seconds"], 2) for s in found} - set(result["false_s"])
    false_shots = [s for s in found if round(s["start_seconds"], 2) not in used]

    windows = []
    for shot in truth["shots"]:
        rf = release_frame(shot["video_s"], fps)
        windows.append((rf - BEFORE_FRAMES - 40, rf + AFTER_FRAMES))
    for shot in false_shots:
        windows.append((shot["start_frame"] - 10, shot["end_frame"] + 10))
    frames, events = load_audit(args.audit, windows)
    sheets = Path(args.sheets)

    if args.propose_labels:
        proposals = {}
        for shot in truth["shots"]:
            labels = propose_labels(shot, frames, fps)
            proposals[shot["id"]] = labels
            if labels and not args.no_sheets:
                render_sheet(video, sheets / f"label_{shot['id']:02d}.jpg", frames,
                             labels[0][0] - 2, labels[-1][0] + 3, labels,
                             f"shot {shot['id']} proposed arrow (yellow +)")
            print(f"#{shot['id']:2} {shot['video_s']:7.2f}s  "
                  f"{len(labels) if labels else 0} points  {labels}")
        Path(args.propose_labels).write_text(json.dumps(proposals, indent=1))
        return 0

    sounds = json.loads(Path(args.sounds).read_text()) if args.sounds else []
    if isinstance(sounds, dict):
        sounds = sounds.get("sounds", [])
    by_id = {shot["id"]: shot for shot in truth["shots"]}
    print(f"{video.name}: {len(result['matched'])}/{len(truth['shots'])} found, "
          f"{len(result['missed'])} missed, {len(result['false_s'])} false\n")
    print("MISSED")
    classes = Counter()
    for shot_id in result["missed"]:
        shot = by_id[shot_id]
        cls, why, detail = classify_miss(shot, frames, events, fps, min_speed, diag)
        classes[cls] += 1
        print(f"  #{shot_id:2} {shot['video_s']:7.2f}s  {cls:16} {why}")
        print(f"        states={detail.get('states')} gates={detail.get('gates')}"
              + (f" transitions={detail['transitions']}" if detail.get("transitions") else ""))
        labels = shot.get("arrow_px") or []
        if labels and not args.no_sheets:
            render_sheet(video, sheets / f"miss_{shot_id:02d}.jpg", frames,
                         labels[0][0] - 3, labels[-1][0] + 4, labels,
                         f"miss #{shot_id} {cls}: {why}"[:150])
    print("\n  by class: " + ", ".join(f"{c} {n}" for c, n in classes.most_common()))

    print("\nFALSE")
    for shot in false_shots:
        info = describe_false(shot, frames, events, sounds, fps)
        print(f"  {shot['start_seconds']:7.2f}s  f{shot['start_frame']}  " +
              "  ".join(f"{k}={v}" for k, v in info.items()))
        if not args.no_sheets:
            path = [[f, x, y] for f, (x, y) in zip(shot["path_frames"], shot["path_px"])]
            render_sheet(video, sheets / f"false_{shot['start_frame']}.jpg", frames,
                         shot["start_frame"] - 3, shot["end_frame"] + 4, (),
                         f"false {shot['start_seconds']:.2f}s", tracks=[path])
    return 0


if __name__ == "__main__":
    sys.exit(main())
