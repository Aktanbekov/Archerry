#!/usr/bin/env python3
"""
Four-panel trajectory and impact tracker for fast, small objects.

Panels:
  [ original + overlay ] [ stabilised previous frame ]
  [ residual, display-brightened ] [ gray frame N ]

Detection uses a stabilised, slowly-updated background rather than a plain
frame-to-frame absolute difference.  That distinction is important: a plain
difference contains an equally plausible blob at both the old and new arrow
positions and loses the arrow completely as soon as it stops.  The background
residual contains the current arrow only and keeps showing it after impact.

Keys:
  space  pause / resume
  a      toggle manual ROI mode (drag a box on the 'tracker' window)
  c      lock onto the current best candidate
  d      cancel lock, return to auto-scan
  .      step one frame (while paused)
  j / l  seek 5 seconds back / forward (arrow keys do the same)
  f      toggle full screen
  v      cycle through the four displays and the diagnostic grid
  1-4    show original, previous, residual or grayscale full size
  r      restart the clip from the first frame
  s      save the current 4-panel composite to disk
  q      quit

Usage:
  python motion_tracker.py --source shot.mp4
  python motion_tracker.py --source 0
  python motion_tracker.py --source shot.mp4 --headless --report shot.json
"""

import argparse
import json
import time
from collections import deque
from pathlib import Path

import cv2
import numpy as np

# --------------------------------------------------------------------------
# Tunables. These are starting points; use the trackbars to find real values
# for your footage, then hard-code what works.
# --------------------------------------------------------------------------
# Measured on 2160x3840 60fps handheld phone footage: the arrow streak runs
# 405-1694 px^2, aspect 1.7-5.2, 34-135 px long, moving ~60 px/frame. At
# thresh 55 / blur 9 that footage yields <1 stray blob per frame, so these
# are measured values rather than starting points. Areas are px^2 at the
# working resolution, so --scale rescales them automatically.
DEFAULTS = {
    "thresh": 55,        # diff intensity that counts as motion (0-255)
    "blur": 9,           # gaussian kernel, odd. Kills sensor noise.
    "min_area": 200,     # px^2. Below this = noise.
    "max_area": 6000,    # px^2. Above this = camera shake or a cloud.
    "min_aspect": 15,    # x10. Arrow streaks are elongated; 15 means ratio 1.5
    "max_aspect": 120,   # x10. Above ratio 12 it is a letterbox seam, not an
                         # arrow -- measured arrows never exceed 5.3.
    "search_px": 200,    # radius of the predicted-position search window
    "coast_frames": 8,   # how long to keep a lock alive with no detection
}

# Track creation and impact are deliberately not exposed as sliders.  A slider
# can make a weak one-frame blob look convincing, but it cannot establish that
# the blob follows a physically coherent flight.  These values are scaled by
# resolution and source FPS in main().
ACQUIRE_CONFIRM_FRAMES = 3
ACQUIRE_MAX_HYPOTHESES = 24
# Three blobs that line up mean very different things in a still frame and in
# one where wind is shaking a hillside of scrub. In the quiet case a chain of
# three is strong evidence; where hundreds of blobs are appearing every frame,
# some trio of them lines up by luck alone, and that is what manufactures
# confident-looking "flights" out of moving foliage. So the bar rises with the
# clutter instead of staying fixed: a real arrow in wind is still visible for
# many frames and can pay the higher price, while a coincidence rarely
# survives being asked for a fourth and fifth point.
ACQUIRE_CLUTTER_CANDIDATES = 20   # high-signal blobs before evidence must grow
ACQUIRE_CLUTTER_RESIDUAL = 0.003  # fraction of frame differing from background
ACQUIRE_CLUTTER_CONFIRM_FRAMES = 5
# Tried and reverted: relaxing the acquisition speed floor in quiet frames.
# session05's 2:19 shot flies nearly away from the camera at a distant
# backstop and crawls at 13-17 px/frame, so no three consecutive observations
# ever clear the 15 px/frame floor and the shot is never acquired, though the
# arrow is plainly visible and lands in frame. Dropping the floor to 0.65x in
# quiet frames does find it -- and costs seven real shots on session1, four of
# them acquired in frames that were not quiet at all: the slow chains that now
# confirm create tracks which never become shots but do change what the
# tracker is doing when the genuine shot arrives. Raising the confirmation
# length for slow chains did not recover them. Left as is: the floor is worth
# one long-range miss per session until there is a way to admit a slow flight
# without letting slow coincidences start tracks.
ACQUIRE_SIGNAL_RATIO = 1.50
REF_FPS = 60.0
REF_MIN_SPEED = 15.0       # px/frame at REF_DIAG and REF_FPS
MAX_TURN_DEG = 38.0
IMPACT_HOLD_FRAMES = 3
# How far one observation of a wobbling shaft may point from the others. An
# embedded arrow swings through a few tens of degrees at most; a line further
# off is something else that happened to cross the search window.
WOBBLE_MAX_SWING_DEG = 35.0
# Distinct lines kept from each frame of a wobble search, and the shortest
# median shaft, as a fraction of search_px, a wobble may be confirmed from.
WOBBLE_LINES_PER_FRAME = 6
WOBBLE_MIN_LENGTH = 0.35
# A wobble's pivot must move less than this fraction of what its free end does.
WOBBLE_PIVOT_STILLNESS = 0.75
# LandingWatch (below): its beam admits streaks up to this multiple of
# max_area, a chain must have this many points before its stop is searched for
# a landing, and at most this many searches run at once.
LANDING_WATCH_AREA_FACTOR = 8
LANDING_WATCH_MIN_OBSERVATIONS = 3
LANDING_WATCH_MAX_SEARCHES = 2
LANDING_WATCH_HISTORY = 6
# Shake an impact may give the target face, as a fraction of search_px; see
# impact_tolerance().
IMPACT_SHIFT_TOLERANCE = 0.04
# How long after a landing the shaking it causes can pass for a new flight.
LANDING_SETTLE_S = 1.0
BACKGROUND_ALPHA = 0.08
DISTURBANCE_FRACTION = 0.075

# Warping the previous frame pulls undefined content in at the edges, which
# BORDER_REPLICATE smears into a bright band -- a huge, highly elongated
# "object" hugging the frame edge. Blank that margin out of the diff. Given
# at the reference resolution below; scaled to whatever is actually loaded.
BORDER_PX = 120

# While a track is alive, detection is already gated to a small window around
# the prediction and scored by distance, so the acquisition filters can be
# relaxed. Both matter near impact: the arrow slows, so the streak shortens
# (area falls) and stops being a streak at all (aspect falls to ~1.0). Held
# at acquisition strength, those two filters drop the arrow several frames
# before it lands -- while still being what stops round noise starting a
# track in the first place.
TRACK_AREA_RELAX = 0.3
TRACK_ASPECT_RELAX = 10      # x10, i.e. ratio 1.0: shape no longer required

# The area tunables above were measured at this resolution. Everything is
# rescaled from it, so the same defaults work on 4K, 1080p or anything else.
REF_DIAG = float(np.hypot(2160, 3840))

# name -> trackbar maximum. Only these are live-adjustable; anything in
# DEFAULTS but not here is read from DEFAULTS and never touched at runtime.
TRACKBARS = [
    ("thresh", 120), ("blur", 21), ("min_area", 2000),
    ("max_area", 20000), ("min_aspect", 60), ("max_aspect", 400),
    ("search_px", 400),
]

PANEL_W = 960   # large primary view; diagnostics are fitted to the same height
RAIL_W = 400    # wide enough for readable controls on a laptop display
DEFAULT_WINDOW_H = 900
MIN_PLAYER_H = 720

SEEK_SECONDS = 5.0
# waitKeyEx codes for the arrow keys. highgui reports them differently per
# backend -- Cocoa hands back the NSEvent function-key codes, GTK the keysyms,
# Qt its own -- and none of them survive the & 0xFF mask used for letters.
SEEK_BACK_KEYS = frozenset({63234, 65361, 2424832})
SEEK_FORWARD_KEYS = frozenset({63235, 65363, 2555904})


# --------------------------------------------------------------------------
# Stabilisation
# --------------------------------------------------------------------------
class Stabiliser:
    """
    Warps the previous frame into the current frame's coordinate system so that
    camera motion does not show up in the difference image.

    Without this, a handheld phone at 240fps makes the entire frame light up
    and every detection is garbage. This is the single most important step
    for handheld footage.
    """

    def __init__(self, max_corners=200):
        self.max_corners = max_corners
        self.last_matrix = None
        self.last_quality = None

    def estimate(self, prev_gray, cur_gray):
        """
        Estimate prev->current camera motion.

        A forward/backward optical-flow check removes points on waving leaves,
        limbs and compression glitches before RANSAC.  ``quality`` is returned
        for diagnostics and, more importantly, lets the caller distinguish a
        trustworthy warp from a scene cut instead of silently diffing two
        unrelated frames.
        """
        pts_prev = cv2.goodFeaturesToTrack(
            prev_gray, maxCorners=self.max_corners,
            qualityLevel=0.01, minDistance=20, blockSize=7,
        )
        if pts_prev is None or len(pts_prev) < 12:
            self.last_matrix, self.last_quality = None, None
            return None, None

        pts_cur, status, _ = cv2.calcOpticalFlowPyrLK(
            prev_gray, cur_gray, pts_prev, None,
            winSize=(21, 21), maxLevel=3,
        )
        if pts_cur is None:
            self.last_matrix, self.last_quality = None, None
            return None, None

        pts_back, status_back, _ = cv2.calcOpticalFlowPyrLK(
            cur_gray, prev_gray, pts_cur, None,
            winSize=(21, 21), maxLevel=3,
        )
        if pts_back is None:
            self.last_matrix, self.last_quality = None, None
            return None, None

        ok = (status.flatten() == 1) & (status_back.flatten() == 1)
        fb_error = np.linalg.norm(
            pts_prev.reshape(-1, 2) - pts_back.reshape(-1, 2), axis=1
        )
        ok &= fb_error < 1.5
        good_prev = pts_prev.reshape(-1, 2)[ok]
        good_cur = pts_cur.reshape(-1, 2)[ok]
        if len(good_prev) < 12:
            self.last_matrix, self.last_quality = None, None
            return None, None

        matrix, inliers = cv2.estimateAffinePartial2D(
            good_prev, good_cur, method=cv2.RANSAC, ransacReprojThreshold=3.0,
        )
        if matrix is None:
            self.last_matrix, self.last_quality = None, None
            return None, None

        linear = matrix[:, :2]
        scale = float(np.sqrt(abs(np.linalg.det(linear))))
        rotation = float(np.degrees(np.arctan2(linear[1, 0], linear[0, 0])))
        translation = float(np.hypot(matrix[0, 2], matrix[1, 2]))
        diag = float(np.hypot(*cur_gray.shape))
        inlier_mask = inliers.ravel().astype(bool) if inliers is not None else None
        inlier_count = int(inlier_mask.sum()) if inlier_mask is not None else 0
        inlier_ratio = inlier_count / max(len(good_prev), 1)

        # Adjacent handheld frames can move, but a huge scale/rotation/jump is
        # a cut or a corrupt optical-flow estimate, never useful stabilisation.
        if (not 0.90 <= scale <= 1.10 or abs(rotation) > 12.0 or
                translation > 0.12 * diag or inlier_count < 10 or
                inlier_ratio < 0.35):
            self.last_matrix, self.last_quality = None, None
            return None, None

        projected = cv2.transform(good_prev.reshape(-1, 1, 2), matrix)
        errors = np.linalg.norm(projected.reshape(-1, 2) - good_cur, axis=1)
        if inlier_mask is not None and inlier_mask.any():
            errors = errors[inlier_mask]
        quality = {
            "inliers": inlier_count,
            "inlier_ratio": float(inlier_ratio),
            "rmse": float(np.sqrt(np.mean(errors * errors))),
            "scale": scale,
            "rotation": rotation,
            "translation": translation,
        }
        self.last_matrix, self.last_quality = matrix, quality
        return matrix, quality

    @staticmethod
    def warp(image, matrix, shape, border_mode=cv2.BORDER_REPLICATE):
        h, w = shape[:2]
        return cv2.warpAffine(
            image, matrix, (w, h), flags=cv2.INTER_LINEAR,
            borderMode=border_mode,
        )

    def align(self, prev_gray, cur_gray):
        """Backward-compatible convenience wrapper used by older callers."""
        matrix, _ = self.estimate(prev_gray, cur_gray)
        if matrix is None:
            return prev_gray, False

        warped = self.warp(prev_gray, matrix, cur_gray.shape)
        return warped, True


# --------------------------------------------------------------------------
# Detection
# --------------------------------------------------------------------------
class Candidate:
    __slots__ = (
        "cx", "cy", "area", "box", "aspect", "angle", "length",
        "p1", "p2", "strength", "threshold", "motion_strength",
        "motion_fraction",
    )

    def __init__(self, contour):
        m = cv2.moments(contour)
        if m["m00"] > 0:
            self.cx = m["m10"] / m["m00"]
            self.cy = m["m01"] / m["m00"]
        else:
            x, y, w, h = cv2.boundingRect(contour)
            self.cx, self.cy = x + w / 2.0, y + h / 2.0

        self.area = cv2.contourArea(contour)
        self.box = cv2.boundingRect(contour)

        # minAreaRect gives the true elongation of a blur streak, which an
        # axis-aligned bounding box would miss for diagonal flight paths.
        (rcx, rcy), (rw, rh), ang = cv2.minAreaRect(contour)
        long_side, short_side = max(rw, rh), max(min(rw, rh), 1e-6)
        self.aspect = long_side / short_side
        self.length = long_side
        self.angle = ang if rw >= rh else ang + 90.0
        theta = np.radians(self.angle)
        dx = np.cos(theta) * long_side * 0.5
        dy = np.sin(theta) * long_side * 0.5
        self.p1 = (float(rcx - dx), float(rcy - dy))
        self.p2 = (float(rcx + dx), float(rcy + dy))
        self.strength = 0.0
        self.threshold = 0
        self.motion_strength = 0.0
        self.motion_fraction = 0.0

    def translate(self, dx, dy):
        self.cx += dx
        self.cy += dy
        x, y, w, h = self.box
        self.box = (x + int(dx), y + int(dy), w, h)
        self.p1 = (self.p1[0] + dx, self.p1[1] + dy)
        self.p2 = (self.p2[0] + dx, self.p2[1] + dy)
        return self

    def tip(self, velocity):
        """Return the leading endpoint of the fitted streak/shaft."""
        vx, vy = velocity
        if abs(vx) + abs(vy) < 1e-6:
            return (self.cx, self.cy)
        projection1 = self.p1[0] * vx + self.p1[1] * vy
        projection2 = self.p2[0] * vx + self.p2[1] * vy
        return self.p1 if projection1 >= projection2 else self.p2


def find_candidates(diff, params, roi=None):
    """Threshold the difference image and return plausible moving blobs."""
    # Morphology needs a few pixels of context beyond a tracking ROI.  Cropping
    # first clipped streaks at the gate edge and biased their endpoint toward
    # the prediction, which is especially damaging at impact.
    work = diff
    offset = (0, 0)
    if roi is not None:
        x, y, w, h = roi
        if w <= 0 or h <= 0:
            return [], np.zeros((0, 0), np.uint8)
        pad = 3
        x0, y0 = max(0, x - pad), max(0, y - pad)
        x1, y1 = min(diff.shape[1], x + w + pad), min(diff.shape[0], y + h + pad)
        work = diff[y0:y1, x0:x1]
        offset = (x0, y0)

    _, mask = cv2.threshold(work, params["thresh"], 255, cv2.THRESH_BINARY)
    # An isotropic opening deletes a one- or two-pixel arrow shaft.  Closing
    # joins compression-broken pieces while the area/shape tests below remove
    # isolated noise without erasing the object we are looking for.
    mask = cv2.morphologyEx(
        mask, cv2.MORPH_CLOSE, np.ones((3, 3), np.uint8), iterations=1
    )
    mask = cv2.dilate(mask, cv2.getStructuringElement(cv2.MORPH_CROSS, (3, 3)),
                      iterations=1)

    contours, _ = cv2.findContours(
        mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE
    )

    out = []
    min_aspect = params["min_aspect"] / 10.0
    max_aspect = params["max_aspect"] / 10.0
    for c in contours:
        cand = Candidate(c)
        if not (params["min_area"] <= cand.area <= params["max_area"]):
            continue
        if not (min_aspect <= cand.aspect <= max_aspect):
            continue
        bx, by, bw, bh = cand.box
        patch = work[by:by + bh, bx:bx + bw]
        if patch.size:
            cand.strength = float(np.mean(patch[patch > params["thresh"]])) \
                if np.any(patch > params["thresh"]) else 0.0
        cand.threshold = int(params["thresh"])
        cand.translate(*offset)

        if roi is not None:
            rx, ry, rw_, rh_ = roi
            if not (rx <= cand.cx < rx + rw_ and ry <= cand.cy < ry + rh_):
                continue
        out.append(cand)

    if roi is not None:
        rx, ry, rw_, rh_ = roi
        mx0, my0 = rx - offset[0], ry - offset[1]
        mask = mask[my0:my0 + rh_, mx0:mx0 + rw_]
    return out, mask


def adaptive_diff_threshold(diff, bounds, ceiling):
    """Scene-adaptive threshold based on robust background residual noise."""
    x0, y0, x1, y1 = bounds
    sample = diff[y0:y1:4, x0:x1:4].astype(np.float32).ravel()
    if sample.size < 64:
        return max(8, int(ceiling))
    median = float(np.median(sample))
    mad = float(np.median(np.abs(sample - median)))
    sigma = max(1.0, 1.4826 * mad)
    # ``ceiling`` remains a useful UI control, but clean footage is allowed a
    # lower threshold so a thin, anti-aliased shaft survives resampling.
    return int(np.clip(median + 6.0 * sigma + 3.0, 10, max(10, ceiling)))


def find_flight_candidates(residual, pair_diff, params, roi, noise_threshold):
    """Recover small current-frame signals hidden in a background contour.

    The minimum of the two differences keeps fresh motion which also differs
    from the preflight background. The old position in a frame-to-frame diff
    alone is not evidence of where the arrow is now.
    """
    detect = dict(params)
    detect["thresh"] = max(8, int(noise_threshold))
    detect["min_area"] = max(2, int(params["min_area"] * 0.08))
    detect["min_aspect"] = 10
    current_motion = cv2.min(residual, pair_diff)
    candidates, _ = find_candidates(current_motion, detect, roi)
    out = []
    for cand in candidates:
        x, y, w, h = cand.box
        motion = pair_diff[y:y + h, x:x + w]
        foreground = residual[y:y + h, x:x + w]
        active = motion > detect["thresh"]
        if not active.any():
            continue
        # Reject a disappearing old shaft even if background interpolation
        # leaves a weaker residual at its previous location.
        if np.median(foreground[active]) < 0.65 * np.median(motion[active]):
            continue
        cand.motion_strength = float(np.percentile(motion, 85))
        cand.motion_fraction = float(np.mean(active))
        if cand.motion_strength >= max(20.0, 1.50 * detect["thresh"]):
            out.append(cand)
    return out


def angle_difference(a, b):
    """Smallest unoriented line-angle difference, in degrees (0..90)."""
    return abs((a - b + 90.0) % 180.0 - 90.0)


def _signed_direction(a, b):
    """Oriented direction a minus b, in degrees (-180..180)."""
    return (float(a) - float(b) + 180.0) % 360.0 - 180.0


def _direction_difference(a, b):
    """Smallest oriented direction difference, in degrees (0..180)."""
    return abs(_signed_direction(a, b))


def _mean_direction(angles):
    """Circular mean of oriented directions given in degrees."""
    radians = np.radians(np.float64(angles))
    return float(np.degrees(np.arctan2(np.sin(radians).mean(),
                                       np.cos(radians).mean())))


def _wobble_consensus(observations, params):
    """The largest set of wobble lines that agree on one shaft and one pivot.

    Each observation is (frame, pivot, free end, direction from pivot to free
    end in degrees, length); a frame may contribute several. Every line is
    tried as the shaft, and the one that the most frames agree with wins, one
    line per frame. Returns (frames, pivots, free ends, directions, lengths,
    mean direction) for at least four frames spanning five, or None.

    The pivot may wander along the shaft, where Hough segments stop short of
    a fading tip, but hardly across it: every swing of an embedded shaft
    passes through the point where it entered the target.
    """
    if len(observations) < 4:
        return None
    frames = np.int32([item[0] for item in observations])
    pivots = np.float32([item[1] for item in observations])
    frees = np.float32([item[2] for item in observations])
    angles = np.float32([item[3] for item in observations])
    lengths = np.float32([item[4] for item in observations])
    across_limit = max(12.0, 0.30 * float(params["search_px"]))

    def agreeing(centre, centre_angle, length):
        axis = np.float32([np.cos(np.radians(centre_angle)),
                           np.sin(np.radians(centre_angle))])
        normal = np.float32([-axis[1], axis[0]])
        along = (pivots - centre) @ axis
        across = (pivots - centre) @ normal
        along_limit = max(across_limit, 0.25 * float(length))
        chosen = {}
        for i in range(len(observations)):
            if (_direction_difference(angles[i], centre_angle) >
                    WOBBLE_MAX_SWING_DEG or abs(across[i]) > across_limit or
                    abs(along[i]) > along_limit):
                continue
            distance = abs(float(across[i])) + 0.5 * abs(float(along[i]))
            if frames[i] not in chosen or distance < chosen[frames[i]][0]:
                chosen[frames[i]] = (distance, i)
        return sorted(i for _, i in chosen.values())

    def spread(points):
        return float(np.median(np.linalg.norm(
            points - np.median(points, axis=0), axis=1)))

    # Both ends of an end-on arrow can gather the same frames, and a stray
    # line can tip the count either way. Mechanics decides: the embedded
    # end stays where it is while the free end swings, so a set whose
    # "free" ends are the still ones has them the wrong way round. Among
    # sets the right way round, most frames win, then the stiller pivot.
    best, best_key = [], None
    for i in range(len(observations)):
        members = agreeing(pivots[i], angles[i], lengths[i])
        if len(members) < 2:
            continue
        pivot_spread = spread(pivots[members])
        if pivot_spread > WOBBLE_PIVOT_STILLNESS * spread(frees[members]):
            continue
        key = (len(members), -pivot_spread)
        if best_key is None or key > best_key:
            best, best_key = members, key
    for _ in range(2):
        if len(best) < 4:
            return None
        best = agreeing(np.median(pivots[best], axis=0),
                        _mean_direction(angles[best]),
                        float(np.median(lengths[best])))
    if len(best) < 4 or frames[best].max() - frames[best].min() < 5:
        return None
    return (frames[best], pivots[best], frees[best], angles[best],
            lengths[best], _mean_direction(angles[best]))


def is_duplicate_frame(previous, current, level=12, tolerance=8):
    """True when this frame carries no new image content at all.

    Phone slow-motion exports, screen recordings and anything conformed from
    a lower capture rate repeat each image: session05 is a 30fps file whose
    frames only change every second frame.  A repeat is not a frame in which
    the arrow held still -- it is not a frame at all -- so counting it as a
    missed detection halves the observations a flight can offer and starts
    the impact clock twice as fast as it should run.

    Real content is unmistakable here: a repeat differs by nothing but codec
    noise, while even a small, distant arrow lights up hundreds of pixels.
    """
    if previous is None or current is None or previous.shape != current.shape:
        return False
    difference = cv2.absdiff(previous, current)
    return cv2.countNonZero((difference > level).view(np.uint8)) <= tolerance


def content_bounds(gray, level=8):
    """
    Locate the real picture inside a padded frame, as (x0, y0, x1, y1).

    Phone and social exports are routinely letterboxed with black bars. The
    bar edge is a hard, perfectly straight boundary, so stabilisation smears
    picture across it and leaves a bright line in every diff -- an extremely
    elongated "object" that never moves and never goes away, which the
    tracker will happily lock onto for the whole clip. Find the padding once
    and keep everything inside it.
    """
    rows = np.where(gray.mean(axis=1) > level)[0]
    cols = np.where(gray.mean(axis=0) > level)[0]
    if len(rows) < 8 or len(cols) < 8:          # not padded, or a black frame
        return (0, 0, gray.shape[1], gray.shape[0])
    return (int(cols[0]), int(rows[0]), int(cols[-1]) + 1, int(rows[-1]) + 1)


# --------------------------------------------------------------------------
# Track
# --------------------------------------------------------------------------
class FramePatch:
    """A bounded recent-frame reference that follows camera motion.

    ``roi`` uses (x, y, width, height). Only that crop is retained; pixels
    outside its warped support never contribute to a residual. This lets a
    caller compare a landing against a recent prearrival image without storing
    and repeatedly warping several full-resolution frames.
    """

    def __init__(self, gray, roi):
        if gray.ndim != 2:
            raise ValueError("FramePatch requires a grayscale image")
        self.frame_shape = gray.shape
        h, w = self.frame_shape
        x, y, width, height = roi if roi is not None else (0, 0, w, h)
        x0 = min(w, max(0, int(np.floor(x))))
        y0 = min(h, max(0, int(np.floor(y))))
        x1 = min(w, max(x0, int(np.ceil(x + max(0, width)))))
        y1 = min(h, max(y0, int(np.ceil(y + max(0, height)))))
        self.origin = (x0, y0)
        self.image = gray[y0:y1, x0:x1].astype(np.float32, copy=True)
        self.valid = np.full(self.image.shape, 255, dtype=np.uint8)

    @property
    def bounds(self):
        """Current crop bounds as (x0, y0, x1, y1), within the image."""
        x, y = self.origin
        h, w = self.image.shape
        return (x, y, x + w, y + h)

    def apply_affine(self, matrix):
        """Warp only the crop and reject pixels without full source support."""
        if not self.image.size:
            return
        matrix = np.asarray(matrix, dtype=np.float64)
        if matrix.shape != (2, 3) or not np.isfinite(matrix).all():
            raise ValueError("camera transform must be a finite 2x3 matrix")
        x, y = self.origin
        h, w = self.image.shape
        corners = np.float64([
            [x, y], [x + w - 1, y],
            [x + w - 1, y + h - 1], [x, y + h - 1],
        ])
        projected = corners @ matrix[:, :2].T + matrix[:, 2]
        frame_h, frame_w = self.frame_shape
        lo = np.maximum(0, np.floor(projected.min(axis=0))).astype(int)
        hi = np.minimum([frame_w, frame_h],
                        np.ceil(projected.max(axis=0)) + 1).astype(int)
        if np.any(hi <= lo):
            self.origin = (0, 0)
            self.image = np.zeros((0, 0), dtype=np.float32)
            self.valid = np.zeros((0, 0), dtype=np.uint8)
            return

        local_matrix = matrix.copy()
        local_matrix[:, 2] += matrix[:, :2] @ np.float64([x, y]) - lo
        size = tuple(map(int, hi - lo))
        image = cv2.warpAffine(
            self.image, local_matrix, size, flags=cv2.INTER_LINEAR,
            borderMode=cv2.BORDER_CONSTANT, borderValue=0,
        )
        support = cv2.warpAffine(
            self.valid.astype(np.float32), local_matrix, size,
            flags=cv2.INTER_LINEAR,
            borderMode=cv2.BORDER_CONSTANT, borderValue=0,
        )
        # A linearly interpolated edge is valid only if every contributing
        # source pixel was valid. Otherwise zero padding would become a false
        # bright residual, then spread inward over successive camera warps.
        valid = np.where(support >= 254.99, 255, 0).astype(np.uint8)
        rows, cols = np.nonzero(valid)
        if not rows.size:
            self.origin = (0, 0)
            self.image = np.zeros((0, 0), dtype=np.float32)
            self.valid = np.zeros((0, 0), dtype=np.uint8)
            return
        # Trim invalid corners so repeated rotations cannot inflate the
        # stored rectangle independently of the actual reference support.
        x0, x1 = int(cols.min()), int(cols.max()) + 1
        y0, y1 = int(rows.min()), int(rows.max()) + 1
        self.origin = (int(lo[0]) + x0, int(lo[1]) + y0)
        self.image = image[y0:y1, x0:x1].copy()
        self.valid = valid[y0:y1, x0:x1].copy()

    def valid_mask(self):
        """Return a full-frame uint8 mask (255 where the reference is known)."""
        mask = np.zeros(self.frame_shape, dtype=np.uint8)
        x0, y0, x1, y1 = self.bounds
        mask[y0:y1, x0:x1] = self.valid
        return mask

    def residual(self, gray, tolerance=0):
        """Absolute current/reference difference, zero outside known support.

        With a ``tolerance`` of t pixels, a pixel counts as changed only by
        how far it lies outside the range of the reference within t pixels
        of it. A target face that an impact has bent or shaken by a few
        pixels then hardly differs from its old self, while an arrow that was
        not there before differs as much as ever.
        """
        if gray.shape != self.frame_shape:
            raise ValueError("reference and current frame dimensions must match")
        residual = np.zeros(self.frame_shape, dtype=np.uint8)
        if self.image.size:
            x0, y0, x1, y1 = self.bounds
            current = gray[y0:y1, x0:x1].astype(np.float32)
            if tolerance > 0:
                kernel = cv2.getStructuringElement(
                    cv2.MORPH_RECT, (2 * int(tolerance) + 1,) * 2
                )
                difference = np.maximum(np.maximum(
                    current - cv2.dilate(self.image, kernel),
                    cv2.erode(self.image, kernel) - current,
                ), 0.0)
            else:
                difference = cv2.absdiff(current, self.image)
            difference = cv2.convertScaleAbs(difference)
            difference[self.valid == 0] = 0
            residual[y0:y1, x0:x1] = difference
        return residual


class Observation:
    """Small, transformable snapshot of a candidate used during acquisition."""

    __slots__ = (
        "frame", "cx", "cy", "area", "box", "aspect", "angle", "length",
        "p1", "p2", "strength", "threshold", "motion_strength",
        "motion_fraction",
    )

    def __init__(self, frame, cand):
        self.frame = int(frame)
        for name in ("cx", "cy", "area", "box", "aspect", "angle", "length",
                     "p1", "p2", "strength", "threshold", "motion_strength",
                     "motion_fraction"):
            setattr(self, name, getattr(cand, name, 0.0))

    def transformed(self, matrix):
        clone = object.__new__(Observation)
        for name in self.__slots__:
            setattr(clone, name, getattr(self, name))
        x, y, w, h = self.box
        points = np.float32([
            [self.cx, self.cy], self.p1, self.p2,
            [x, y], [x + w, y], [x + w, y + h], [x, y + h],
        ]).reshape(-1, 1, 2)
        out = cv2.transform(points, matrix).reshape(-1, 2)
        clone.cx, clone.cy = map(float, out[0])
        clone.p1, clone.p2 = tuple(out[1]), tuple(out[2])
        x0, y0 = np.floor(out[3:7].min(axis=0)).astype(int)
        x1, y1 = np.ceil(out[3:7].max(axis=0)).astype(int)
        clone.box = (int(x0), int(y0), max(1, int(x1 - x0)),
                     max(1, int(y1 - y0)))
        axis = out[2] - out[1]
        clone.length = float(np.hypot(*axis))
        clone.angle = float(np.degrees(np.arctan2(axis[1], axis[0])))
        return clone


class Tracklet:
    """A short motion hypothesis which must earn a real tracker lock."""

    __slots__ = ("observations", "score")

    def __init__(self, observations, score=0.0):
        self.observations = observations
        self.score = float(score)

    @property
    def velocity(self):
        if len(self.observations) < 2:
            return (0.0, 0.0)
        a, b = self.observations[-2:]
        dt = max(1, b.frame - a.frame)
        return ((b.cx - a.cx) / dt, (b.cy - a.cy) / dt)

    def transformed(self, matrix):
        return Tracklet([o.transformed(matrix) for o in self.observations],
                        self.score)


class TrajectoryAcquirer:
    """
    Multi-frame acquisition beam.

    A global one-frame argmax inevitably locks onto camera shake or a moving
    person.  These hypotheses are confirmed only after their positions form a
    fast, directionally consistent path whose fitted streaks point along it.
    """

    def __init__(self, max_hypotheses=32):
        self.max_hypotheses = max_hypotheses
        self.hypotheses = []

    def clear(self):
        self.hypotheses.clear()

    def transform(self, matrix):
        self.hypotheses = [h.transformed(matrix) for h in self.hypotheses]

    @staticmethod
    def _still_occupied(observed, last, moved):
        """True when the previous observation's position is still lit up.

        An object cannot be in two places at once.  Any row of stationary
        blobs -- a wind-shaken guy rope broken into pieces by thresholding, a
        fence line, a row of stakes -- otherwise chains into a convincing
        "fast" path simply by choosing a different blob on each frame, and
        that is by far the most common way a static scene manufactures
        confident-looking flights.  A real arrow leaves its old position
        dark; what lingers there is a fading residual ghost, measurably
        weaker than the signal that was recorded at that spot a frame ago,
        while a static structure is still just as bright as before.
        """
        radius = max(8.0, 0.35 * moved)
        floor = 0.75 * max(last.strength, 1.0)
        return any(
            other.strength >= floor and
            np.hypot(other.cx - last.cx, other.cy - last.cy) <= radius
            for other in observed
        )

    @staticmethod
    def _transition(tracklet, cand, frame, min_speed, max_speed, diag,
                    observed=()):
        last = tracklet.observations[-1]
        dt = frame - last.frame
        if not 1 <= dt <= 2:
            return None
        dx, dy = cand.cx - last.cx, cand.cy - last.cy
        speed = float(np.hypot(dx, dy) / dt)
        if speed < min_speed or speed > min(max_speed, 0.8 * diag):
            return None
        if TrajectoryAcquirer._still_occupied(observed, last,
                                              float(np.hypot(dx, dy))):
            return None
        move_angle = float(np.degrees(np.arctan2(dy, dx)))
        current_axis_error = angle_difference(cand.angle, move_angle)
        previous_axis_error = angle_difference(last.angle, move_angle)
        # Both streaks should broadly agree with the displacement.  Taking
        # only the better of the two lets a perpendicular new blob inherit
        # credibility from the previous real arrow observation.
        if current_axis_error > 60.0 or previous_axis_error > 75.0:
            return None

        penalty = (current_axis_error + 0.5 * previous_axis_error) / 24.0
        if len(tracklet.observations) >= 2:
            vx, vy = tracklet.velocity
            old_speed = max(float(np.hypot(vx, vy)), 1e-6)
            direction_error = abs((move_angle - np.degrees(np.arctan2(vy, vx))
                                   + 180.0) % 360.0 - 180.0)
            if direction_error > 45.0 or not 0.30 <= speed / old_speed <= 3.0:
                return None
            pred_x, pred_y = last.cx + vx * dt, last.cy + vy * dt
            prediction_error = float(np.hypot(cand.cx - pred_x,
                                              cand.cy - pred_y))
            if prediction_error > max(12.0, old_speed * 0.9 * dt):
                return None
            penalty += direction_error / 15.0 + prediction_error / max(old_speed, 8.0)
        return penalty

    @staticmethod
    def _confirmed(tracklet, min_speed, min_observations=ACQUIRE_CONFIRM_FRAMES):
        obs = tracklet.observations
        if len(obs) < max(3, int(min_observations)):
            return False
        vx, vy = tracklet.velocity
        speed = float(np.hypot(vx, vy))
        move_angle = float(np.degrees(np.arctan2(vy, vx)))
        first, last = obs[0], obs[-1]
        elapsed = max(1, last.frame - first.frame)
        net_speed = np.hypot(last.cx - first.cx, last.cy - first.cy) / elapsed
        if net_speed < min_speed:
            return False
        points = np.float32([[o.cx, o.cy] for o in obs])
        centered = points - points.mean(axis=0)
        _, singular, _ = np.linalg.svd(centered, full_matrices=False)
        linearity = singular[1] / max(singular[0], 1e-6) if len(singular) > 1 else 0.0
        return linearity < 0.35 and tracklet.score / (len(obs) - 1) < 5.0

    def update(self, candidates, frame, min_speed, frame_shape,
               min_observations=ACQUIRE_CONFIRM_FRAMES):
        diag = float(np.hypot(*frame_shape[:2]))
        max_speed = 12.0 * min_speed
        # Large contours and long edges get plenty of raw score; cap aspect so
        # a letterbox/cut seam cannot crowd every real arrow out of the beam.
        high_signal = [
            c for c in candidates
            # A dark shaft against a dark backstop can be a coherent, strongly
            # elongated residual without ever reaching the old absolute
            # intensity floor of 32.  Geometry across three observations does
            # the real acquisition filtering, so keep those lower-contrast
            # candidates in the beam instead of discarding the arrow before
            # trajectory confirmation has a chance to evaluate it.
            if c.strength >= max(20.0,
                                 ACQUIRE_SIGNAL_RATIO * max(c.threshold, 1))
        ]
        ranked = sorted(
            high_signal,
            key=lambda c: c.strength * np.sqrt(max(c.area, 1.0)) *
                          min(c.aspect, 6.0),
            reverse=True,
        )[:20]

        extended = []
        for hypothesis in self.hypotheses:
            for cand in ranked:
                penalty = self._transition(hypothesis, cand, frame,
                                           min_speed, max_speed, diag,
                                           candidates)
                if penalty is None:
                    continue
                extended.append(Tracklet(
                    hypothesis.observations + [Observation(frame, cand)],
                    hypothesis.score + penalty,
                ))

        spawned = [Tracklet([Observation(frame, c)]) for c in ranked]
        survivors = extended + [
            h for h in self.hypotheses
            if frame - h.observations[-1].frame <= 1
        ] + spawned
        survivors.sort(key=lambda h: (-len(h.observations), h.score))

        # Collapse hypotheses ending at the same candidate.  Without this, a
        # busy frame can fill the whole beam with trivial variants of one blob.
        kept = []
        for hypothesis in survivors:
            end = hypothesis.observations[-1]
            duplicate = any(
                len(other.observations) == len(hypothesis.observations) and
                other.observations[-1].frame == end.frame and
                np.hypot(other.observations[-1].cx - end.cx,
                         other.observations[-1].cy - end.cy) < 3.0
                for other in kept
            )
            if not duplicate:
                kept.append(hypothesis)
            if len(kept) >= self.max_hypotheses:
                break
        self.hypotheses = kept

        confirmed = [h for h in extended
                     if self._confirmed(h, min_speed, min_observations)]
        if not confirmed:
            return None
        confirmed.sort(key=lambda h: (-len(h.observations), h.score))
        winner = confirmed[0]
        self.clear()
        return winner.observations


class Track:
    """
    Constant-velocity Kalman filter over the centroid.

    This is what turns per-frame blob detection into tracking. Its real job is
    to shrink the search area: instead of asking "which of 300 blobs in this
    frame is the arrow", we ask "which blob is near where the arrow should be".
    """

    def __init__(self, cx, cy, velocity=(0.0, 0.0), frame_idx=0,
                 allow_frame_holds=False, max_recoveries=1):
        self.kf = cv2.KalmanFilter(4, 2)
        self.kf.transitionMatrix = np.array(
            [[1, 0, 1, 0],
             [0, 1, 0, 1],
             [0, 0, 1, 0],
             [0, 0, 0, 1]], np.float32
        )
        self.kf.measurementMatrix = np.eye(2, 4, dtype=np.float32)
        self.kf.processNoiseCov = np.diag([0.5, 0.5, 2.0, 2.0]).astype(np.float32)
        self.kf.measurementNoiseCov = np.eye(2, dtype=np.float32) * 1.5
        self.kf.errorCovPost = np.eye(4, dtype=np.float32) * 4.0
        vx, vy = velocity
        self.kf.statePost = np.array([[cx], [cy], [vx], [vy]], np.float32)

        self.misses = 0
        self.history = [(cx, cy)]
        self.tip_history = [(cx, cy)]
        self.frame_history = [int(frame_idx)]
        self.last_box = None
        self.last_angle = None
        self.last_measurement = (float(cx), float(cy))
        self.last_frame = int(frame_idx)
        self.start_frame = int(frame_idx)
        self.peak_speed = float(np.hypot(vx, vy))
        self.stationary_hits = 0
        self.slow_hits = 0
        self.allow_frame_holds = bool(allow_frame_holds)
        self.recovery_count = 0
        self.max_recoveries = int(max_recoveries)
        self.last_was_recovery = False
        self.confirmed = False
        self.weak_acquisition = False
        self.impact_search = False
        self.impact_start_frame = None
        # Map the first missing frame (the reported impact frame) into the
        # current frame while persistence confirmation waits for more images.
        self.impact_camera_transform = None
        self.impact_residuals = deque(maxlen=8)
        self.impact_references = deque(maxlen=3)
        self.impact_structure = None
        # A freshly embedded arrow often swings through a large angle for a
        # fraction of a second. It is not pixel-persistent, but one endpoint
        # (the impact point) is. Keep those short line observations separate
        # from flight history so oscillation cannot pull the Kalman track away.
        self.impact_wobble_observations = deque(
            maxlen=12 * WOBBLE_LINES_PER_FRAME
        )
        self.wobble_confirmed = False
        # Landing points proposed by the persistence search, kept so that a
        # one-frame coincidence cannot pass for an embedded arrow.
        self.landing_hits = deque(maxlen=3)

    @classmethod
    def from_observations(cls, observations, allow_frame_holds=False,
                          max_recoveries=1):
        diffs = []
        for a, b in zip(observations, observations[1:]):
            dt = max(1, b.frame - a.frame)
            diffs.append(((b.cx - a.cx) / dt, (b.cy - a.cy) / dt))
        velocity = tuple(np.median(np.float32(diffs), axis=0)) if diffs else (0.0, 0.0)
        last = observations[-1]
        track = cls(
            last.cx, last.cy, velocity, last.frame,
            allow_frame_holds=allow_frame_holds,
            max_recoveries=max_recoveries,
        )
        track.history = [(float(o.cx), float(o.cy)) for o in observations]
        track.tip_history = [
            tuple(o.p1 if o.p1[0] * velocity[0] + o.p1[1] * velocity[1] >=
                          o.p2[0] * velocity[0] + o.p2[1] * velocity[1]
                          else o.p2)
            for o in observations
        ]
        track.frame_history = [o.frame for o in observations]
        track.start_frame = observations[0].frame
        track.last_frame = last.frame
        track.last_measurement = (float(last.cx), float(last.cy))
        track.last_box = last.box
        track.last_angle = last.angle
        track.confirmed = True
        # Preserve the stricter, proven acquisition standard as a confidence
        # flag. Lower-contrast tracks are allowed to form so the 4:36 arrow is
        # not discarded, but they need independent wobble confirmation before
        # they are reportable as shots.
        track.weak_acquisition = any(
            o.strength < max(32.0, 2.0 * max(o.threshold, 1))
            for o in observations
        )
        return track

    def predict(self):
        s = self.kf.predict()
        return float(s[0, 0]), float(s[1, 0])

    def correct(self, cand, frame_idx=None):
        if frame_idx is None:
            frame_idx = self.last_frame + 1
        dt = max(1, int(frame_idx) - self.last_frame)
        dx = (cand.cx - self.last_measurement[0]) / dt
        dy = (cand.cy - self.last_measurement[1]) / dt
        observed_speed = float(np.hypot(dx, dy))
        direction = (dx, dy) if observed_speed > 1.0 else self.velocity
        previous_peak = max(self.peak_speed, 1.0)
        stationary_limit = max(2.0, 0.12 * previous_peak)
        was_recovery = self.misses > 0
        if self.peak_speed > 4.0 and observed_speed <= stationary_limit:
            self.stationary_hits += 1
        else:
            self.stationary_hits = 0
        if observed_speed <= 0.30 * previous_peak:
            self.slow_hits += 1
        else:
            self.slow_hits = 0
        if was_recovery:
            self.recovery_count += 1
        self.last_was_recovery = was_recovery
        self.peak_speed = max(self.peak_speed, observed_speed)

        self.kf.correct(
            np.array([[cand.cx], [cand.cy]], np.float32)
        )
        self.misses = 0
        self.last_box = cand.box
        self.last_angle = cand.angle
        self.last_measurement = (float(cand.cx), float(cand.cy))
        self.last_frame = int(frame_idx)
        self.history.append((cand.cx, cand.cy))
        self.tip_history.append(tuple(map(float, cand.tip(direction))))
        self.frame_history.append(int(frame_idx))
        self.impact_search = False
        self.impact_start_frame = None
        self.impact_camera_transform = None
        self.impact_structure = None
        self.impact_wobble_observations.clear()
        self.wobble_confirmed = False
        self.landing_hits.clear()
        if len(self.history) > 120:
            self.history.pop(0)
            self.tip_history.pop(0)
            self.frame_history.pop(0)

    def coast(self):
        """
        Advance on the model alone, with nothing seen this frame.

        The predicted point is deliberately NOT added to `history`. History is
        what gets drawn as the flight path, and a coasted point is a guess
        extrapolated at a frozen velocity -- drawing it identically to a real
        detection paints a straight line the arrow never flew, which is
        exactly how a lost track ends up looking like a wrong track.
        """
        self.misses += 1

    @property
    def velocity(self):
        return float(self.kf.statePost[2, 0]), float(self.kf.statePost[3, 0])

    @property
    def measured_velocity(self):
        """Robust recent image velocity, unaffected by Kalman coasting."""
        if len(self.history) < 2:
            return self.velocity
        diffs = []
        start = max(1, len(self.history) - 5)
        for i in range(start, len(self.history)):
            dt = max(1, self.frame_history[i] - self.frame_history[i - 1])
            diffs.append(((self.history[i][0] - self.history[i - 1][0]) / dt,
                          (self.history[i][1] - self.history[i - 1][1]) / dt))
        return tuple(map(float, np.median(np.float32(diffs), axis=0)))

    def trajectory_prediction(self, frame_idx):
        """
        Predict from the measured flight path, not from the last blob alone.

        A Kalman filter is useful for smoothing, but after one bad correction
        it can be pulled onto foliage and then make that foliage look like the
        best match on the next frame.  A short robust polynomial fit preserves
        the arrow's ballistic trend and gives us an independent gate.  Past
        points have already been warped into the current camera coordinates.
        """
        target_frame = int(frame_idx)
        if len(self.history) < 3:
            dt = max(0, target_frame - self.last_frame)
            vx, vy = self.measured_velocity
            return ((self.last_measurement[0] + vx * dt,
                     self.last_measurement[1] + vy * dt),
                    (vx, vy), 0.0)

        count = min(12, len(self.history))
        frames = np.asarray(self.frame_history[-count:], dtype=np.float64)
        points = np.asarray(self.history[-count:], dtype=np.float64)
        origin_frame = frames[-1]
        times = frames - origin_frame
        degree = 2 if count >= 6 and frames[-1] - frames[0] >= 5 else 1
        weights = np.linspace(0.72, 1.0, count)
        keep = np.ones(count, dtype=bool)

        def fit(mask):
            return (
                np.polyfit(times[mask], points[mask, 0], degree,
                           w=weights[mask]),
                np.polyfit(times[mask], points[mask, 1], degree,
                           w=weights[mask]),
            )

        coeff_x, coeff_y = fit(keep)
        fitted = np.column_stack((np.polyval(coeff_x, times),
                                  np.polyval(coeff_y, times)))
        errors = np.linalg.norm(points - fitted, axis=1)
        if count >= 7:
            median = float(np.median(errors))
            mad = float(np.median(np.abs(errors - median)))
            cutoff = max(2.0, median + 3.5 * max(mad, 0.5))
            trimmed = errors <= cutoff
            if int(trimmed.sum()) >= degree + 3 and not trimmed.all():
                keep = trimmed
                coeff_x, coeff_y = fit(keep)
                fitted = np.column_stack((np.polyval(coeff_x, times[keep]),
                                          np.polyval(coeff_y, times[keep])))
                errors = np.linalg.norm(points[keep] - fitted, axis=1)

        t = float(target_frame - origin_frame)
        pred = (float(np.polyval(coeff_x, t)),
                float(np.polyval(coeff_y, t)))
        deriv_x = np.polyder(coeff_x)
        deriv_y = np.polyder(coeff_y)
        velocity = (float(np.polyval(deriv_x, t)),
                    float(np.polyval(deriv_y, t)))
        rms = float(np.sqrt(np.mean(errors * errors))) if len(errors) else 0.0
        # Perspective makes an approaching target shrink the image velocity
        # sharply. A quadratic fitted through that deceleration eventually
        # turns around and predicts the arrow flying backwards. Continue along
        # its last measured segment when the fit reverses; a reversed forecast
        # must never move the search box away from an otherwise valid arrow.
        last_dt = max(1, self.frame_history[-1] - self.frame_history[-2])
        recent = (points[-1] - points[-2]) / last_dt
        displacement = np.asarray(pred) - points[-1]
        if degree == 2 and (np.dot(velocity, recent) <= 0 or
                            np.dot(displacement, recent) < 0):
            velocity = tuple(map(float, recent))
            pred = tuple(map(float, points[-1] + max(0.0, t) * recent))
        return pred, velocity, rms

    def measurement_is_flight(self, cand, frame_idx, reason=None):
        """Reject nearby background blobs that do not continue the trajectory.

        ``reason`` is an optional single-element list that receives the name of
        the gate that rejected the candidate. Which gate said no is the whole
        diagnosis when a visible arrow is dropped mid-flight, and it cannot be
        recovered from the outside: the corridor is built from a fit over the
        track's own history.
        """
        def veto(name):
            if reason is not None:
                reason[:] = [name]
            return False
        dt = max(1, int(frame_idx) - self.last_frame)
        dx = (cand.cx - self.last_measurement[0]) / dt
        dy = (cand.cy - self.last_measurement[1]) / dt
        speed = float(np.hypot(dx, dy))
        expected, fitted_velocity, fit_rms = self.trajectory_prediction(frame_idx)
        vx, vy = fitted_velocity
        expected_speed = max(float(np.hypot(vx, vy)), 1.0)
        recent_speed = max(float(np.hypot(*self.measured_velocity)), 1.0)
        direction = np.float32([vx, vy]) / expected_speed
        error = np.float32([cand.cx - expected[0], cand.cy - expected[1]])
        along_error = abs(float(error @ direction))
        cross_error = abs(float(error[0] * direction[1] -
                                error[1] * direction[0]))
        # Centroids shift noticeably as a long motion-blurred shaft shortens;
        # make the cross-track allowance resolution/speed relative rather than
        # a fixed handful of pixels. Signal and area gates in the caller keep
        # this wider physical corridor from admitting isolated specks.
        base = max(2.0, 0.26 * max(self.peak_speed, expected_speed))
        along_limit = max(2.0 * base, 0.60 * expected_speed * dt,
                          2.8 * fit_rms + base)
        cross_limit = max(base, 0.24 * expected_speed * dt,
                          2.0 * fit_rms + 0.5 * base)
        # An arrow flying away from the camera decelerates in the image, and a
        # quadratic fitted through that deceleration keeps extrapolating it:
        # the forecast slows and bends harder than the arrow does. Simply
        # continuing the last measured velocity is an equally defensible
        # forecast, and the gap between the two is what the curvature model is
        # actually asserting. Rejecting a candidate that sits between them
        # says more about the fit than about the arrow, so the corridor is at
        # least as wide as the disagreement. Where the two models agree this
        # adds nothing, which is most of a flight.
        mvx, mvy = self.measured_velocity
        model_spread = float(np.hypot(
            expected[0] - (self.last_measurement[0] + mvx * dt),
            expected[1] - (self.last_measurement[1] + mvy * dt),
        ))
        along_limit += model_spread
        cross_limit += model_spread

        # Some phone exports duplicate/interpolate frames.  On those frames a
        # strongly moving arrow can have a nearly stationary centroid and an
        # unstable contour angle.  Admit at most two such holds near the fitted
        # path; Track.correct() counts them so a genuinely landed object still
        # transitions into impact search.
        slow_hold = (
            self.allow_frame_holds and self.slow_hits < 2 and
            speed <= 0.30 * max(self.peak_speed, expected_speed) and
            np.hypot(*error) <= max(1.25 * base,
                                    0.45 * expected_speed * dt + base) and
            getattr(cand, "motion_fraction", 0.0) >= 0.08
        )
        if slow_hold:
            # A duplicated/interpolated frame trails the ballistic prediction
            # mostly across its instantaneous tangent.  It has already passed
            # the tighter radial and pair-motion checks above, so use that
            # radial allowance for both corridor axes instead of rejecting the
            # real shaft on the ordinary cross-track bound.
            hold_limit = max(1.25 * base,
                             0.45 * expected_speed * dt + base)
            along_limit = max(along_limit, hold_limit)
            cross_limit = max(cross_limit, hold_limit)

        # A real arrow can slow sharply in the final few frames.  Permit that,
        # while requiring its displacement to remain inside the independently
        # fitted path corridor below.
        if speed < max(1.5, 0.07 * self.peak_speed) and not slow_hold:
            return veto("too_slow")
        if speed > 2.4 * max(recent_speed, expected_speed,
                             self.peak_speed * 0.5):
            return veto("too_fast")
        if speed > 0.0 and expected_speed > 1.0:
            direction_error = abs((
                np.degrees(np.arctan2(dy, dx)) -
                np.degrees(np.arctan2(vy, vx)) + 180.0
            ) % 360.0 - 180.0)
            if direction_error > 45.0 and not slow_hold:
                return veto("direction")
        if along_error > along_limit or cross_error > cross_limit:
            return veto("along_corridor" if along_error > along_limit
                        else "cross_corridor")

        if cand.aspect >= 1.35:
            direction_angle = float(np.degrees(np.arctan2(vy, vx)))
            if (angle_difference(cand.angle, direction_angle) > 82.0 and
                    not slow_hold):
                return veto("streak_angle")
        return True

    def begin_impact_search(self, frame_idx):
        if not self.impact_search:
            self.impact_search = True
            self.impact_start_frame = int(frame_idx)
            self.impact_camera_transform = np.eye(3, dtype=np.float64)
            self.impact_residuals.clear()
            self.impact_wobble_observations.clear()
            self.wobble_confirmed = False

    def add_impact_residual(self, residual):
        self.impact_residuals.append(residual.copy())

    def remember_impact_background(self, aligned_previous, params):
        """Retain a small prearrival view of the upcoming landing region."""
        x, y = self.last_measurement
        vx, vy = self.measured_velocity
        # Preserve enough prearrival context for the whole shaft after impact,
        # not only for its incoming centroid. A long arrow can pivot roughly
        # 90 degrees around the embedded tip; session05's shaft consequently
        # extends well outside the old one-search-radius crop even though its
        # pivot is exactly where the flight predicts.
        radius = max(2.0 * float(params["search_px"]),
                     4.0 * np.hypot(vx, vy))
        h, w = aligned_previous.shape[:2]
        x0, y0 = max(0, int(x - radius)), max(0, int(y - radius))
        x1, y1 = min(w, int(x + radius + 1)), min(h, int(y + radius + 1))
        if x1 > x0 and y1 > y0:
            self.impact_references.append(FramePatch(
                aligned_previous, (x0, y0, x1 - x0, y1 - y0)
            ))

    def impact_difference(self, gray, fallback, threshold, tolerance=0):
        if not self.impact_references:
            return fallback, threshold
        reference = self.impact_references[0]
        difference = reference.residual(gray, tolerance)
        # Absolute differencing alone also highlights an arrow that existed in
        # the reference and has since left. A landed shaft introduces edges in
        # the current image; a disappeared shaft over a flat current patch does
        # not. Retain changes next to current-frame structure and suppress the
        # latter before it can look like a new persistent landing.
        local_detail = cv2.morphologyEx(
            gray, cv2.MORPH_GRADIENT, np.ones((5, 5), np.uint8)
        )
        structured = cv2.dilate(
            (local_detail >= max(3, int(round(0.12 * threshold)))).astype(np.uint8),
            np.ones((3, 3), np.uint8),
        )
        self.impact_structure = structured
        local_threshold = adaptive_diff_threshold(
            difference, reference.bounds, threshold
        )
        return difference, local_threshold

    @staticmethod
    def _line_support(image, p1, p2, threshold, thickness=3):
        """Return thresholded support and robust strength along a segment."""
        sample = np.zeros(image.shape[:2], np.uint8)
        cv2.line(sample, tuple(np.int32(p1)), tuple(np.int32(p2)), 255,
                 max(1, int(thickness)))
        values = image[sample != 0]
        if not values.size:
            return 0.0, 0.0
        return (float(np.mean(values >= threshold)),
                float(np.percentile(values, 85)))

    def impact_window(self, params):
        """Where the wobble search looks: (expected pivot, radius, speed).

        None when the track has no measured motion to extrapolate.
        """
        if not self.tip_history:
            return None
        origin = np.float32(self.tip_history[-1])
        vx, vy = self.measured_velocity
        speed = float(np.hypot(vx, vy))
        if speed < 1.0:
            return None
        direction = np.float32([vx, vy]) / speed
        expected = origin + 0.35 * speed * direction
        radius = max(1.5 * float(params["search_px"]), 3.0 * speed)
        return expected, radius, speed

    def observe_impact_wobble(self, pair_diff, impact_diff, threshold, params,
                              frame_idx, debug=False, gray=None):
        """Confirm an embedded arrow from a stable pivot and swinging shaft.

        A hard impact can rotate the shaft 40--90 degrees, so its post-impact
        axis need not agree with the incoming trajectory. The mechanically
        meaningful invariant is instead the embedded endpoint: it remains in
        place while the free endpoint and shaft angle visibly oscillate.
        """
        if self.wobble_confirmed or not self.tip_history:
            return None
        if pair_diff.shape != impact_diff.shape:
            return None

        window = self.impact_window(params)
        if window is None:
            return None
        expected, radius, speed = window
        h, w = pair_diff.shape[:2]
        x0 = max(0, int(np.floor(expected[0] - radius)))
        y0 = max(0, int(np.floor(expected[1] - radius)))
        x1 = min(w, int(np.ceil(expected[0] + radius + 1)))
        y1 = min(h, int(np.ceil(expected[1] + radius + 1)))
        if x1 <= x0 or y1 <= y0:
            return None

        # Propose the complete shaft from the prearrival difference. Taking the
        # per-pixel minimum with pairwise motion before Hough detection breaks a
        # rotating shaft into its old and new halves, so neither half is long
        # enough to become a line. Pairwise support is still mandatory below;
        # it validates each proposal and rejects static background edges.
        local = impact_diff[y0:y1, x0:x1]
        line_threshold = max(8, int(round(0.62 * threshold)))
        binary = (local >= line_threshold).astype(np.uint8) * 255
        binary = cv2.morphologyEx(
            binary, cv2.MORPH_CLOSE, np.ones((3, 3), np.uint8)
        )
        # Near impact the shaft is no longer a long motion-blurred streak. It
        # can be only a quarter of the ordinary search radius after resampling,
        # especially when it turns almost perpendicular to the incoming path.
        # The stable-pivot checks below supply the precision; demanding a
        # 40-pixel Hough segment here made session05's clearly visible shaft
        # disappear between flight tracking and impact confirmation.
        min_length = max(16, int(round(0.24 * params["search_px"])))
        import os as _os
        if _os.environ.get("WOBBLE_DUMP") and str(frame_idx) in _os.environ["WOBBLE_DUMP"].split(","):
            _d = _os.environ.get("WOBBLE_DIR", "/tmp")
            cv2.imwrite(f"{_d}/wob_{frame_idx}_imp.png", np.clip(local.astype(np.float32) * 4, 0, 255).astype(np.uint8))
            cv2.imwrite(f"{_d}/wob_{frame_idx}_bin.png", binary)
            cv2.imwrite(f"{_d}/wob_{frame_idx}_pair.png", np.clip(pair_diff[y0:y1, x0:x1].astype(np.float32) * 4, 0, 255).astype(np.uint8))
            print(f"dumped window x0={x0} y0={y0}")
        lines = cv2.HoughLinesP(
            binary, 1, np.pi / 360.0,
            threshold=max(8, int(round(0.18 * min_length))),
            minLineLength=min_length,
            maxLineGap=max(6, int(round(0.14 * params["search_px"]))),
        )

        candidates = []
        if lines is not None:
            pivot_limit = max(0.70 * params["search_px"], 1.15 * speed)
            strength_limit = max(15.0, 1.10 * threshold)
            for lx1, ly1, lx2, ly2 in np.asarray(lines).reshape(-1, 4):
                p1 = np.float32([lx1 + x0, ly1 + y0])
                p2 = np.float32([lx2 + x0, ly2 + y0])
                length = float(np.linalg.norm(p2 - p1))
                if length < min_length:
                    continue
                pair_support, pair_strength = self._line_support(
                    pair_diff, p1, p2, line_threshold
                )
                impact_support, impact_strength = self._line_support(
                    impact_diff, p1, p2, line_threshold
                )
                if (min(pair_support, impact_support) < 0.38 or
                        min(pair_strength, impact_strength) < strength_limit):
                    continue
                # Either end may be the embedded one. The nearer end to the
                # extrapolated flight usually is, but an arrow seen nearly
                # end-on lands with its fletching closer to that point than
                # its tip (0908-3). Both are offered; the frames decide,
                # since only the embedded end stays put (_wobble_consensus).
                for pivot, free in ((p1, p2), (p2, p1)):
                    pivot_error = float(np.linalg.norm(pivot - expected))
                    if pivot_error > pivot_limit:
                        continue
                    # The pivot must be an end of the shaft. A backstop seam
                    # that shakes with the impact is as long and as straight,
                    # and lies just as close, but its segment stops only where
                    # the threshold happened to break it: the change carries
                    # straight on past that "pivot". Past an embedded tip
                    # there is only target face.
                    outward = (pivot - free) / max(length, 1e-6)
                    beyond, _ = self._line_support(
                        impact_diff, pivot + 4.0 * outward,
                        pivot + max(10.0, 0.25 * length) * outward,
                        line_threshold,
                    )
                    if beyond > 0.5:
                        continue
                    angle = float(np.degrees(np.arctan2(
                        free[1] - pivot[1], free[0] - pivot[0]
                    )))
                    score = (pivot_error - 0.08 * length
                             - 10.0 * min(pair_support, impact_support))
                    candidates.append((score, pivot, free, angle, length))

        # Keep a few distinct lines per frame rather than only the best. In
        # the first frames after an impact the best-scoring line is as often
        # a shaking backstop seam as the shaft; which of them is the arrow
        # only shows across frames, as the one that keeps coming back about
        # the same pivot (_wobble_consensus).
        kept = []
        for item in sorted(candidates, key=lambda x: x[0]):
            if any(np.linalg.norm(item[1] - other[1]) < 6.0 and
                   _direction_difference(item[3], other[3]) < 4.0
                   for other in kept):
                continue
            kept.append(item)
            if len(kept) >= WOBBLE_LINES_PER_FRAME:
                break

        if debug:
            summary = [
                (round(float(item[1][0])), round(float(item[1][1])),
                 round(float(item[3]), 1), round(float(item[4])),
                 round(float(item[0]), 1))
                for item in kept
            ]
            print(f"frame {frame_idx}: wobble expected="
                  f"({expected[0]:.1f},{expected[1]:.1f}) "
                  f"threshold={line_threshold} "
                  f"lines={0 if lines is None else len(lines)} "
                  f"candidates={summary}")

        if (self.impact_wobble_observations and
                int(frame_idx) - self.impact_wobble_observations[-1][0] > 3):
            self.impact_wobble_observations.clear()
        for _, pivot, free, angle, length in kept:
            self.impact_wobble_observations.append(
                (int(frame_idx), tuple(map(float, pivot)),
                 tuple(map(float, free)), angle, length)
            )

        observations = list(self.impact_wobble_observations)
        swing = _wobble_consensus(observations, params)
        if swing is None:
            return None
        frames, pivots, frees, angles, lengths, centre_angle = swing
        axis = np.float32([np.cos(np.radians(centre_angle)),
                           np.sin(np.radians(centre_angle))])
        free_spread = float(np.max(
            np.linalg.norm(frees[:, None, :] - frees[None, :, :], axis=2)
        ))
        offsets = [_signed_direction(angle, centre_angle) for angle in angles]
        angle_span = float(max(offsets) - min(offsets))
        median_length = float(np.median(lengths))
        if (# The visible shaft in session05 is about 0.8 of the search
                # radius after resampling, and 0908-3's arrow, seen nearly
                # end-on, about 0.4. A pivot that stays put through four
                # frames while the shaft swings is the impact evidence; the
                # length bar only keeps out specks.
                median_length < WOBBLE_MIN_LENGTH * params["search_px"] or
                free_spread < max(18.0, 0.12 * median_length) or
                angle_span < 4.0):
            return None
        self.wobble_confirmed = True
        if debug:
            print(f"frame {frame_idx}: wobble confirmed from "
                  f"{[(round(float(p[0])), round(float(p[1])), round(float(a)), round(float(l))) for p, a, l in zip(pivots, angles, lengths)]}")
        # Hough segments stop short of the tip whenever the shaft fades into
        # the target, and never run past it, so the frames that reach
        # furthest towards the tip measure it best. Take a robust quarter
        # from that end along the shaft, and the median across it.
        centre = np.median(pivots, axis=0)
        normal = np.float32([-axis[1], axis[0]])
        along = (pivots - centre) @ axis
        across = (pivots - centre) @ normal
        pivot = (centre + axis * float(np.percentile(along, 25)) +
                 normal * float(np.median(across)))
        if gray is not None:
            # The shaft as it lies in this frame, if this frame saw it.
            current = [i for i in range(len(frames))
                       if frames[i] == int(frame_idx)]
            direction = angles[current[0]] if current else centre_angle
            pivot = self._trace_tip(gray, pivot, direction, median_length,
                                    params)
        return tuple(map(float, pivot))

    def _trace_tip(self, gray, pivot, direction, length, params):
        """Follow the shaft past a pivot that Hough left short of the tip.

        Hough segments end wherever the difference image breaks up, and near
        the tip that is wherever the shaft passes over target face of its own
        shade: in 0908-4 the last 50 px of shaft cross a dark panel and every
        segment stopped at its edge. In the frame itself the shaft is still a
        thin line darker (or lighter) than both of its sides. Find that line
        beside the pivot -- the shaft may have swung a little since the
        frames that placed the pivot -- then walk along it away from the free
        end for as long as it keeps that contrast, and accept the walk only
        where the prearrival view showed no such line, so a seam or a crack
        in the target cannot lead it away.
        """
        theta = np.radians(direction)
        out = -np.float32([np.cos(theta), np.sin(theta)])   # towards the tip
        side = np.float32([-out[1], out[0]])
        width = max(3.0, 0.05 * float(params["search_px"]))
        h, w = gray.shape[:2]

        def contrast(image, points):
            """Mean of the two sides minus the line itself, per point."""
            def sample(at):
                at = np.float32(at).reshape(1, -1, 2)
                return cv2.remap(image, at[..., 0], at[..., 1],
                                 cv2.INTER_LINEAR,
                                 borderMode=cv2.BORDER_REPLICATE
                                 ).ravel().astype(np.float32)
            points = np.float32(points)
            return (0.5 * (sample(points + width * side) +
                           sample(points - width * side)) -
                    sample(points))

        # Where is the line, and which way does it contrast?
        reach = 0.8 * max(float(length), float(params["search_px"]))
        spread = max(4.0, 0.12 * float(params["search_px"]))
        offsets = np.arange(-spread, spread + 0.25, 0.5)
        steps = np.arange(0.0, 6.5, 1.0)
        grid = (pivot + steps[None, :, None] * out +
                offsets[:, None, None] * side).reshape(-1, 2)
        if not (0 <= grid[:, 0].min() and grid[:, 0].max() < w - 1 and
                0 <= grid[:, 1].min() and grid[:, 1].max() < h - 1):
            return pivot
        found = np.median(contrast(gray, grid).reshape(len(offsets), -1),
                          axis=1)
        strongest = int(np.argmax(np.abs(found)))
        polarity = 1.0 if found[strongest] >= 0 else -1.0
        level = abs(float(found[strongest]))
        if level < 8.0:
            return pivot
        lateral = float(offsets[strongest])

        walked, recent, gap = [], [level], 0
        for step in np.arange(1.0, reach, 1.0):
            trial_offsets = lateral + np.arange(-1.5, 1.75, 0.5)
            trial = pivot + out * step + trial_offsets[:, None] * side
            if not (0 <= trial[:, 0].min() and trial[:, 0].max() < w - 1 and
                    0 <= trial[:, 1].min() and trial[:, 1].max() < h - 1):
                break
            values = polarity * contrast(gray, trial)
            best = int(np.argmax(values))
            if values[best] >= max(6.0, 0.4 * float(np.median(recent[-10:]))):
                lateral = float(trial_offsets[best])
                walked.append(trial[best])
                recent.append(float(values[best]))
                gap = 0
            else:
                gap += 1
                if gap > 3:
                    break
        if not walked:
            return pivot
        reference = self.impact_references[0] if self.impact_references else None
        if reference is None or not reference.image.size:
            return walked[-1]
        # The walk ends where the line was already there before the arrow
        # came: past 0908-3's tip it ran on along the foot of the backstop.
        x0, y0, _, _ = reference.bounds
        ih, iw = reference.image.shape
        path = np.float32(walked)
        local = path - np.float32([x0, y0])
        inside = ((local[:, 0] >= width) & (local[:, 0] < iw - 1 - width) &
                  (local[:, 1] >= width) & (local[:, 1] < ih - 1 - width))
        if not inside.all():
            return pivot
        before = polarity * contrast(reference.image, local)
        now = polarity * contrast(gray, path)
        old = before >= 0.5 * now
        import os as _os
        if _os.environ.get("TRACE_DEBUG"):
            print("trace from", np.round(pivot, 1), "dir", round(float(direction), 1), "level", round(level, 1), "lat0", lateral)
            for _i in range(0, len(path), 3):
                print("   ", np.round(path[_i], 1), "now", round(float(now[_i]), 1), "before", round(float(before[_i]), 1))
        end, run = 0, 0
        for i, was_there in enumerate(old):
            run = run + 1 if was_there else 0
            if run >= 3:
                break
            if not was_there:
                end = i + 1
        return walked[end - 1] if end else pivot

    def stable_landing(self, point, frame_idx, params):
        """Hold a proposed landing until the same point is found again.

        The persistence search runs on every frame of a second-long impact
        window, so it gets dozens of attempts to find something in the
        forward corridor; backstop texture, foliage and the shadow of the
        arrow that is already there will eventually supply one of them.  An
        arrow genuinely embedded in the target is different in kind: it is
        found again, within a few pixels, frame after frame.
        """
        if point is None:
            return None
        if (self.landing_hits and
                int(frame_idx) - self.landing_hits[-1][0] > 4):
            self.landing_hits.clear()
        self.landing_hits.append(
            (int(frame_idx), float(point[0]), float(point[1]))
        )
        if len(self.landing_hits) < self.landing_hits.maxlen:
            return None
        points = np.float32([[x, y] for _, x, y in self.landing_hits])
        centre = np.median(points, axis=0)
        spread = float(np.max(np.linalg.norm(points - centre, axis=1)))
        if spread > max(6.0, 0.10 * float(params["search_px"])):
            return None
        return tuple(map(float, centre))

    def persistent_impact(self, threshold, params, frame_shape):
        """Find a stable new shaft/change in a forward trajectory corridor."""
        if len(self.impact_residuals) < 5 or not self.tip_history:
            return None
        persistent = np.median(
            np.stack(tuple(self.impact_residuals), axis=0), axis=0
        ).astype(np.uint8)
        detect = dict(params)
        detect["thresh"] = max(8, int(round(0.62 * threshold)))
        detect["min_area"] = max(2, int(params["min_area"] * 0.08))
        detect["max_area"] = max(params["max_area"], int(params["max_area"] * 2))
        detect["min_aspect"] = 10
        detect["max_aspect"] = max(200, params["max_aspect"])

        origin = np.float32(self.tip_history[-1])
        vx, vy = self.measured_velocity
        speed = float(np.hypot(vx, vy))
        if speed < 1.0:
            return None
        direction = np.float32([vx, vy]) / speed
        # A landing must be close to the one-frame continuation of the last
        # measured tip.  A very long corridor makes unrelated persistent
        # foliage/backstop texture look plausible and moves the reported point
        # well beyond the last visible arrow.
        forward = max(0.65 * params["search_px"], speed * 2.0)
        width = max(6.0, 0.22 * params["search_px"])

        # The shaft body can remain behind the last measured leading tip.
        # Gate the landing endpoint, rather than insisting its centroid has
        # already crossed that tip.
        back = max(width, float(max(self.last_box[2:]))
                   if self.last_box is not None else width)
        start = origin - direction * back
        end = origin + direction * forward
        corridor = np.zeros(frame_shape[:2], np.uint8)
        cv2.line(corridor, tuple(np.int32(start)), tuple(np.int32(end)),
                 255, max(3, int(round(2.0 * width))))
        persistent = cv2.bitwise_and(persistent, corridor)
        candidates, _ = find_candidates(persistent, detect)
        if not candidates:
            return None

        direction_angle = float(np.degrees(np.arctan2(vy, vx)))
        expected = origin + direction * (0.35 * speed)
        scored = []
        for cand in candidates:
            tip = np.float32(cand.tip((vx, vy)))
            delta = tip - origin
            along = float(delta @ direction)
            perpendicular = abs(float(delta[0] * direction[1] -
                                      delta[1] * direction[0]))
            if not -0.5 * width <= along <= forward or perpendicular > width:
                continue
            axis_error = angle_difference(cand.angle, direction_angle)
            # Call an impact "persistent" only when the median residual still
            # contains a shaft-like object aligned with the incoming flight.
            # Round target texture is common and must not override the last
            # measured arrow point with false confidence.
            compact = cand.aspect < 1.6
            if compact:
                # End-on arrows can become compact. Only a recent prearrival
                # reference and a strong, local, persistent change may confirm
                # that shape; the old scene background is insufficient.
                if (not self.impact_references or
                        cand.strength < max(20.0, 1.8 * detect["thresh"]) or
                        np.linalg.norm(delta) > max(width, speed)):
                    continue
                tip = np.float32([cand.cx, cand.cy])
            elif axis_error > 35.0:
                continue
            bx, by, bw, bh = cand.box
            support = persistent[by:by + bh, bx:bx + bw] > detect["thresh"]
            # Require the change to remain in the latest frames as well as
            # the median; a short pause followed by motion is not a landing.
            if not support.any() or any(
                    np.mean(frame[by:by + bh, bx:bx + bw][support] >
                            detect["thresh"]) < 0.6
                    for frame in list(self.impact_residuals)[-2:]):
                continue
            if self.impact_structure is not None:
                current_structure = self.impact_structure[
                    by:by + bh, bx:bx + bw
                ][support]
                if (not current_structure.size or
                        np.mean(current_structure != 0) < 0.20):
                    continue
            if not compact:
                # Per-pixel overlap can make a slowly translating shaft look
                # persistent. Measure its forward endpoint in each residual;
                # a true landing is stable, while a still-flying shaft keeps
                # advancing even when most of its body overlaps frame-to-frame.
                margin = max(3, int(round(0.08 * params["search_px"])))
                rx0, ry0 = max(0, bx - margin), max(0, by - margin)
                rx1 = min(frame_shape[1], bx + bw + margin)
                ry1 = min(frame_shape[0], by + bh + margin)
                endpoints = []
                for frame in self.impact_residuals:
                    ys, xs = np.nonzero(
                        frame[ry0:ry1, rx0:rx1] > detect["thresh"]
                    )
                    if len(xs) < 3:
                        continue
                    points = np.column_stack((xs + rx0, ys + ry0)).astype(
                        np.float32
                    )
                    endpoints.append(float(np.percentile(points @ direction,
                                                         95)))
                if (len(endpoints) >= 4 and
                        max(endpoints) - min(endpoints) >
                        max(3.0, 0.04 * params["search_px"])):
                    continue
            expected_error = float(np.linalg.norm(tip - expected))
            if expected_error > max(0.45 * params["search_px"], 1.8 * speed):
                continue
            score = (expected_error + perpendicular + 0.45 * axis_error
                     - 0.10 * cand.strength)
            scored.append((score, tip))
        if not scored:
            return None
        tip = min(scored, key=lambda item: item[0])[1]
        return tuple(map(float, tip))

    def apply_affine(self, matrix):
        """Keep state/history attached to the world while the camera moves."""
        if self.impact_search and self.impact_camera_transform is not None:
            camera_transform = np.eye(3, dtype=np.float64)
            camera_transform[:2] = matrix
            self.impact_camera_transform = (
                camera_transform @ self.impact_camera_transform
            )
        linear = matrix[:, :2].astype(np.float32)
        translation = matrix[:, 2].astype(np.float32)
        for attr in ("statePost", "statePre"):
            state = getattr(self.kf, attr)
            if state is None or state.shape != (4, 1):
                continue
            state[:2, 0] = linear @ state[:2, 0] + translation
            state[2:, 0] = linear @ state[2:, 0]

        def warp_points(points):
            if not points:
                return []
            arr = np.float32(points).reshape(-1, 1, 2)
            return [tuple(map(float, p)) for p in
                    cv2.transform(arr, matrix).reshape(-1, 2)]

        self.history = warp_points(self.history)
        self.tip_history = warp_points(self.tip_history)
        self.last_measurement = self.history[-1]
        if self.impact_wobble_observations:
            transformed = deque(maxlen=self.impact_wobble_observations.maxlen)
            for frame, pivot, free, _, _ in self.impact_wobble_observations:
                points = cv2.transform(
                    np.float32([pivot, free]).reshape(-1, 1, 2), matrix
                ).reshape(-1, 2)
                axis = points[1] - points[0]
                transformed.append((
                    frame, tuple(map(float, points[0])),
                    tuple(map(float, points[1])),
                    float(np.degrees(np.arctan2(axis[1], axis[0]))),
                    float(np.linalg.norm(axis)),
                ))
            self.impact_wobble_observations = transformed
        if self.landing_hits:
            hit_points = cv2.transform(
                np.float32([[x, y] for _, x, y in self.landing_hits]
                           ).reshape(-1, 1, 2), matrix
            ).reshape(-1, 2)
            self.landing_hits = deque(
                ((frame, float(p[0]), float(p[1]))
                 for (frame, _, _), p in zip(self.landing_hits, hit_points)),
                maxlen=self.landing_hits.maxlen,
            )
        for reference in self.impact_references:
            reference.apply_affine(matrix)
        if self.impact_residuals:
            self.impact_residuals = deque(
                (cv2.warpAffine(mask, matrix, (mask.shape[1], mask.shape[0]),
                                flags=cv2.INTER_LINEAR,
                                borderMode=cv2.BORDER_CONSTANT)
                 for mask in self.impact_residuals),
                maxlen=self.impact_residuals.maxlen,
            )
        if self.impact_structure is not None:
            self.impact_structure = cv2.warpAffine(
                self.impact_structure, matrix,
                (self.impact_structure.shape[1], self.impact_structure.shape[0]),
                flags=cv2.INTER_NEAREST, borderMode=cv2.BORDER_CONSTANT,
            )
        if self.last_box is not None:
            x, y, w, h = self.last_box
            corners = np.float32([
                [x, y], [x + w, y], [x + w, y + h], [x, y + h],
            ]).reshape(-1, 1, 2)
            corners = cv2.transform(corners, matrix).reshape(-1, 2)
            lo = np.floor(corners.min(axis=0)).astype(int)
            hi = np.ceil(corners.max(axis=0)).astype(int)
            self.last_box = (int(lo[0]), int(lo[1]), max(1, int(hi[0] - lo[0])),
                             max(1, int(hi[1] - lo[1])))


class ShotResult:
    """A completed trajectory and a persistent or explicitly estimated impact."""

    __slots__ = (
        "shot_id", "start_frame", "last_visible_frame", "impact_frame",
        "confirmed_frame", "end_frame", "history", "landing",
        "report_landing", "confidence", "scene",
        "path_px", "path_frames", "peak_speed", "acquisition",
        "weak_acquisition", "found_by",
    )

    def __init__(self, shot_id, track, end_frame, frame_shape, persistent, scene,
                 landing=None, found_by="flight"):
        self.shot_id = int(shot_id)
        # "flight" when the main tracker locked the flight; "landing" when
        # LandingWatch found the arrow by where it landed.
        self.found_by = str(found_by)
        self.start_frame = int(track.start_frame)
        self.last_visible_frame = int(track.last_frame)
        self.impact_frame = min(int(end_frame), self.last_visible_frame + 1)
        self.confirmed_frame = int(end_frame)
        # Kept as an alias for older callers; it now means the estimated
        # impact frame instead of the later persistence timeout.
        self.end_frame = self.impact_frame
        self.history = list(track.history)
        # The measured path, in the coordinate system of the impact frame:
        # the live track is warped forward by apply_affine as the camera
        # moves, so this is where those measurements land in the frame the
        # landing is reported against. ``history`` keeps being warped after
        # this point, as later scenes move the completed mark around; these
        # two stop here, which is what lets a report be audited afterwards.
        self.path_px = [(round(float(x), 1), round(float(y), 1))
                        for x, y in track.history]
        self.path_frames = [int(f) for f in track.frame_history]
        self.peak_speed = float(track.peak_speed)
        self.acquisition = dict(getattr(track, "acquisition", None) or {})
        self.weak_acquisition = bool(track.weak_acquisition)
        h, w = frame_shape[:2]
        if landing is not None:
            landing = np.float32(landing)
            self.confidence = "persistent"
        elif persistent and track.stationary_hits:
            count = min(track.stationary_hits + 1, len(track.tip_history))
            landing = np.median(np.float32(track.tip_history[-count:]), axis=0)
            self.confidence = "persistent"
        else:
            tip = np.float32(track.tip_history[-1])
            vx, vy = track.measured_velocity
            lead = 0.0 if track.last_was_recovery else 0.5
            landing = tip + lead * np.float32([vx, vy])
            self.confidence = "estimated"
        self.landing = (
            float(np.clip(landing[0], 0, w - 1)),
            float(np.clip(landing[1], 0, h - 1)),
        )
        # Confirmation can happen several camera movements after impact.
        # Drawing uses the current frame; exported coordinates must refer to
        # the same image frame as impact_frame, including that waiting period.
        report_landing = np.asarray(landing, dtype=np.float64)
        if (track.impact_search and
                track.impact_start_frame == self.impact_frame and
                track.impact_camera_transform is not None):
            report_landing = (
                np.linalg.inv(track.impact_camera_transform) @
                np.append(report_landing, 1.0)
            )[:2]
        self.report_landing = (
            float(np.clip(report_landing[0], 0, w - 1)),
            float(np.clip(report_landing[1], 0, h - 1)),
        )
        self.scene = int(scene)

    def apply_affine(self, matrix):
        points = np.float32(self.history + [self.landing]).reshape(-1, 1, 2)
        points = cv2.transform(points, matrix).reshape(-1, 2)
        self.history = [tuple(map(float, p)) for p in points[:-1]]
        self.landing = tuple(map(float, points[-1]))

    def as_dict(self, frame_shape, fps, scale=1.0):
        h, w = frame_shape[:2]
        source = [self.report_landing[0] / scale,
                  self.report_landing[1] / scale]

        def seconds(frame):
            return round(max(0, frame - 1) / fps, 4)

        return {
            "shot": self.shot_id,
            "start_frame": self.start_frame,
            "end_frame": self.end_frame,
            "last_visible_frame": self.last_visible_frame,
            "impact_frame": self.impact_frame,
            "confirmed_frame": self.confirmed_frame,
            "start_seconds": seconds(self.start_frame),
            "end_seconds": seconds(self.end_frame),
            "last_visible_seconds": seconds(self.last_visible_frame),
            "impact_seconds": seconds(self.impact_frame),
            "confirmed_seconds": seconds(self.confirmed_frame),
            "landing_px": [round(source[0], 2), round(source[1], 2)],
            "landing_source_px": [round(source[0], 2), round(source[1], 2)],
            "landing_working_px": [round(self.report_landing[0], 2),
                                    round(self.report_landing[1], 2)],
            "landing_normalized": [round(self.report_landing[0] / w, 6),
                                   round(self.report_landing[1] / h, 6)],
            "confidence": self.confidence,
            "found_by": self.found_by,
            "weak_acquisition": self.weak_acquisition,
            "visible_points": len(self.history),
            "peak_speed_px_per_frame": round(self.peak_speed, 2),
            "acquisition": {
                k: (round(v, 5) if isinstance(v, float) else v)
                for k, v in self.acquisition.items()
            },
            "path_frames": self.path_frames,
            "path_px": [[round(x / scale, 1), round(y / scale, 1)]
                        for x, y in self.path_px],
            "scene": self.scene,
        }


class LandingWatch:
    """
    Find arrows by where they land, alongside the flight acquirer.

    The acquirer locks a flight only once three blobs of ordinary size line
    up. An arrow passing close to the camera smears into a far larger streak
    (0908-4's measure 2,000-9,000 px^2 at 1080p against a limit of 1,500),
    and a clip with repeated frames shows a whole flight in three or four
    images. Such an arrow is still unmistakable once it lands: a shaft appears
    where the path was heading and swings about its embedded tip for half a
    second or more.

    The watch runs a second acquisition beam that also admits large streaks.
    When one of its chains stops, it searches ahead of the chain for a landing,
    with the same wobble and persistence tests a locked track uses. A chain
    becomes a shot only when that landing is confirmed, and the watch never
    starts, stops or steers the main tracker, so it can add a shot that the
    flight acquirer missed but cannot take one away.
    """

    def __init__(self, params, min_speed, impact_wait, allow_frame_holds,
                 max_recoveries, verbose=False):
        self.verbose = bool(verbose)
        self.params = params
        self.min_speed = float(min_speed)
        self.impact_wait = int(impact_wait)
        self.allow_frame_holds = bool(allow_frame_holds)
        self.max_recoveries = int(max_recoveries)
        self.acquirer = TrajectoryAcquirer()
        # Tracks in impact search, each started from a chain that stopped.
        self.searches = []
        # Recent processed frames, (frame, gray, transform into the current
        # frame), so a search can compare against the view before arrival.
        self.history = deque(maxlen=LANDING_WATCH_HISTORY)

    def clear(self):
        """Forget everything: a cut or a seek."""
        self.acquirer.clear()
        self.searches.clear()
        self.history.clear()

    def transform(self, matrix):
        self.acquirer.transform(matrix)
        for search in self.searches:
            search.apply_affine(matrix)
        step = np.eye(3, dtype=np.float64)
        step[:2] = matrix
        self.history = deque(
            ((frame, gray, step @ to_current)
             for frame, gray, to_current in self.history),
            maxlen=self.history.maxlen,
        )

    def remember(self, frame_idx, gray):
        self.history.append((int(frame_idx), gray, np.eye(3, dtype=np.float64)))

    def observe(self, candidates, frame_idx, frame_shape, blocked=None):
        """Extend the wide beam on an idle frame; search where chains stopped.

        ``blocked(points, first_frame)`` may veto a chain, as main() does for
        chains that begin in the shaking left by a landing.
        """
        before = list(self.acquirer.hypotheses)
        # The wide beam only proposes; it never confirms a flight itself.
        self.acquirer.update(candidates, frame_idx, self.min_speed,
                             frame_shape, min_observations=1 << 30)
        alive = {id(h) for h in self.acquirer.hypotheses}
        extended = {id(h.observations[-2]) for h in self.acquirer.hypotheses
                    if len(h.observations) >= 2 and
                    h.observations[-1].frame == int(frame_idx)}
        stopped = [
            h.observations for h in before
            if len(h.observations) >= LANDING_WATCH_MIN_OBSERVATIONS and
            id(h) not in alive and id(h.observations[-1]) not in extended
        ]
        # Several chains can stop at once on the same last blob: keep the
        # longest, which is what remains of the others too.
        stopped.sort(key=len, reverse=True)
        started = []
        for observations in stopped:
            last = observations[-1]
            if any(np.hypot(last.cx - other.cx, last.cy - other.cy) < 3.0
                   for other in started):
                continue
            points = [(o.cx, o.cy) for o in observations]
            if blocked is not None and blocked(points, observations[0].frame):
                continue
            if self._start(observations, frame_idx):
                started.append(last)

    def owns(self, points):
        """True when any point lies in the window of a running search.

        A landing shakes everything near it -- the target face, the panel
        seams, arrows already there -- and the wide beam readily strings
        that shaking into chains of its own. A second search there would
        only compete with the first for the same wobble.
        """
        for search in self.searches:
            window = search.impact_window(self.params)
            if window is None:
                continue
            expected, radius, _ = window
            if any(np.hypot(x - expected[0], y - expected[1]) <= radius
                   for x, y in points):
                return True
        return False

    def _start(self, observations, frame_idx):
        if self.owns([(o.cx, o.cy) for o in observations]):
            return False
        search = Track.from_observations(
            observations, allow_frame_holds=self.allow_frame_holds,
            max_recoveries=self.max_recoveries,
        )
        reference = self._reference(observations, search)
        if reference is None:
            return False
        search.impact_references.append(reference)
        search.begin_impact_search(frame_idx)
        if self.verbose:
            print(f"frame {frame_idx}: landing search from "
                  f"{[(o.frame, round(o.cx), round(o.cy), round(o.area)) for o in observations]}")
        if len(self.searches) >= LANDING_WATCH_MAX_SEARCHES:
            # Give up the search with the least wobble seen so far, the
            # oldest among equals.
            self.searches.remove(min(
                self.searches,
                key=lambda other: len(other.impact_wobble_observations),
            ))
        self.searches.append(search)
        return True

    def _reference(self, observations, search):
        """The landing region as it looked before the arrow came near it."""
        # Two flight frames back the arrow was at least two of its own
        # steps from where it lands; the frame of the last observation still
        # shows it in the region, and its outline would read as a change.
        wanted = observations[max(0, len(observations) - 3)].frame
        older = [item for item in self.history if item[0] <= wanted]
        if not older:
            return None
        _, gray, to_current = older[-1]
        x, y = search.last_measurement
        vx, vy = search.measured_velocity
        radius = max(2.0 * float(self.params["search_px"]),
                     4.0 * float(np.hypot(vx, vy)))
        corners = np.float64([[x - radius, y - radius, 1.0],
                              [x + radius, y - radius, 1.0],
                              [x + radius, y + radius, 1.0],
                              [x - radius, y + radius, 1.0]])
        back = (np.linalg.inv(to_current) @ corners.T).T[:, :2]
        lo, hi = back.min(axis=0), back.max(axis=0)
        reference = FramePatch(gray, (lo[0], lo[1], hi[0] - lo[0], hi[1] - lo[1]))
        reference.apply_affine(to_current[:2])
        return reference if reference.image.size else None

    def step(self, frame_idx, gray, residual, pair_diff, adaptive, disturbed):
        """Advance every landing search by one frame; return confirmed ones.

        Each confirmation is (track, landing point).
        """
        found = []
        for search in list(self.searches):
            search.coast()
            impact_diff, impact_threshold = search.impact_difference(
                gray, residual, adaptive, impact_tolerance(self.params)
            )
            landing = None
            if not disturbed:
                search.add_impact_residual(impact_diff)
                landing = search.observe_impact_wobble(
                    pair_diff, impact_diff, impact_threshold, self.params,
                    frame_idx, debug=self.verbose, gray=gray,
                )
                if landing is None and search.misses >= 5:
                    landing = search.stable_landing(
                        search.persistent_impact(impact_threshold, self.params,
                                                 gray.shape),
                        frame_idx, self.params,
                    )
            if landing is not None:
                self.searches.remove(search)
                found.append((search, landing))
            elif frame_idx - search.last_frame >= self.impact_wait:
                self.searches.remove(search)
        return found


def impact_tolerance(params):
    """How far, in pixels, an impact may shake the target face.

    An arrow hitting a backstop panel bends and shakes it. In 0908-4 the
    panel's texture moved by a few pixels across a band a third of the
    search window wide, and differed from its prearrival view almost as
    strongly as the arrow did. See FramePatch.residual.
    """
    import os as _os
    if "TOL" in _os.environ:
        return int(_os.environ["TOL"])
    return max(2, int(round(IMPACT_SHIFT_TOLERANCE * params["search_px"])))


def already_reported(completed, track, landing, scene, fps, params):
    """True when a reported shot already stands for this arrow."""
    impact = track.last_frame + 1
    for shot in completed:
        if shot.scene != scene:
            continue
        if abs(shot.impact_frame - impact) > max(2, round(1.0 * fps)):
            continue
        if np.hypot(shot.landing[0] - landing[0], shot.landing[1] - landing[1]) \
                <= 2.0 * float(params["search_px"]):
            return True
    return False


def rank_candidates(candidates, track, params, pred):
    """Return plausible blobs in best-to-worst trajectory order."""
    if not candidates:
        return []

    if track is None or pred is None:
        return sorted(
            candidates,
            key=lambda cand: cand.strength * np.sqrt(max(cand.area, 1.0)) *
                             min(cand.aspect, 6.0),
            reverse=True,
        )

    px, py = pred
    _, fitted_velocity, _ = track.trajectory_prediction(track.last_frame + 1)
    vx, vy = fitted_velocity
    speed = float(np.hypot(vx, vy))
    direction = float(np.degrees(np.arctan2(vy, vx))) if speed > 1.0 else None
    gate = max(0.48 * float(params["search_px"]), 0.75 * speed + 6.0)
    gate *= 1.0 + 0.35 * track.misses
    scored = []
    for cand in candidates:
        distance = float(np.hypot(cand.cx - px, cand.cy - py))
        # Distance orders candidates; it must not discard a measurement before
        # the time-aware trajectory check in candidate_continues_flight().
        # A decelerating arrow (especially with repeated source frames) can
        # trail the extrapolation while still lying on the measured flight.
        # The search ROI and trajectory corridor provide the spatial gates.
        size_penalty = 0.0
        if track.last_box is not None:
            previous_area = max(track.last_box[2] * track.last_box[3], 1)
            current_area = max(cand.box[2] * cand.box[3], 1)
            size_penalty = (abs(np.log(current_area / previous_area)) *
                            min(14.0, gate * 0.16))
        angle_penalty = 0.0
        if direction is not None and cand.aspect >= 1.35:
            axis_error = angle_difference(cand.angle, direction)
            if axis_error > 82.0 and track.stationary_hits == 0:
                continue
            angle_penalty = axis_error * 0.18
        strength_bonus = min(cand.strength, 255.0) * 0.015
        scored.append((distance + size_penalty + angle_penalty - strength_bonus,
                       cand))
    scored.sort(key=lambda item: item[0])
    return [cand for _, cand in scored]


def _flight_verdict(track, candidate, frame_idx):
    """True, or the name of the gate that rejected the candidate."""
    reason = []
    if candidate_continues_flight(track, candidate, frame_idx, reason):
        return True
    return reason[0] if reason else False


def pick_best(candidates, track, params, pred):
    """Backward-compatible single best-candidate helper."""
    ranked = rank_candidates(candidates, track, params, pred)
    return ranked[0] if ranked else None


def candidate_continues_flight(track, candidate, frame_idx, reason=None):
    """Apply signal, dropout and physical gates for a locked track.

    ``reason`` is an optional single-element list naming the gate that said
    no, for --verbose. See Track.measurement_is_flight.
    """
    def veto(name):
        if reason is not None:
            reason[:] = [name]
        return False

    if track.misses > 3:
        return veto("dropout_budget")
    if track.misses >= 2 and (
            getattr(candidate, "motion_strength", 0.0) <
            max(26.0, 1.8 * candidate.threshold) or
            getattr(candidate, "motion_fraction", 0.0) < 0.15):
        return veto("stale_motion")
    if track.misses and track.recovery_count >= track.max_recoveries:
        # Repeated compression dropouts are common as the arrow gets smaller.
        # A lifetime recovery quota discarded even a clearly visible arrow.
        # Beyond the ordinary budget require fresh motion and a tighter fit,
        # so a bright static residual cannot repeatedly hijack the trajectory.
        expected, velocity, rms = track.trajectory_prediction(frame_idx)
        error = float(np.hypot(candidate.cx - expected[0],
                               candidate.cy - expected[1]))
        fresh_motion = (
            getattr(candidate, "motion_fraction", 0.0) >= 0.15 and
            getattr(candidate, "motion_strength", 0.0) >=
            max(20.0, 1.10 * candidate.threshold)
        )
        if not fresh_motion or error > max(4.0, 0.55 * np.hypot(*velocity)
                                          + 2.0 * rms):
            return veto("recovery_quota")
    ratio = 1.50 if track.misses else 1.38
    signal_floor = max(
        candidate.threshold + (8.0 if track.misses else 3.0),
        ratio * max(candidate.threshold, 1),
    )
    pairwise_motion = (
        getattr(candidate, "motion_fraction", 0.0) >= 0.08 and
        getattr(candidate, "motion_strength", 0.0) >= max(
            14.0, 0.90 * max(candidate.threshold, 1)
        )
    )
    # A bright frozen-background edge is not fresh movement. Without this
    # stronger signal requirement a succession of target markings can look
    # like a plausible continuation after the real arrow has disappeared.
    static_signal = candidate.strength >= max(signal_floor,
                                               1.8 * candidate.threshold)
    if not (static_signal or pairwise_motion):
        return veto("signal_floor")
    return track.measurement_is_flight(candidate, frame_idx, reason)


# --------------------------------------------------------------------------
# Display
# --------------------------------------------------------------------------
def to_bgr(img):
    return img if img.ndim == 3 else cv2.cvtColor(img, cv2.COLOR_GRAY2BGR)


def panel_scale(width, panel_w):
    """
    Overlays are drawn at full frame resolution and only then shrunk to the
    panel width for display. On a 4K frame that shrink is several times, so a
    2px box arrives sub-pixel and disappears. Multiply every stroke and glyph
    by this factor and the overlay looks the same at any resolution.
    """
    return max(1.0, width / float(panel_w))


def wheel_delta(flags):
    """
    Signed wheel notches out of a mouse-callback flags word.

    highgui packs the delta into the high 16 bits as a signed short.  The C++
    getMouseWheelDelta() helper that unpacks it is not exposed in the Python
    bindings, so unpack it here.
    """
    delta = (int(flags) >> 16) & 0xFFFF
    return delta - 0x10000 if delta >= 0x8000 else delta


def clock(seconds):
    """Seconds as m:ss.t, for the rail's position readout."""
    seconds = max(0.0, float(seconds))
    return f"{int(seconds) // 60}:{seconds % 60:04.1f}"


def label(img, text, colour=(255, 255, 255), sc=1.0):
    """Draw a panel title that stays legible after a high-resolution resize."""
    cv2.rectangle(img, (0, 0), (img.shape[1], int(42 * sc)), (8, 8, 8), -1)
    cv2.putText(img, text, (int(14 * sc), int(29 * sc)),
                cv2.FONT_HERSHEY_SIMPLEX, 0.72 * sc, colour,
                max(1, int(2 * sc)), cv2.LINE_AA)
    return img


def draw_marks(img, track, cand, roi, locked, streak_line, sc,
               completed=(), scene=0):
    """
    Tracking marks: search ROI, flight trail, detection box, streak fit.

    Drawn on every panel. Seeing the same box over the diff and over the
    original is what tells you at a glance whether a detection is the arrow
    or a stabilisation artifact.
    """
    th = max(2, int(round(3 * sc)))     # stroke that survives the downscale

    draw_landing_marks(img, completed, scene, sc, include_history=True)

    if roi is not None:
        x, y, w, h = roi
        cv2.rectangle(img, (x, y), (x + w, y + h),
                      (0, 200, 255), max(1, th // 2))

    if track is not None and len(track.history) > 1:
        cv2.polylines(img, [np.int32(track.history)], False,
                      (0, 180, 255), th, cv2.LINE_AA)
        if track.tip_history:
            tx, ty = map(int, track.tip_history[-1])
            cv2.circle(img, (tx, ty), max(4, int(5 * sc)),
                       (255, 80, 255), -1, cv2.LINE_AA)

        # A pivoted arrow is no longer a valid flight correction, but it is
        # still being observed by the impact detector. Show that provisional
        # evidence while the stable-pivot confirmation accumulates instead of
        # leaving the display frozen on the last in-flight point.
        if track.impact_wobble_observations:
            _, pivot, free, _, _ = track.impact_wobble_observations[-1]
            pivot = tuple(np.int32(pivot))
            free = tuple(np.int32(free))
            cv2.line(img, free, pivot, (0, 220, 255), th, cv2.LINE_AA)
            cv2.circle(img, pivot, max(5, int(6 * sc)),
                       (0, 220, 255), th, cv2.LINE_AA)


    if streak_line is not None:
        x1, y1, x2, y2 = streak_line
        cv2.line(img, (x1, y1), (x2, y2), (255, 120, 255), th, cv2.LINE_AA)

    if cand is not None:
        x, y, w, h = cand.box
        pad = int(10 * sc)
        x0, y0, x1, y1 = x - pad, y - pad, x + w + pad, y + h + pad
        # An arrow blob can be tiny; never let its marker shrink below
        # something the eye can actually pick out of foliage.
        floor = int(40 * sc)
        if x1 - x0 < floor:
            c = (x0 + x1) // 2
            x0, x1 = c - floor // 2, c + floor // 2
        if y1 - y0 < floor:
            c = (y0 + y1) // 2
            y0, y1 = c - floor // 2, c + floor // 2

        colour = (0, 255, 0) if locked else (0, 255, 255)
        # Black backing first, so the box reads against bright foliage too.
        cv2.rectangle(img, (x0, y0), (x1, y1), (0, 0, 0), th + max(2, int(3 * sc)))
        cv2.rectangle(img, (x0, y0), (x1, y1), colour, th)

        txt = f"{cand.length:.0f}px  {cand.angle:+.0f}deg"
        org = (x0, y0 - int(12 * sc))
        cv2.putText(img, txt, org, cv2.FONT_HERSHEY_SIMPLEX, 0.6 * sc,
                    (0, 0, 0), max(3, int(5 * sc)), cv2.LINE_AA)
        cv2.putText(img, txt, org, cv2.FONT_HERSHEY_SIMPLEX, 0.6 * sc,
                    colour, max(1, int(1.7 * sc)), cv2.LINE_AA)
    return img


def draw_landing_marks(img, completed, scene, sc, include_history=False,
                       compact=False):
    """Draw completed impacts in the coordinate system of one scene."""
    th = max(2, int(round(3 * sc)))
    for shot in completed:
        if shot.scene != scene:
            continue
        if include_history and len(shot.history) > 1:
            cv2.polylines(img, [np.int32(shot.history)], False,
                          (150, 100, 50), max(1, th // 2), cv2.LINE_AA)
        lx, ly = map(int, shot.landing)
        radius = max(8, int(11 * sc))
        colour = ((40, 40, 255) if shot.confidence == "persistent"
                  else (0, 140, 255))
        if compact:
            radius = max(11, int(16 * sc))
            cv2.circle(img, (lx, ly), radius + 3, (0, 0, 0), -1,
                       cv2.LINE_AA)
            cv2.circle(img, (lx, ly), radius, colour, -1, cv2.LINE_AA)
            number = str(shot.shot_id)
            font_scale = max(0.42, 0.5 * sc)
            size, _ = cv2.getTextSize(
                number, cv2.FONT_HERSHEY_SIMPLEX, font_scale, 1,
            )
            cv2.putText(img, number,
                        (lx - size[0] // 2, ly + size[1] // 2),
                        cv2.FONT_HERSHEY_SIMPLEX, font_scale,
                        (255, 255, 255), 1, cv2.LINE_AA)
            continue
        cv2.circle(img, (lx, ly), radius + max(2, th), (0, 0, 0), th)
        cv2.circle(img, (lx, ly), radius, colour, th)
        cv2.line(img, (lx - radius, ly), (lx + radius, ly), colour, th)
        cv2.line(img, (lx, ly - radius), (lx, ly + radius), colour, th)
        cv2.putText(img, f"LANDING {shot.shot_id}",
                    (lx + radius + int(5 * sc), ly - radius),
                    cv2.FONT_HERSHEY_SIMPLEX, 0.55 * sc, (0, 0, 0),
                    max(3, int(5 * sc)), cv2.LINE_AA)
        cv2.putText(img, f"LANDING {shot.shot_id}",
                    (lx + radius + int(5 * sc), ly - radius),
                    cv2.FONT_HERSHEY_SIMPLEX, 0.55 * sc, colour,
                    max(1, int(1.7 * sc)), cv2.LINE_AA)
    return img


def write_landing_video(path, scene_frames, completed, fps, hold_seconds=3.0):
    """Make a short recap from the last frame of each scene with detected shots."""
    if not scene_frames:
        return False
    scenes_with_shots = {shot.scene for shot in completed}
    scenes = [scene for scene in sorted(scene_frames)
              if scene in scenes_with_shots]
    if not scenes:
        scenes = [max(scene_frames)]

    first = scene_frames[scenes[0]]
    height, width = first.shape[:2]
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    writer = cv2.VideoWriter(
        str(path), cv2.VideoWriter_fourcc(*"mp4v"), fps, (width, height),
    )
    if not writer.isOpened():
        raise RuntimeError(f"could not create landing video: {path}")
    frames_per_scene = max(1, int(round(fps * hold_seconds)))
    sc = max(0.5, min(width, height) / 1080.0)
    try:
        for scene_index, scene in enumerate(scenes, 1):
            image = scene_frames[scene].copy()
            if image.shape[:2] != (height, width):
                image = cv2.resize(image, (width, height))
            count = sum(shot.scene == scene for shot in completed)
            title = (f"ALL SHOT LANDINGS  {count} SHOTS" if count else
                     "NO SHOTS DETECTED")
            if len(scenes) > 1:
                title += f"  |  SCENE {scene_index}/{len(scenes)}"
            band_h = min(height, max(32, int(64 * sc)))
            cv2.rectangle(image, (0, 0), (width, band_h), (8, 8, 8), -1)
            cv2.putText(image, title, (max(8, int(18 * sc)),
                                       min(height - 7, int(44 * sc))),
                        cv2.FONT_HERSHEY_SIMPLEX, 0.8 * sc,
                        (255, 255, 255), max(1, int(2 * sc)), cv2.LINE_AA)
            draw_landing_marks(image, completed, scene, sc, compact=True)
            for _ in range(frames_per_scene):
                writer.write(image)
    finally:
        writer.release()
    return True


class Slider:
    """One control in the rail. `track` is its hit box, filled in by draw()."""

    __slots__ = ("key", "label", "lo", "hi", "value", "track", "groove")

    def __init__(self, key, label, lo, hi, value):
        self.key, self.label = key, label
        self.lo, self.hi = lo, hi
        self.value = int(value)
        self.track = None      # grab area: the whole row
        self.groove = None     # the bar itself, where a click jumps the knob

    def set_from_x(self, x):
        if self.track is None:
            return
        x0, _, x1, _ = self.track
        t = 0.0 if x1 <= x0 else min(1.0, max(0.0, (x - x0) / float(x1 - x0)))
        self.value = int(round(self.lo + t * (self.hi - self.lo)))


class ControlRail:
    """
    The control column down the right edge of the window.

    OpenCV's highgui pins its own trackbars to the top of the window and gives
    no way to move them, so these sliders are drawn into the image and driven
    by a mouse callback instead. Every readout lives here too, which leaves
    the video panels carrying nothing but the tracking marks.
    """

    def __init__(self, specs, params, speed=100, width=RAIL_W):
        self.width = width
        self.origin_x = 0          # x where the rail starts in the composite
        self.sliders = [Slider(k, k, 0, hi, params[k]) for k, hi in specs]
        self.sliders.append(Slider("speed", "speed %", 5, 200, speed))
        self.dragging = None
        self.buttons = []
        self.pending_action = None

    def value(self, key):
        for s in self.sliders:
            if s.key == key:
                return s.value
        raise KeyError(key)

    # -- interaction -------------------------------------------------------
    def _hit(self, rx, y):
        for s in self.sliders:
            if s.track is None:
                continue
            x0, y0, x1, y1 = s.track
            if x0 - 12 <= rx <= x1 + 12 and y0 <= y <= y1:
                return s
        return None

    def on_mouse(self, event, x, y, flags, _param=None):
        rx = x - self.origin_x
        if event == cv2.EVENT_LBUTTONDOWN:
            if rx < 0:
                return
            for action, (x0, y0, x1, y1) in self.buttons:
                if x0 <= rx <= x1 and y0 <= y <= y1:
                    self.pending_action = action
                    return
            s = self._hit(rx, y)
            if s is not None:
                self.dragging = s
                # Clicking the bar jumps the knob there; grabbing the row by
                # its label starts a drag without throwing the value to the
                # far left first.
                if s.groove is not None and s.groove[1] <= y <= s.groove[3]:
                    s.set_from_x(rx)
            return
        elif event in (cv2.EVENT_MOUSEWHEEL, cv2.EVENT_MOUSEHWHEEL):
            # The window is usually displayed scaled down, which makes the
            # knob a small target; the wheel nudges whichever row the pointer
            # is over instead of asking for a precise drag.
            if rx < 0:
                return
            s = self._hit(rx, y)
            delta = wheel_delta(flags)
            if s is None or not delta:
                return
            nudge = max(1, (s.hi - s.lo) // 50)
            if delta < 0:
                nudge = -nudge
            s.value = int(min(s.hi, max(s.lo, s.value + nudge)))
            return
        elif event == cv2.EVENT_MOUSEMOVE and self.dragging is not None:
            if flags & cv2.EVENT_FLAG_LBUTTON:
                self.dragging.set_from_x(rx)
            else:
                self.dragging = None
        elif event == cv2.EVENT_LBUTTONUP:
            self.dragging = None

    def consume_action(self):
        action, self.pending_action = self.pending_action, None
        return action

    # -- rendering ---------------------------------------------------------
    def _row(self, img, s, y, pad):
        w = self.width - 2 * pad
        cv2.putText(img, s.label, (pad, y), cv2.FONT_HERSHEY_SIMPLEX, 0.56,
                    (232, 232, 232), 1, cv2.LINE_AA)
        val = str(s.value)
        (tw, _), _ = cv2.getTextSize(val, cv2.FONT_HERSHEY_SIMPLEX, 0.56, 1)
        cv2.putText(img, val, (pad + w - tw, y), cv2.FONT_HERSHEY_SIMPLEX,
                    0.56, (40, 230, 255), 1, cv2.LINE_AA)
        ty = y + 15
        x0, x1 = pad, pad + w
        cv2.rectangle(img, (x0, ty), (x1, ty + 8), (72, 72, 72), -1)
        span = float(s.hi - s.lo) or 1.0
        kx = int(x0 + (s.value - s.lo) / span * (x1 - x0))
        cv2.rectangle(img, (x0, ty), (kx, ty + 8), (0, 158, 210), -1)
        cv2.circle(img, (kx, ty + 4), 8, (40, 230, 255), -1)
        cv2.circle(img, (kx, ty + 4), 8, (25, 25, 25), 1)
        # Hit box covers the whole row, label included, not just the groove:
        # the composite is typically shown scaled down, so a 24px band can be
        # a handful of screen pixels.  The next row's label sits at ty + 32,
        # so this stays clear of it.
        s.groove = (x0, ty - 9, x1, ty + 17)
        s.track = (x0, y - 14, x1, ty + 18)
        return ty + 33

    def draw(self, height, mode, track, frame_idx, fps, locked, shot_count=0,
             position=None, paused=False, ended=False, view_mode="player",
             fullscreen=False):
        img = np.full((height, self.width, 3), 22, np.uint8)
        pad, y = 20, 38
        self.buttons = []

        def line(yy):
            cv2.line(img, (pad, yy), (self.width - pad, yy), (70, 70, 70), 1)

        def text(t, yy, colour=(232, 232, 232), sc=0.56, th=1):
            cv2.putText(img, t, (pad, yy), cv2.FONT_HERSHEY_SIMPLEX, sc,
                        colour, th, cv2.LINE_AA)

        def button(action, title, x0, yy, x1, button_h=34, font=0.47,
                   active=False):
            fill = (88, 72, 20) if active else (48, 48, 48)
            edge = (40, 210, 255) if active else (92, 92, 92)
            cv2.rectangle(img, (x0, yy), (x1, yy + button_h), fill, -1)
            cv2.rectangle(img, (x0, yy), (x1, yy + button_h), edge, 1)
            (tw, th), _ = cv2.getTextSize(
                title, cv2.FONT_HERSHEY_SIMPLEX, font, 1
            )
            cv2.putText(img, title,
                        (x0 + max(3, (x1 - x0 - tw) // 2),
                         yy + (button_h + th) // 2),
                        cv2.FONT_HERSHEY_SIMPLEX, font, (245, 245, 245), 1,
                        cv2.LINE_AA)
            self.buttons.append((action, (x0, yy, x1, yy + button_h)))

        text("ARROW TRACKER", y, (255, 255, 255), 0.78, 2); y += 23
        state = "ENDED" if ended else "PAUSED" if paused else "PLAYING"
        text(state, y, (80, 210, 255) if paused else (80, 255, 150), 0.62, 2)
        screen_text = "FULL SCREEN" if fullscreen else "WINDOWED"
        (screen_w, _), _ = cv2.getTextSize(
            screen_text, cv2.FONT_HERSHEY_SIMPLEX, 0.48, 1
        )
        cv2.putText(img, screen_text, (self.width - pad - screen_w, y),
                    cv2.FONT_HERSHEY_SIMPLEX, 0.48, (150, 150, 150), 1,
                    cv2.LINE_AA)
        y += 22
        line(y); y += 25
        text(f"MODE  {mode}", y, (80, 255, 80) if locked else (40, 230, 255),
             0.58, 2); y += 25

        if position is not None:
            now, duration = position
            text(f"{clock(now)}  /  {clock(duration)}", y,
                 (245, 245, 245), 0.64, 2); y += 14
            x0, x1 = pad, self.width - pad
            cv2.rectangle(img, (x0, y), (x1, y + 8), (70, 70, 70), -1)
            progress = min(1.0, max(0.0, now / max(duration, 1e-9)))
            cv2.rectangle(img, (x0, y),
                          (x0 + int((x1 - x0) * progress), y + 8),
                          (40, 210, 255), -1)
            y += 22

        gap = 6
        bw = (self.width - 2 * pad - 2 * gap) // 3
        for i, (action, title) in enumerate((
                ("back", "-5 SEC"), ("toggle_pause", "PLAY / PAUSE"),
                ("forward", "+5 SEC"))):
            x0 = pad + i * (bw + gap)
            button(action, title, x0, y, x0 + bw)
        y += 41
        for i, (action, title) in enumerate((
                ("restart", "RESTART"), ("next_view", "NEXT VIEW"),
                ("fullscreen", "FULLSCREEN"))):
            x0 = pad + i * (bw + gap)
            button(action, title, x0, y, x0 + bw)
        y += 41

        view_buttons = (
            ("view_player", "1 ORIG", "player"),
            ("view_previous", "2 PREV", "previous"),
            ("view_residual", "3 DIFF", "residual"),
            ("view_gray", "4 GRAY", "gray"),
            ("view_grid", "ALL 4", "grid"),
        )
        view_gap = 5
        view_w = (self.width - 2 * pad - view_gap * 4) // 5
        for i, (action, title, target) in enumerate(view_buttons):
            x0 = pad + i * (view_w + view_gap)
            active = (view_mode == target or
                      (view_mode == "original" and target == "player"))
            button(action, title, x0, y, x0 + view_w, 30, 0.36, active)
        y += 40

        if track is not None:
            vx, vy = track.velocity
            text(f"speed  {np.hypot(vx, vy):.1f} px/frame", y,
                 (40, 230, 255)); y += 21
        else:
            text("speed  --", y, (135, 135, 135)); y += 21
        text(f"frame {frame_idx}    shots {shot_count}    {fps:.1f} fps", y,
             (185, 185, 185), 0.5); y += 21
        view_name = {
            "player": "ORIGINAL + OVERLAY", "original": "ORIGINAL + OVERLAY",
            "previous": "STABILISED PREVIOUS", "residual": "RESIDUAL",
            "gray": "GRAYSCALE", "grid": "ALL 4 DIAGNOSTIC VIEWS",
        }.get(view_mode, view_mode.upper())
        text(view_name, y, (145, 145, 145), 0.48); y += 21
        line(y); y += 25

        for s in self.sliders:
            y = self._row(img, s, y, pad)

        y += 3
        line(y); y += 22
        shortcut_columns = (
            (("space", "pause"), (".", "step"),
             ("j / l", f"seek {SEEK_SECONDS:.0f}s"), ("f", "full screen"),
             ("v", "next view"), ("q", "quit")),
            (("r", "restart"), ("c", "lock on"), ("d", "cancel"),
             ("a", "manual ROI"), ("s", "save frame"),
             ("1-4", "pick view")),
        )
        column_w = (self.width - 2 * pad) // 2
        for column, shortcuts in enumerate(shortcut_columns):
            x = pad + column * column_w
            yy = y
            for key, what in shortcuts:
                if yy > height - 10:
                    break
                cv2.putText(img, key, (x, yy), cv2.FONT_HERSHEY_SIMPLEX,
                            0.43, (40, 230, 255), 1, cv2.LINE_AA)
                cv2.putText(img, what, (x + 52, yy),
                            cv2.FONT_HERSHEY_SIMPLEX, 0.43,
                            (205, 205, 205), 1, cv2.LINE_AA)
                yy += 19
        return img


def compose(original, gray_prev, diff_vis, gray_cur, gain, panel_w,
            mark=None, rail=None, rail_info=None, view_mode="grid",
            min_player_h=0):
    """Build either a large player view or the four-panel diagnostic grid."""
    sc = panel_scale(original.shape[1], panel_w)
    views = [
        (original,  "1. original + overlay", (80, 255, 80)),
        (gray_prev, "2. stabilised previous frame", (255, 255, 255)),
        (diff_vis,  f"3. background residual, display {gain}x", (80, 200, 255)),
        (gray_cur,  "4. grayscale, frame N", (255, 255, 255)),
    ]
    scaled = []
    for img, text, colour in views:
        pan = to_bgr(img).copy()
        if mark is not None:
            mark(pan)
        label(pan, text, colour, sc)
        h, w = pan.shape[:2]
        scaled.append(cv2.resize(pan, (panel_w, int(h * panel_w / w))))
    if view_mode != "grid":
        selected = {
            "player": 0, "original": 0, "previous": 1,
            "residual": 2, "gray": 3,
        }.get(view_mode, 0)
        primary = scaled[selected]
        height = max(primary.shape[0], int(min_player_h))
        grid = np.full((height, primary.shape[1], 3), 8, np.uint8)
        y0 = (height - primary.shape[0]) // 2
        grid[y0:y0 + primary.shape[0]] = primary
    else:
        grid = np.vstack([np.hstack(scaled[:2]), np.hstack(scaled[2:])])
    if rail is None:
        return grid
    rail.origin_x = grid.shape[1]
    return np.hstack([grid, rail.draw(grid.shape[0], **rail_info)])


def composite_to_frame_roi(sel, frame_shape, panel_w, view_mode="grid",
                           min_player_h=0):
    """
    Convert a selectROI box drawn on the 2x2 composite into frame coordinates.

    All four panels show the same geometry at the same scale, so only the
    offset within whichever panel the drag started in matters -- which panel
    it was does not. Selections that run past a panel edge are trimmed, and
    the result is clamped to the frame so the ROI slice can never go
    out of bounds.
    """
    fh, fw = frame_shape[:2]
    panel_h = max(int(fh * panel_w / fw), 1)
    sx, sy, sw, sh = (int(v) for v in sel)
    if sw <= 0 or sh <= 0:
        return None
    panel_columns = 2 if view_mode == "grid" else 1
    if sx >= panel_columns * panel_w:  # dragged in the control rail
        return None

    sx %= panel_w
    if view_mode == "grid":
        sy %= panel_h
    else:
        y_offset = max(0, (max(panel_h, int(min_player_h)) - panel_h) // 2)
        if sy < y_offset or sy >= y_offset + panel_h:
            return None
        sy -= y_offset
    sw = min(sw, panel_w - sx)
    sh = min(sh, panel_h - sy)
    if sw <= 0 or sh <= 0:
        return None

    scale = fw / float(panel_w)
    x = max(0, min(int(sx * scale), fw - 1))
    y = max(0, min(int(sy * scale), fh - 1))
    w = max(1, min(int(sw * scale), fw - x))
    h = max(1, min(int(sh * scale), fh - y))
    return (x, y, w, h)


def streak_direction(mask, box):
    """
    Fit a line through the blur streak.

    A fast arrow smears across the sensor during exposure. That smear is not a
    defect -- it encodes the flight direction within a SINGLE frame, and its
    length divided by exposure time gives a velocity estimate. This is why
    frame differencing beats a detector here: the thing that breaks YOLO
    (motion blur) is the measurement you actually want.
    """
    x, y, w, h = box
    pad = 10
    y0, y1 = max(0, y - pad), min(mask.shape[0], y + h + pad)
    x0, x1 = max(0, x - pad), min(mask.shape[1], x + w + pad)
    patch = mask[y0:y1, x0:x1]
    if patch.size == 0:
        return None

    lines = cv2.HoughLinesP(patch, 1, np.pi / 180, threshold=12,
                            minLineLength=max(8, int(0.6 * max(w, h))),
                            maxLineGap=4)
    if lines is None:
        return None
    # HoughLinesP returns (N, 1, 4) on OpenCV 4.x and (N, 4) on 5.x.
    lx1, ly1, lx2, ly2 = max(
        np.asarray(lines).reshape(-1, 4),
        key=lambda l: np.hypot(l[2] - l[0], l[3] - l[1]),
    )
    return (lx1 + x0, ly1 + y0, lx2 + x0, ly2 + y0)


def flight_frames_required(fps):
    """Visible-flight length that stands alone as evidence, in frames.

    A shot needs about a sixth of a second of visible flight before the path
    alone is convincing.  Expressing that in seconds rather than frames is
    the whole point: at 240fps it is many frames, but a 30fps phone sees an
    arrow for three or four frames in total, so a fixed frame count either
    admits noise on fast footage or -- as a flat 7 did -- discards nearly
    every real shot on slow footage.
    """
    return int(min(7, max(3, round(0.16 * float(fps)))))


def credible_flight(track, min_speed, required=7, landed=False):
    """Enough measured evidence to emit a shot instead of a false landing."""
    return credible_flight_failure(track, min_speed, required, landed) is None


def credible_flight_failure(track, min_speed, required=7, landed=False):
    """Why a track is not a credible flight, or None when it is."""
    # Two independent kinds of evidence can carry a shot: a flight long enough
    # to be convincing on its own, or a confirmed landing -- a new object that
    # arrived along the trajectory and then stayed put. At low frame rates the
    # landing is usually the only one of the two that is available at all.
    if track is None:
        return "no_track"
    confirmed_landing = bool(landed or track.wobble_confirmed)
    if len(track.history) < 3:
        return "too_few_points"
    # Unconfirmed shots must show a flight of real duration. Duration is
    # measured on the source clock rather than in detections, because footage
    # with repeated frames can only ever offer half as many of the latter.
    span = track.frame_history[-1] - track.frame_history[0] + 1
    if not confirmed_landing:
        # A low-contrast acquisition says one of the first three blobs was
        # faint; it says nothing about the twenty that may follow. Ask such a
        # track for a longer flight rather than vetoing it outright, which
        # threw away arrows that went on to trace an unmistakable path.
        needed = int(required) + (3 if track.weak_acquisition else 0)
        if span < max(3, needed):
            return "short_unlanded_flight"
    first, last = track.history[0], track.history[-1]
    elapsed = max(1, track.frame_history[-1] - track.frame_history[0])
    net_speed = np.hypot(last[0] - first[0], last[1] - first[1]) / elapsed
    if track.peak_speed < min_speed:
        return "slow_peak"
    if net_speed < 0.35 * min_speed:
        return "slow_net"
    return None


# --------------------------------------------------------------------------
# Trajectory acquisition (--acquire trajectory)
# --------------------------------------------------------------------------
def cached_candidate(cache, index):
    """A Candidate rebuilt from one row of a candidate cache's blobs."""
    blobs = cache.blobs
    cand = object.__new__(Candidate)
    cand.cx, cand.cy = float(blobs["cx"][index]), float(blobs["cy"][index])
    cand.area = float(blobs["area"][index])
    cand.box = tuple(int(blobs[k][index]) for k in ("bx", "by", "bw", "bh"))
    cand.length = float(blobs["length"][index])
    cand.aspect = cand.length / max(float(blobs["width"][index]), 1e-6)
    cand.angle = float(blobs["angle"][index])
    cand.p1 = (float(blobs["x1"][index]), float(blobs["y1"][index]))
    cand.p2 = (float(blobs["x2"][index]), float(blobs["y2"][index]))
    cand.strength = float(blobs["mean"][index])
    row = cache.row(int(blobs["frame"][index]))
    cand.threshold = int(cache.frames["adaptive"][row])
    cand.motion_strength = float(blobs["motion_strength"][index])
    cand.motion_fraction = float(blobs["motion_fraction"][index])
    return cand


def finder_flights(source, candidates_path=None, sounds_path=None):
    """The trajectory finder's flights for a clip, as (frame, Candidate) lists.

    The finder (tracker/trajectory_finder.py) reads the clip's candidate cache,
    built here first if it does not exist yet, and the release times the app's
    sound detector heard, when a sounds file is there.
    """
    import candidates as candidate_cache
    import trajectory_finder

    source = Path(source)
    captures = Path(__file__).resolve().parent.parent / "captures"
    cache_path = Path(candidates_path or captures / f"{source.stem}_candidates.npz")

    def other_clip(cache):
        # The default cache is named by the clip's stem alone, so another clip
        # with the same name (a second phone's IMG_0001.MOV) must not reuse
        # it. Caches from before source_bytes was recorded go by name.
        size = source.stat().st_size
        return (Path(cache.meta["source"]).name != source.name
                or cache.meta.get("source_bytes", size) != size)

    cache = candidate_cache.load(cache_path) if cache_path.is_file() else None
    if cache is not None and other_clip(cache):
        if candidates_path:
            raise SystemExit(f"{cache_path} is a cache of "
                             f"{cache.meta['source']}, not {source}")
        print(f"{cache_path} is a cache of another clip named "
              f"{source.name}; rebuilding it", flush=True)
        cache = None
    if cache is None:
        print(f"building candidate cache {cache_path}", flush=True)
        candidate_cache.save(cache_path, *candidate_cache.build(source))
        cache = candidate_cache.load(cache_path)
    sounds = trajectory_finder.load_sounds(
        sounds_path or captures / f"{source.stem}_sounds.json")
    flights = []
    for shot in trajectory_finder.find(cache, trajectory_finder.PARAMS, sounds):
        points = [(frame, cached_candidate(cache, index))
                  for frame, index in zip(shot["path_frames"], shot["blob_index"])]
        seed = min(2, len(points) - 1)
        flights.append({"points": points, "seed_frame": points[seed][0],
                        "seed": seed + 1, "score": shot["score"],
                        "heard": shot["heard"]})
    flights.sort(key=lambda flight: flight["seed_frame"])
    return flights


# --------------------------------------------------------------------------
# Audit (--audit): logging only, never consulted by the tracker
# --------------------------------------------------------------------------
AUDIT_MAX_BLOBS = 150


def audit_ranges(text):
    """Parse "a-b,c-d" frame ranges; None means every frame."""
    if not text:
        return None
    ranges = []
    for part in text.split(","):
        first, _, last = part.partition("-")
        ranges.append((int(first), int(last or first)))
    return ranges


def audit_track(track):
    if track is None:
        return None
    return {
        "start": track.start_frame,
        "n": len(track.history),
        "last_frame": track.last_frame,
        "misses": track.misses,
        "impact": bool(track.impact_search),
        "weak": bool(track.weak_acquisition),
        "path": [[f, round(float(x), 1), round(float(y), 1)]
                 for f, (x, y) in zip(track.frame_history, track.history)],
    }


def audit_blobs(residual, pair_diff, adaptive, params, acquire_candidates,
                search_roi, valid_bounds):
    """Every blob in this frame's residual, with the acquisition gates it fails.

    The tracker's own lists hold only what survived; this re-runs the same
    thresholding with the shape gates opened, so a miss can be traced to the
    gate that removed the arrow. Gates are judged against the idle
    acquisition parameters.
    """
    open_params = dict(params)
    open_params.update(thresh=adaptive, min_area=0, max_area=1e12,
                       min_aspect=0, max_aspect=1e12)
    blobs, _ = find_candidates(residual, open_params)
    high = [c for c in acquire_candidates
            if c.strength >= max(20.0, ACQUIRE_SIGNAL_RATIO * max(c.threshold, 1))]
    ranked = sorted(high, key=lambda c: c.strength * np.sqrt(max(c.area, 1.0)) *
                    min(c.aspect, 6.0), reverse=True)[:20]
    signal_floor = max(20.0, ACQUIRE_SIGNAL_RATIO * max(adaptive, 1))
    out = []
    for blob in sorted(blobs, key=lambda c: -c.strength)[:AUDIT_MAX_BLOBS]:
        gates = []
        if blob.area < params["min_area"]:
            gates.append("area_small")
        if blob.area > params["max_area"]:
            gates.append("area_large")
        if blob.aspect < params["min_aspect"] / 10.0:
            gates.append("aspect_low")
        if blob.aspect > params["max_aspect"] / 10.0:
            gates.append("aspect_high")
        if blob.strength < signal_floor:
            gates.append("signal")
        if search_roi is not None:
            rx, ry, rw, rh = search_roi
            if not (rx <= blob.cx < rx + rw and ry <= blob.cy < ry + rh):
                gates.append("roi")
        if not gates and not any(abs(c.cx - blob.cx) < 0.5 and
                                 abs(c.cy - blob.cy) < 0.5 for c in ranked):
            gates.append("top20")
        out.append([round(blob.cx, 1), round(blob.cy, 1), round(blob.area, 1),
                    round(blob.aspect, 2), round(blob.angle, 1),
                    round(blob.length, 1), round(blob.strength, 1), gates])
    pair_threshold = max(8, adaptive_diff_threshold(pair_diff, valid_bounds,
                                                    params["thresh"]))
    motion_params = dict(open_params, thresh=pair_threshold, min_area=2)
    motion, _ = find_candidates(cv2.min(residual, pair_diff), motion_params)
    motion_out = [[round(m.cx, 1), round(m.cy, 1), round(m.area, 1),
                   round(m.aspect, 2), round(m.angle, 1), round(m.length, 1),
                   round(m.strength, 1)]
                  for m in sorted(motion, key=lambda c: -c.strength)[:AUDIT_MAX_BLOBS]]
    return out, len(blobs), motion_out, len(motion)


# --------------------------------------------------------------------------
# Main loop
# --------------------------------------------------------------------------
def _parse_roi(value, scale, shape):
    if not value:
        return None
    try:
        values = [float(v.strip()) for v in value.split(",")]
    except ValueError as exc:
        raise SystemExit("--roi must be x,y,width,height") from exc
    if len(values) != 4:
        raise SystemExit("--roi must be x,y,width,height")
    x, y, w, h = (int(round(v * scale)) for v in values)
    fh, fw = shape[:2]
    x0, y0 = max(0, x), max(0, y)
    x1, y1 = min(fw, x + w), min(fh, y + h)
    if x1 <= x0 or y1 <= y0:
        raise SystemExit("--roi does not overlap the video frame")
    return (x0, y0, x1 - x0, y1 - y0)


def _intersect_rois(first, second):
    if first is None:
        return second
    if second is None:
        return first
    ax, ay, aw, ah = first
    bx, by, bw, bh = second
    x0, y0 = max(ax, bx), max(ay, by)
    x1, y1 = min(ax + aw, bx + bw), min(ay + ah, by + bh)
    # ``None`` means unbounded everywhere else in the detector.  Preserve an
    # explicit empty ROI when two valid regions do not overlap.
    if x1 <= x0 or y1 <= y0:
        return (x0, y0, 0, 0)
    return (x0, y0, x1 - x0, y1 - y0)


def _transform_roi(roi, matrix, frame_shape):
    """Transform all four ROI corners and clip the result to a frame."""
    if roi is None:
        return None
    x, y, w, h = roi
    corners = np.float32([
        [x, y], [x + w, y], [x + w, y + h], [x, y + h],
    ]).reshape(-1, 1, 2)
    corners = cv2.transform(corners, matrix).reshape(-1, 2)
    fh, fw = frame_shape[:2]
    lo = np.floor(corners.min(axis=0)).astype(int)
    hi = np.ceil(corners.max(axis=0)).astype(int)
    x0, y0 = max(0, int(lo[0])), max(0, int(lo[1]))
    x1, y1 = min(fw, int(hi[0])), min(fh, int(hi[1]))
    if x1 <= x0 or y1 <= y0:
        return (x0, y0, 0, 0)
    return (x0, y0, x1 - x0, y1 - y0)


def main():
    ap = argparse.ArgumentParser(
        description="Track fast arrows and retain their landing/impact point."
    )
    ap.add_argument("--source", default="0",
                    help="video file path, or a camera index like 0")
    ap.add_argument("--gain", type=int, default=5,
                    help="brightness multiplier for the residual panel")
    ap.add_argument("--no-stabilise", action="store_true",
                    help="skip camera-shake compensation (tripod footage)")
    ap.add_argument("--scale", type=float, default=1.0,
                    help="resize frames before processing; e.g. 0.5 is ~4x faster")
    ap.add_argument("--panel-w", type=int, default=PANEL_W,
                    help=f"width of the primary display panel (default {PANEL_W})")
    ap.add_argument("--max-h", type=int, default=DEFAULT_WINDOW_H,
                    help=f"fit display within this height (default {DEFAULT_WINDOW_H})")
    ap.add_argument(
        "--view",
        choices=("player", "original", "previous", "residual", "gray", "grid"),
        default="player",
        help="start with one selected display or all four diagnostic views",
    )
    ap.add_argument("--fullscreen", action="store_true",
                    help="open full screen; press f to toggle at any time")
    ap.add_argument("--speed", type=float, default=1.0,
                    help="interactive playback speed; detection still sees every frame")
    ap.add_argument("--outdir", default="captures")
    ap.add_argument("--roi", default=None,
                    help="optional source-pixel flight/target ROI: x,y,width,height")
    ap.add_argument("--headless", action="store_true",
                    help="process without opening a window and print JSON results")
    ap.add_argument("--output", default=None,
                    help="optional annotated video path (uses working resolution)")
    ap.add_argument("--landings-output", default=None,
                    help="MP4 path for the final all-landings recap; in the "
                         "player, defaults to outdir/<source>_landings.mp4")
    ap.add_argument("--report", default=None,
                    help="optional JSON report path")
    ap.add_argument("--max-frames", type=int, default=0,
                    help="stop after this many frames (0 processes the full source)")
    ap.add_argument("--verbose", action="store_true",
                    help="print per-frame tracking diagnostics")
    ap.add_argument("--trace", default=None,
                    help="write one JSON line of tracker state per frame, for "
                         "comparing with the phone's port (tracker/port_parity.py)")
    ap.add_argument("--audit", default=None,
                    help="write JSON lines explaining acquisition: every blob "
                         "with the gates it fails, the beam, and why tracks "
                         "ended without a shot (tracker/failure_audit.py)")
    ap.add_argument("--audit-frames", default=None,
                    help="with --audit: per-frame records only in these frame "
                         "ranges, e.g. 100-190,400-460 (events are always "
                         "logged)")
    ap.add_argument("--acquire", choices=("beam", "trajectory"), default=None,
                    help="how flights are found: the trajectory finder over "
                         "the clip's candidate cache (tracker/"
                         "trajectory_finder.py), whose flights seed tracks for "
                         "the landing search, or the frame-by-frame beam the "
                         "phone's engine runs. Default: trajectory for a video "
                         "file at --scale 1 --stride 1, beam otherwise (a "
                         "camera, or a scaled or strided run)")
    ap.add_argument("--candidates", default=None,
                    help="with --acquire trajectory: the candidate cache "
                         "(default captures/<clip>_candidates.npz, built if "
                         "missing)")
    ap.add_argument("--sounds", default=None,
                    help="with --acquire trajectory: release times heard "
                         "(default captures/<clip>_sounds.json if present)")
    ap.add_argument("--stride", type=int, default=1,
                    help="analyse every Nth frame, at fps/N: a 60fps phone "
                         "recording with --stride 2 is analysed as the phone "
                         "analyses it live")
    args = ap.parse_args()

    if args.scale <= 0:
        raise SystemExit("--scale must be greater than zero")
    if args.stride < 1:
        raise SystemExit("--stride must be at least 1")
    src = int(args.source) if args.source.isdigit() else args.source
    is_file = not isinstance(src, int)
    # The finder needs the whole clip's candidate cache, built at full
    # resolution from every frame; a camera or a scaled or strided run gets
    # the beam unless the finder was asked for, which is then an error.
    finder_fits = is_file and args.scale == 1.0 and args.stride == 1
    if args.acquire is None:
        args.acquire = "trajectory" if finder_fits else "beam"
        print(f"acquisition: {args.acquire}", flush=True)
    elif args.acquire == "trajectory" and not finder_fits:
        raise SystemExit("--acquire trajectory needs a video file at --scale 1 "
                         "and --stride 1: the candidate cache is built from "
                         "every frame of the whole clip at full resolution")
    if args.landings_output:
        landings_path = Path(args.landings_output)
    elif is_file and not args.headless:
        landings_path = Path(args.outdir) / f"{Path(args.source).stem}_landings.mp4"
    else:
        landings_path = None
    if landings_path is not None:
        if is_file and landings_path.resolve() == Path(src).resolve():
            raise SystemExit("landing video path cannot overwrite the source")
        if args.output and landings_path.resolve() == Path(args.output).resolve():
            raise SystemExit("--output and --landings-output need different paths")
    cap = cv2.VideoCapture(src)
    if not cap.isOpened():
        raise SystemExit(f"could not open source: {args.source}")

    ok, probe = cap.read()
    if not ok:
        raise SystemExit(f"no frames could be read from: {args.source}")
    source_size = [int(probe.shape[1]), int(probe.shape[0])]
    if args.scale != 1.0:
        probe = cv2.resize(probe, None, fx=args.scale, fy=args.scale,
                           interpolation=cv2.INTER_AREA)
    if is_file:
        cap.set(cv2.CAP_PROP_POS_FRAMES, 0)

    src_fps = cap.get(cv2.CAP_PROP_FPS) or 30.0
    if not 1.0 <= src_fps <= 1000.0:
        src_fps = 30.0
    total_frames = int(cap.get(cv2.CAP_PROP_FRAME_COUNT)) if is_file else 0
    if total_frames < 1:
        total_frames = 0          # unknown length: seek without a hard stop
    # Every frame-count constant below is derived from src_fps, so a strided
    # run is simply a run on a slower source.
    src_fps /= args.stride
    total_frames //= args.stride

    base_gray = cv2.cvtColor(probe, cv2.COLOR_BGR2GRAY)
    cx0, cy0, cx1, cy1 = content_bounds(base_gray)
    res = np.hypot(cx1 - cx0, cy1 - cy0) / REF_DIAG
    params = dict(DEFAULTS)
    params["min_area"] = max(3, int(params["min_area"] * res * res))
    params["max_area"] = max(16, int(params["max_area"] * res * res))
    params["search_px"] = max(10, int(params["search_px"] * res))
    params["blur"] = max(3, int(round(params["blur"] * res)) | 1)
    min_flight_speed = max(2.0, 15.0 * res * 60.0 / src_fps)
    required_flight = flight_frames_required(src_fps)

    border = max(2, int(BORDER_PX * res))

    def valid_bounds_for(gray_image):
        bx0, by0, bx1, by1 = content_bounds(gray_image)
        return (
            min(bx0 + border, bx1 - 1), min(by0 + border, by1 - 1),
            max(bx1 - border, bx0 + border + 1),
            max(by1 - border, by0 + border + 1),
        )

    valid_bounds = valid_bounds_for(base_gray)
    roi = _parse_roi(args.roi, args.scale, probe.shape)
    initial_roi = roi
    print(f"source {probe.shape[1]}x{probe.shape[0]} at {src_fps:.3f}fps  "
          f"min_area={params['min_area']} max_area={params['max_area']} "
          f"min_speed={min_flight_speed:.1f}px/frame "
          f"search={params['search_px']}px")

    requested_panel_w = max(120, int(args.panel_w))
    ph, pw = probe.shape[:2]

    def fitted_panel_width(mode):
        panel_w = requested_panel_w
        rows = 2 if mode == "grid" else 1
        if args.max_h > 0:
            total_h = rows * int(ph * panel_w / pw)
            if total_h > args.max_h:
                panel_w = max(
                    120, int(panel_w * args.max_h / float(total_h))
                )
        return panel_w

    view_mode = args.view
    fullscreen = bool(args.fullscreen)
    panel_w = fitted_panel_width(view_mode)
    player_min_h = (
        min(MIN_PLAYER_H, args.max_h) if
        view_mode != "grid" and requested_panel_w >= 320 and args.max_h > 0
        else 0
    )
    grid_h = ((2 if view_mode == "grid" else 1) *
              int(ph * panel_w / pw))
    if view_mode != "grid":
        grid_h = max(grid_h, player_min_h)

    Path(args.outdir).mkdir(parents=True, exist_ok=True)
    rail = None
    win = "tracker"
    if not args.headless:
        rail = ControlRail(
            TRACKBARS, params,
            speed=int(max(5, min(200, round(args.speed * 100)))),
        )
        cv2.namedWindow(win, cv2.WINDOW_NORMAL)
        columns = 2 if view_mode == "grid" else 1
        cv2.resizeWindow(win, columns * panel_w + RAIL_W, grid_h)
        cv2.setMouseCallback(win, rail.on_mouse)
        if fullscreen:
            cv2.setWindowProperty(
                win, cv2.WND_PROP_FULLSCREEN, cv2.WINDOW_FULLSCREEN
            )

    writer = None
    if args.output:
        output_path = Path(args.output)
        output_path.parent.mkdir(parents=True, exist_ok=True)
        writer = cv2.VideoWriter(
            str(output_path), cv2.VideoWriter_fourcc(*"mp4v"), src_fps,
            (probe.shape[1], probe.shape[0]),
        )
        if not writer.isOpened():
            raise SystemExit(f"could not create output video: {args.output}")

    trace_file = None
    if args.trace:
        trace_path = Path(args.trace)
        trace_path.parent.mkdir(parents=True, exist_ok=True)
        trace_file = trace_path.open("w")

    def trace(record):
        if trace_file is not None:
            trace_file.write(json.dumps(record, separators=(",", ":")) + "\n")

    audit_file = None
    if args.audit:
        audit_path = Path(args.audit)
        audit_path.parent.mkdir(parents=True, exist_ok=True)
        audit_file = audit_path.open("w")
    audit_windows = audit_ranges(args.audit_frames)

    def audit(record):
        if audit_file is not None:
            audit_file.write(json.dumps(record, separators=(",", ":")) + "\n")

    def audit_frame(frame):
        return audit_file is not None and (
            audit_windows is None or
            any(first <= frame <= last for first, last in audit_windows))

    # With --acquire trajectory the finder has already found the flights over
    # the whole clip; each one seeds a track at its third point, and its later
    # points are fed to that track as measurements. The stabiliser's recent
    # matrices bring the earlier points into the seeding frame. A seek or a
    # restart re-queues the flights from its target on.
    all_flights = []
    if args.acquire == "trajectory":
        all_flights = finder_flights(args.source, args.candidates, args.sounds)
        print(f"trajectory finder: {len(all_flights)} flights", flush=True)
    pending_flights = list(all_flights)
    recent_matrices = deque(maxlen=120)

    def track_state(t):
        if t is None:
            return None
        return {
            "misses": t.misses,
            "last": [round(float(v), 3) for v in t.last_measurement],
            "last_frame": t.last_frame,
            "n": len(t.history),
            "peak": round(float(t.peak_speed), 3),
            "impact": bool(t.impact_search),
            "wobble": len(t.impact_wobble_observations),
            "hits": len(t.landing_hits),
            "weak": bool(t.weak_acquisition),
        }

    stabiliser = Stabiliser(max_corners=300)
    acquirer = TrajectoryAcquirer()
    # A freshly embedded arrow keeps swinging for up to a second before it is
    # still enough to read as a persistent object. Closing the search a quarter
    # of a second after the last flight frame gave up while the shaft was
    # still moving, so the landing was reported as an extrapolation -- or,
    # when the flight was short, not reported at all.
    impact_wait = max(8, int(round(1.2 * src_fps)))
    landing_watch = LandingWatch(
        params, min_flight_speed, impact_wait,
        allow_frame_holds=src_fps >= 45.0,
        max_recoveries=6 if src_fps >= 45.0 else 4 if args.scale < 0.75 else 1,
        verbose=args.verbose,
    )
    prev_gray = None
    background = None
    track = None
    completed = []
    scene_frames = {}
    landings_video = None
    landings_saved = False
    scene = 0
    locked = False
    manual_mode = roi is not None
    paused = False
    step = False
    ended = False
    cooldown = 0
    duplicates = 0
    acquisition_ready_frame = max(5, int(round(0.15 * src_fps)))
    frame_idx = 0
    wait_ms = 1
    composite = None
    best = None
    line = None
    view = None
    full_mask = np.zeros(probe.shape[:2], np.uint8)
    last_frame = None
    t0 = time.time()

    def save_landing_video():
        nonlocal landings_video, landings_saved
        if landings_path is None or landings_saved:
            return
        if scene not in scene_frames and last_frame is not None:
            scene_frames[scene] = last_frame.copy()
        if write_landing_video(landings_path, scene_frames, completed, src_fps):
            landings_video = str(landings_path)
            print(f"saved landing video {landings_path} ({len(completed)} shots)")
        landings_saved = True

    def after_landing(points, first_frame):
        """True when a path begins in the shaking a recent landing left.

        A landing sets the target face, its seams and the arrows already in
        it swinging for up to a second, and that motion strings together
        into flights of its own: 0908-2's seam right of the cone and
        0908-3's seam beside the landed arrow each became a "shot" within
        half a second of the real one. A real next arrow comes from the
        archer, seconds later.
        """
        settle = max(1, int(round(LANDING_SETTLE_S * src_fps)))
        reach = 2.0 * float(params["search_px"])
        for shot in completed:
            if shot.scene != scene or shot.confidence != "persistent":
                continue
            if not 0 <= first_frame - shot.impact_frame <= settle:
                continue
            if any(np.hypot(x - shot.landing[0], y - shot.landing[1]) <= reach
                   for x, y in points):
                return True
        return False

    def render():
        """
        Rebuild the window image from the last decoded frame.

        This runs on every pass of the loop, not only when a frame is
        decoded.  Redrawing is what makes the rail usable while playback is
        paused or the clip has ended: without it the window keeps showing a
        stale composite, so slider knobs never move under the mouse and the
        controls look dead.
        """
        if view is None:
            return None
        frame_img, aligned_img, residual_img, gray_img, proc_fps = view
        mode = ("MANUAL-LOCK" if locked else
                "MANUAL-ROI" if manual_mode else
                "IMPACT-SEARCH" if track is not None and track.impact_search else
                "TRACKING" if track is not None else
                "AUTO-CONFIRM")
        sc = panel_scale(frame_img.shape[1], panel_w)
        position = None
        if is_file and total_frames:
            position = (frame_idx / src_fps, total_frames / src_fps)
        return compose(
            frame_img, aligned_img, residual_img, gray_img, args.gain, panel_w,
            mark=lambda im: draw_marks(
                im, track, best, roi, locked, line, sc, completed, scene,
            ),
            rail=rail,
            rail_info=dict(
                mode=mode, track=track, frame_idx=frame_idx, fps=proc_fps,
                locked=locked, shot_count=len(completed), position=position,
                paused=paused, ended=ended, view_mode=view_mode,
                fullscreen=fullscreen,
            ),
            view_mode=view_mode, min_player_h=player_min_h,
        )

    def seek(delta_seconds):
        """
        Jump the file position by delta_seconds and restart tracking there.

        A jump is a discontinuity exactly like a shot cut: the stabilised
        background, the live track and the acquisition hypotheses all describe
        frames that no longer neighbour this one, so they are dropped rather
        than carried across.  Bumping the scene counter retires the marks
        already drawn for earlier shots the same way a hard cut does.
        """
        nonlocal frame_idx, prev_gray, background, track, locked
        nonlocal scene, cooldown, ended, step, acquisition_ready_frame
        nonlocal landings_saved
        target = int(round(frame_idx + delta_seconds * src_fps))
        if total_frames:
            target = min(target, total_frames)
        target = max(1, target)
        # frame_idx is 1-based; POS_FRAMES is 0-based and points at the frame
        # the next read() returns.
        if not cap.set(cv2.CAP_PROP_POS_FRAMES, (target - 1) * args.stride):
            print("seek failed: this source does not support it")
            return
        frame_idx = target - 1
        prev_gray = background = track = None
        locked = False
        acquirer.clear()
        landing_watch.clear()
        pending_flights[:] = [flight for flight in all_flights
                              if flight["seed_frame"] > frame_idx]
        recent_matrices.clear()
        scene += 1
        landings_saved = False
        cooldown = 0
        acquisition_ready_frame = frame_idx + max(5, int(round(0.15 * src_fps)))
        ended = False
        step = True          # decode one frame, so a paused window updates

    def switch_view(target):
        """Select one full-size display or the original four-panel grid."""
        nonlocal view_mode, panel_w, player_min_h, grid_h
        view_mode = "player" if target == "original" else target
        panel_w = fitted_panel_width(view_mode)
        player_min_h = (
            min(MIN_PLAYER_H, args.max_h) if
            view_mode != "grid" and requested_panel_w >= 320 and
            args.max_h > 0 else 0
        )
        grid_h = ((2 if view_mode == "grid" else 1) *
                  int(ph * panel_w / pw))
        if view_mode != "grid":
            grid_h = max(grid_h, player_min_h)
        if not fullscreen:
            columns = 2 if view_mode == "grid" else 1
            cv2.resizeWindow(win, columns * panel_w + RAIL_W, grid_h)

    while True:
        processed_frame = False
        if (not paused or step) and not ended:
            step = False
            ok, frame = cap.read()
            if ok:
                for _ in range(args.stride - 1):
                    cap.grab()
            if not ok:
                if track is not None:
                    audit({"event": "video_end", "frame": frame_idx,
                           "failure": credible_flight_failure(
                               track, min_flight_speed, required_flight),
                           "track": audit_track(track)})
                finder_track = getattr(track, "from_finder", False)
                if track is not None and (finder_track or credible_flight(
                        track, min_flight_speed, required_flight)) and \
                        not after_landing(track.history, track.start_frame):
                    shot = ShotResult(len(completed) + 1, track, frame_idx,
                                      probe.shape, False, scene,
                                      found_by=("trajectory" if finder_track
                                                else "flight"))
                    completed.append(shot)
                    print(f"shot {shot.shot_id}: estimated landing "
                          f"({shot.landing[0]:.1f}, {shot.landing[1]:.1f})")
                    if last_frame is not None:
                        scene_frames[scene] = last_frame
                track = None
                save_landing_video()
                if args.headless or not is_file:
                    break
                ended, paused = True, True
            else:
                processed_frame = True
                if args.scale != 1.0:
                    frame = cv2.resize(frame, None, fx=args.scale, fy=args.scale,
                                       interpolation=cv2.INTER_AREA)
                last_frame = frame
                frame_idx += 1
                frame_start = time.time()
                if rail is not None:
                    for key, _ in TRACKBARS:
                        params[key] = rail.value(key)
                blur = max(1, params["blur"] | 1)
                gray = cv2.GaussianBlur(
                    cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY), (blur, blur), 0
                )

                if prev_gray is None:
                    prev_gray = gray
                    background = gray.astype(np.float32)
                    aligned = gray
                    residual = np.zeros_like(gray)
                    best, line = None, None
                    full_mask = np.zeros_like(gray)
                    landing_watch.remember(frame_idx, gray)
                    trace({"frame": frame_idx, "first": True})
                elif is_duplicate_frame(prev_gray, gray):
                    # Advance the clock, not the tracker: nothing in this
                    # image is new, so there is nothing to detect, nothing to
                    # miss, and no reason to age the background towards it.
                    duplicates += 1
                    best, line = None, None
                    trace({"frame": frame_idx, "dup": True})
                else:
                    matrix, quality = None, None
                    if not args.no_stabilise:
                        matrix, quality = stabiliser.estimate(prev_gray, gray)
                    recent_matrices.append((frame_idx, matrix))

                    if matrix is not None:
                        aligned = stabiliser.warp(prev_gray, matrix, gray.shape)
                        background = stabiliser.warp(background, matrix, gray.shape)
                        acquirer.transform(matrix)
                        landing_watch.transform(matrix)
                        if track is not None:
                            track.apply_affine(matrix)
                        for shot in completed:
                            if shot.scene == scene:
                                shot.apply_affine(matrix)
                        if roi is not None:
                            roi = _transform_roi(roi, matrix, gray.shape)
                    else:
                        aligned = prev_gray

                    pair_diff = cv2.absdiff(aligned, gray)
                    bg_u8 = np.clip(background, 0, 255).astype(np.uint8)
                    residual = cv2.absdiff(bg_u8, gray)
                    keep = np.zeros_like(residual)
                    vx0, vy0, vx1, vy1 = valid_bounds
                    keep[vy0:vy1, vx0:vx1] = residual[vy0:vy1, vx0:vx1]
                    residual = keep

                    adaptive = adaptive_diff_threshold(
                        residual, valid_bounds, params["thresh"]
                    )
                    valid_pair = pair_diff[vy0:vy1, vx0:vx1]
                    disturbance_level = max(22, adaptive)
                    changed_fraction = (float(np.mean(valid_pair > disturbance_level))
                                        if valid_pair.size else 1.0)
                    alignment_failed = (not args.no_stabilise and matrix is None)
                    hard_cut = (changed_fraction > 0.18 or
                                (alignment_failed and changed_fraction > 0.055))
                    disturbed = changed_fraction > 0.025 or hard_cut

                    if hard_cut:
                        # A trajectory cannot cross a shot cut or an
                        # unmodelled camera jump.  Abstain instead of drawing a
                        # confident-looking path in the new coordinate system.
                        if track is not None:
                            audit({"event": "cut_kill", "frame": frame_idx,
                                   "track": audit_track(track)})
                            # A finder flight was judged whole within its own
                            # scene; the cut only ends its landing wait. Its
                            # path stops here, so nothing crosses the cut.
                            if getattr(track, "from_finder", False) and \
                                    not after_landing(track.history,
                                                      track.start_frame):
                                shot = ShotResult(
                                    len(completed) + 1, track, frame_idx,
                                    gray.shape, False, scene,
                                    found_by="trajectory",
                                )
                                completed.append(shot)
                                print(f"shot {shot.shot_id}: estimated landing "
                                      f"({shot.landing[0]:.1f}, "
                                      f"{shot.landing[1]:.1f}), cut before "
                                      f"it landed")
                        track = None
                        locked = False
                        acquirer.clear()
                        landing_watch.clear()
                        background = gray.astype(np.float32)
                        valid_bounds = valid_bounds_for(gray)
                        scene += 1
                        acquisition_ready_frame = frame_idx + max(
                            5, int(round(0.15 * src_fps))
                        )

                    if track is not None:
                        # Advance Kalman covariance/coasting, but search around
                        # the independently fitted ballistic path.  That keeps
                        # a single bad blob from steering the next frame's ROI.
                        track.predict()
                        pred, fitted_velocity, _ = \
                            track.trajectory_prediction(frame_idx)
                    else:
                        pred, fitted_velocity = None, (0.0, 0.0)
                    search_roi = roi
                    if pred is not None:
                        px, py = pred
                        lx, ly = track.last_measurement
                        fitted_speed = float(np.hypot(*fitted_velocity))
                        r = max(
                            int(0.38 * params["search_px"]),
                            int(0.68 * fitted_speed * (track.misses + 1) + 6),
                        )
                        x0 = int(max(0, min(px, lx) - r))
                        y0 = int(max(0, min(py, ly) - r))
                        x1 = int(min(gray.shape[1], max(px, lx) + r))
                        y1 = int(min(gray.shape[0], max(py, ly) + r))
                        dynamic_roi = ((x0, y0, x1 - x0, y1 - y0)
                                       if x1 > x0 and y1 > y0 else None)
                        search_roi = _intersect_rois(roi, dynamic_roi)

                    candidates = []
                    wide_candidates = []
                    mask = np.zeros((1, 1), np.uint8)
                    if not disturbed:
                        detect = dict(params)
                        detect["thresh"] = adaptive
                        if track is not None:
                            # After a multi-frame lock, look for the faint shaft
                            # only inside its predicted corridor.  Trajectory
                            # consistency supplies precision near impact, where
                            # brightness and elongation both collapse.
                            detect["thresh"] = max(
                                8, int(round(0.62 * adaptive))
                            )
                            detect["min_area"] = max(
                                2, int(params["min_area"] * TRACK_AREA_RELAX))
                            detect["min_aspect"] = min(params["min_aspect"],
                                                       TRACK_ASPECT_RELAX)
                        if track is None:
                            # One pass serves both beams: LandingWatch's also
                            # takes streaks too large for the flight
                            # acquirer, which sees exactly the list it always
                            # did.
                            wide = dict(detect)
                            wide["max_area"] = (LANDING_WATCH_AREA_FACTOR *
                                                detect["max_area"])
                            wide_candidates, mask = find_candidates(
                                residual, wide, search_roi
                            )
                            candidates = [c for c in wide_candidates
                                          if c.area <= detect["max_area"]]
                        else:
                            candidates, mask = find_candidates(
                                residual, detect, search_roi
                            )
                            wide_candidates = candidates
                        for candidate in wide_candidates:
                            bx, by, bw, bh = candidate.box
                            motion_patch = pair_diff[
                                max(0, by):min(pair_diff.shape[0], by + bh),
                                max(0, bx):min(pair_diff.shape[1], bx + bw),
                            ]
                            if motion_patch.size:
                                candidate.motion_strength = float(
                                    np.percentile(motion_patch, 85)
                                )
                                candidate.motion_fraction = float(np.mean(
                                    motion_patch > max(10, 0.65 * adaptive)
                                ))

                        if track is not None:
                            pair_threshold = adaptive_diff_threshold(
                                pair_diff, valid_bounds, params["thresh"]
                            )
                            candidates.extend(find_flight_candidates(
                                residual, pair_diff, params, search_roi,
                                pair_threshold,
                            ))

                    raw_candidates = list(candidates)
                    # How noisy is this frame? Both numbers say "how much of
                    # the picture is moving that is not an arrow": the blob
                    # count is what the acquisition beam actually has to choose
                    # between, and the residual fraction catches a stale
                    # background -- a camera move -- which lights up texture
                    # everywhere without producing countable blobs.
                    high_signal_count = sum(
                        1 for candidate in raw_candidates
                        if candidate.strength >= max(
                            20.0, 1.50 * max(candidate.threshold, 1))
                    )
                    residual_view = residual[vy0:vy1, vx0:vx1]
                    residual_fraction = (
                        float(np.mean(residual_view > max(22, adaptive)))
                        if residual_view.size else 1.0
                    )
                    cluttered = (
                        high_signal_count > ACQUIRE_CLUTTER_CANDIDATES or
                        residual_fraction > ACQUIRE_CLUTTER_RESIDUAL
                    )
                    # Reported, not acted on. A pan is not a hard cut, so the
                    # stabiliser follows it and every other signal stays quiet
                    # while the path it hands back is the world moving. Vetoing
                    # acquisition on it was tried and cost two real shots for
                    # every false one it removed: arrows do get shot from a
                    # drifting hand. It stays in the report because it is what
                    # identifies that failure when it happens.
                    camera_shift = (
                        0.0 if matrix is None
                        else float(np.hypot(matrix[0, 2], matrix[1, 2]))
                    )
                    ranked = rank_candidates(candidates, track, params, pred)
                    best = ranked[0] if track is None and ranked else None
                    if audit_frame(frame_idx):
                        audit_state = (
                            "track" if track is not None else
                            "disturbed" if disturbed else
                            "not_ready" if frame_idx < acquisition_ready_frame
                            else "cooldown" if cooldown > 0 else "acquire")
                        audit_track_before = audit_track(track)
                    if track is not None:
                        landing_watch.acquirer.clear()
                        # A finder flight supplies its own points and nothing
                        # else: the finder already followed the flight as far
                        # as it goes. Searching on past them picked up the
                        # shaft wobbling in the target (0908-1, frames 210-216),
                        # and every such point replaced a prearrival impact
                        # reference with one showing the arrow already in.
                        finder_track = getattr(track, "from_finder", False)
                        best = getattr(track, "finder_points", {}).get(frame_idx)
                        # Validate candidates in ranked order.  Previously the
                        # nearest distractor could fail validation and hide a
                        # valid arrow candidate immediately behind it.
                        for candidate in (() if finder_track else ranked):
                            if candidate_continues_flight(
                                    track, candidate, frame_idx):
                                best = candidate
                                break

                        if args.verbose:
                            predicted, _, fit_rms = \
                                track.trajectory_prediction(frame_idx)
                            preview = [
                                (round(candidate.cx, 1), round(candidate.cy, 1),
                                 round(candidate.area, 1),
                                 round(candidate.aspect, 2),
                                 round(candidate.strength, 1),
                                 candidate.threshold,
                                 round(candidate.motion_strength, 1),
                                 round(candidate.motion_fraction, 2),
                                 _flight_verdict(track, candidate,
                                                 frame_idx))
                                for candidate in ranked[:5]
                            ]
                            rejected_preview = [
                                (round(candidate.cx, 1), round(candidate.cy, 1),
                                 round(candidate.area, 1),
                                 round(candidate.aspect, 2),
                                 round(candidate.strength, 1),
                                 candidate.threshold,
                                 _flight_verdict(track, candidate,
                                                 frame_idx))
                                for candidate in raw_candidates
                                if candidate not in ranked
                            ][:5]
                            chosen = (None if best is None else
                                      (round(best.cx, 1), round(best.cy, 1),
                                       round(best.strength, 1)))
                            print(
                                f"frame {frame_idx}: pred=({predicted[0]:.1f},"
                                f"{predicted[1]:.1f}) rms={fit_rms:.1f} "
                                f"miss={track.misses} roi={search_roi} "
                                f"candidates={preview} rejected={rejected_preview} "
                                f"chosen={chosen}"
                            )

                        if best is not None:
                            track.impact_search = False
                            track.impact_start_frame = None
                            track.impact_residuals.clear()
                            track.correct(best, frame_idx)
                            track.remember_impact_background(aligned, params)
                        else:
                            # Collection begins on the first miss, but this is
                            # still a recoverable state: every later frame is
                            # checked against the fitted trajectory.  This
                            # handles multi-frame compression dropouts without
                            # letting nearby background motion redirect flight.
                            track.begin_impact_search(frame_idx)
                            track.coast()
                            impact_diff, impact_threshold = track.impact_difference(
                                gray, residual, adaptive,
                                impact_tolerance(params),
                            )
                            if not disturbed:
                                track.add_impact_residual(impact_diff)
                            landing = (track.observe_impact_wobble(
                                pair_diff, impact_diff, impact_threshold, params,
                                frame_idx, debug=args.verbose, gray=gray,
                            ) if not disturbed else None)
                            if (landing is None and track.misses >= 5 and
                                    not disturbed):
                                landing = track.stable_landing(
                                    track.persistent_impact(
                                        impact_threshold, params, gray.shape
                                    ),
                                    frame_idx, params,
                                )
                            # Measured against the source clock, not against
                            # the number of frames that happened to carry new
                            # content, so repeated frames cannot stretch the
                            # search to twice its intended duration.
                            expired = frame_idx - track.last_frame >= impact_wait
                            if landing is not None or expired:
                                # The finder has judged its flights already;
                                # the flight-length rule is for the beam's.
                                finder_track = getattr(track, "from_finder", False)
                                if audit_file is not None:
                                    failure = None if finder_track else \
                                        credible_flight_failure(
                                            track, min_flight_speed,
                                            required_flight,
                                            landed=landing is not None)
                                    if failure is None and after_landing(
                                            track.history, track.start_frame):
                                        failure = "after_landing"
                                    audit({"event": "track_end",
                                           "frame": frame_idx,
                                           "landed": landing is not None,
                                           "shot": failure is None,
                                           "failure": failure,
                                           "track": audit_track(track)})
                                if (finder_track or credible_flight(
                                        track, min_flight_speed,
                                        required_flight,
                                        landed=landing is not None)) and \
                                        not after_landing(track.history,
                                                          track.start_frame):
                                    shot = ShotResult(
                                        len(completed) + 1, track, frame_idx,
                                        gray.shape, landing is not None, scene,
                                        landing=landing,
                                        found_by=("trajectory" if finder_track
                                                  else "flight"),
                                    )
                                    completed.append(shot)
                                    print(
                                        f"shot {shot.shot_id}: "
                                        f"{shot.confidence} landing "
                                        f"({shot.landing[0]:.1f}, "
                                        f"{shot.landing[1]:.1f})"
                                    )
                                track, locked = None, False
                                acquirer.clear()
                                background = gray.astype(np.float32)
                                cooldown = max(5, int(round(0.25 * src_fps)))
                    elif not disturbed:
                        # Why a flight never started is as much a question as
                        # why a live one was dropped, and nothing else in the
                        # output answers it. Stay quiet on the genuinely empty
                        # frames so the interesting ones are readable.
                        if args.verbose and (acquirer.hypotheses or
                                             high_signal_count):
                            beam = sorted(
                                (len(h.observations)
                                 for h in acquirer.hypotheses), reverse=True
                            )[:4]
                            print(
                                f"frame {frame_idx}: idle cands="
                                f"{len(raw_candidates)} high={high_signal_count}"
                                f" clutter={int(cluttered)} cooldown={cooldown}"
                                f" ready_in="
                                f"{max(0, acquisition_ready_frame - frame_idx)}"
                                f" beam={beam}"
                                f" top={[(round(c.cx), round(c.cy), round(c.area), round(c.aspect, 2), round(c.angle, 1), round(c.strength)) for c in sorted(raw_candidates, key=lambda c: -c.strength)[:4]]}"
                            )
                        if frame_idx < acquisition_ready_frame:
                            acquirer.clear()
                            landing_watch.acquirer.clear()
                        elif cooldown > 0:
                            cooldown -= 1
                            acquirer.clear()
                            landing_watch.acquirer.clear()
                        elif args.acquire == "beam" and (
                                not manual_mode or roi is not None):
                            observations = acquirer.update(
                                candidates, frame_idx, min_flight_speed,
                                gray.shape,
                                min_observations=(
                                    ACQUIRE_CLUTTER_CONFIRM_FRAMES if cluttered
                                    else ACQUIRE_CONFIRM_FRAMES
                                ),
                            )
                            # The wide beam watches the same frames. A chain
                            # the acquirer has just locked is the main
                            # tracker's to follow, so it is not searched twice.
                            if observations is None:
                                landing_watch.observe(
                                    wide_candidates, frame_idx, gray.shape,
                                    blocked=after_landing,
                                )
                            else:
                                landing_watch.acquirer.clear()
                                if after_landing(
                                        [(o.cx, o.cy) for o in observations],
                                        observations[0].frame):
                                    audit({"event": "acquire_after_landing",
                                           "frame": frame_idx,
                                           "path": [[o.frame, round(o.cx, 1),
                                                     round(o.cy, 1)]
                                                    for o in observations]})
                                    observations = None
                            if observations is not None:
                                track = Track.from_observations(
                                    observations,
                                    allow_frame_holds=src_fps >= 45.0,
                                    max_recoveries=(
                                        6 if src_fps >= 45.0 else
                                        4 if args.scale < 0.75 else 1
                                    ),
                                )
                                track.remember_impact_background(aligned, params)
                                # Context the acquisition was made in. A chain
                                # of three blobs means something very different
                                # in a still frame than in one where wind or a
                                # camera move is lighting up hundreds, so the
                                # report carries the conditions alongside the
                                # path.
                                track.acquisition = {
                                    "candidates": len(raw_candidates),
                                    "high_signal": high_signal_count,
                                    "adaptive_threshold": int(adaptive),
                                    "residual_fraction": residual_fraction,
                                    "changed_fraction": float(changed_fraction),
                                    "cluttered": bool(cluttered),
                                    "camera_shift_px": round(camera_shift, 3),
                                    "observations": len(observations),
                                }
                                audit({"event": "track_start",
                                       "frame": frame_idx,
                                       "cluttered": bool(cluttered),
                                       "track": audit_track(track)})
                                print(f"track confirmed at frame {frame_idx} "
                                      f"from {len(observations)} observations "
                                      f"v={np.hypot(*track.velocity):.1f} "
                                      f"path={[(round(o.cx), round(o.cy), round(o.aspect, 1), round(o.motion_strength, 1), round(o.motion_fraction, 2)) for o in observations]}")

                    while pending_flights and \
                            pending_flights[0]["seed_frame"] < frame_idx:
                        pending_flights.pop(0)  # seeded on a cut: lost
                    if pending_flights and not hard_cut and \
                            pending_flights[0]["seed_frame"] == frame_idx:
                        flight = pending_flights.pop(0)
                        if track is not None:
                            # A new flight ends the last one's wait for its
                            # landing: one track can no longer hide the next.
                            finder_track = getattr(track, "from_finder", False)
                            emitted = (finder_track or credible_flight(
                                track, min_flight_speed, required_flight)) and \
                                not after_landing(track.history, track.start_frame)
                            audit({"event": "track_end", "frame": frame_idx,
                                   "landed": False, "shot": bool(emitted),
                                   "failure": None if emitted else "next_flight",
                                   "track": audit_track(track)})
                            if emitted:
                                shot = ShotResult(
                                    len(completed) + 1, track, frame_idx,
                                    gray.shape, False, scene,
                                    found_by=("trajectory" if finder_track
                                              else "flight"),
                                )
                                completed.append(shot)
                                print(f"shot {shot.shot_id}: estimated landing "
                                      f"({shot.landing[0]:.1f}, "
                                      f"{shot.landing[1]:.1f}), the next "
                                      f"flight began")
                            background = gray.astype(np.float32)
                        observations = []
                        for point_frame, cand in flight["points"][:flight["seed"]]:
                            observation = Observation(point_frame, cand)
                            for matrix_frame, recent in recent_matrices:
                                if point_frame < matrix_frame <= frame_idx and \
                                        recent is not None:
                                    observation = observation.transformed(recent)
                            observations.append(observation)
                        track = Track.from_observations(
                            observations,
                            allow_frame_holds=src_fps >= 45.0,
                            max_recoveries=(6 if src_fps >= 45.0 else
                                            4 if args.scale < 0.75 else 1),
                        )
                        track.from_finder = True
                        track.finder_points = dict(flight["points"][flight["seed"]:])
                        track.remember_impact_background(aligned, params)
                        track.acquisition = {
                            "candidates": len(raw_candidates),
                            "high_signal": high_signal_count,
                            "adaptive_threshold": int(adaptive),
                            "residual_fraction": residual_fraction,
                            "changed_fraction": float(changed_fraction),
                            "cluttered": bool(cluttered),
                            "camera_shift_px": round(camera_shift, 3),
                            "observations": len(flight["points"]),
                            "finder_score": flight["score"],
                            "heard": bool(flight["heard"]),
                        }
                        audit({"event": "track_start", "frame": frame_idx,
                               "cluttered": bool(cluttered),
                               "track": audit_track(track)})
                        print(f"track from the trajectory finder at frame "
                              f"{frame_idx}: {len(flight['points'])} points, "
                              f"score {flight['score']}")

                    for search, landing in landing_watch.step(
                            frame_idx, gray, residual, pair_diff, adaptive,
                            disturbed):
                        if not credible_flight(search, min_flight_speed,
                                               required_flight, landed=True):
                            audit({"event": "landing_watch_end",
                                   "frame": frame_idx, "shot": False,
                                   "failure": credible_flight_failure(
                                       search, min_flight_speed,
                                       required_flight, landed=True),
                                   "track": audit_track(search)})
                            continue
                        if already_reported(completed, search, landing, scene,
                                            src_fps, params):
                            audit({"event": "landing_watch_end",
                                   "frame": frame_idx, "shot": False,
                                   "failure": "already_reported",
                                   "track": audit_track(search)})
                            continue
                        audit({"event": "landing_watch_end",
                               "frame": frame_idx, "shot": True,
                               "failure": None, "track": audit_track(search)})
                        shot = ShotResult(
                            len(completed) + 1, search, frame_idx, gray.shape,
                            True, scene, landing=landing, found_by="landing",
                        )
                        completed.append(shot)
                        print(f"shot {shot.shot_id}: {shot.confidence} "
                              f"landing ({shot.landing[0]:.1f}, "
                              f"{shot.landing[1]:.1f}) found by its landing")
                        if track is None:
                            acquirer.clear()
                            landing_watch.acquirer.clear()
                            background = gray.astype(np.float32)
                            cooldown = max(5, int(round(0.25 * src_fps)))

                    full_mask = np.zeros(gray.shape, np.uint8)
                    if search_roi is not None and mask.size > 1:
                        x, y, w, h = search_roi
                        mh, mw = mask.shape[:2]
                        full_mask[y:y + min(h, mh), x:x + min(w, mw)] = \
                            mask[:min(h, mh), :min(w, mw)]
                    elif mask.size == full_mask.size:
                        full_mask = mask

                    line = streak_direction(full_mask, best.box) if best else None

                    if track is None and not hard_cut:
                        forming_track = any(
                            len(hypothesis.observations) >= 2
                            for hypothesis in acquirer.hypotheses
                        )
                        if forming_track:
                            stable = np.zeros_like(gray, np.uint8)
                            stable[vy0:vy1, vx0:vx1] = (
                                residual[vy0:vy1, vx0:vx1] < adaptive
                            ).astype(np.uint8) * 255
                            cv2.accumulateWeighted(gray, background, 0.08,
                                                   mask=stable)
                        else:
                            # Refresh all pixels while idle so repeated affine
                            # warps cannot accumulate a ghost background.  A
                            # flying arrow occupies a different tiny region on
                            # each frame and is not integrated away in time.
                            cv2.accumulateWeighted(gray, background, 0.25)

                    if trace_file is not None:
                        strongest = sorted(
                            raw_candidates,
                            key=lambda c: (-c.strength, c.cx, c.cy),
                        )[:6]
                        trace({
                            "frame": frame_idx,
                            "matrix": (None if matrix is None else
                                       [round(float(v), 5)
                                        for v in np.ravel(matrix)]),
                            "adaptive": int(adaptive),
                            "changed": round(float(changed_fraction), 6),
                            "cut": bool(hard_cut),
                            "disturbed": bool(disturbed),
                            "candidates": len(raw_candidates),
                            "high": int(high_signal_count),
                            "cluttered": bool(cluttered),
                            "residual": round(float(residual_fraction), 6),
                            "top": [[round(float(c.cx), 2), round(float(c.cy), 2),
                                     round(float(c.area), 1),
                                     round(float(c.strength), 2)]
                                    for c in strongest],
                            "best": (None if best is None else
                                     [round(float(best.cx), 2),
                                      round(float(best.cy), 2)]),
                            "track": track_state(track),
                            "beam": len(acquirer.hypotheses),
                            "landing_searches": len(landing_watch.searches),
                            "shots": len(completed),
                            "scene": scene,
                        })

                    if audit_frame(frame_idx):
                        blobs, blob_count, motion, motion_count = audit_blobs(
                            residual, pair_diff, adaptive, params,
                            raw_candidates, search_roi, valid_bounds)
                        audit({
                            "frame": frame_idx,
                            "scene": scene,
                            "state": audit_state,
                            "cut": bool(hard_cut),
                            "disturbed": bool(disturbed),
                            "changed": round(float(changed_fraction), 5),
                            "adaptive": int(adaptive),
                            "cluttered": bool(cluttered),
                            "track": audit_track_before,
                            "blobs": blobs,
                            "blob_count": blob_count,
                            "motion": motion,
                            "motion_count": motion_count,
                            "beam": [[[o.frame, round(o.cx, 1), round(o.cy, 1)]
                                      for o in h.observations]
                                     for h in acquirer.hypotheses],
                        })

                    landing_watch.remember(frame_idx, gray)
                    prev_gray = gray

                if not args.headless:
                    view = (
                        frame, aligned,
                        cv2.convertScaleAbs(residual, alpha=args.gain), gray,
                        frame_idx / max(time.time() - t0, 1e-6),
                    )
                    target_dt = 100.0 / (
                        src_fps * max(rail.value("speed"), 1)
                    )
                    wait_ms = int(max(
                        1, (target_dt - (time.time() - frame_start)) * 1000
                    ))

                if writer is not None:
                    annotated = frame.copy()
                    draw_marks(
                        annotated, track, best, roi, locked, line,
                        panel_scale(frame.shape[1], PANEL_W), completed, scene,
                    )
                    writer.write(annotated)

                if (landings_path is not None and
                        any(shot.scene == scene for shot in completed)):
                    scene_frames[scene] = frame

                if args.max_frames and frame_idx >= args.max_frames:
                    break

        if args.headless:
            if processed_frame:
                continue
            break
        composite = render()
        if composite is None:
            continue

        cv2.imshow(win, composite)
        # waitKeyEx, not waitKey: the arrow keys carry codes above 0xFF that
        # the mask used for letters would fold onto unrelated ASCII.
        raw = cv2.waitKeyEx(wait_ms if not paused else 30)
        action = rail.consume_action()
        action_keys = {
            "back": ord("j"), "toggle_pause": ord(" "),
            "forward": ord("l"), "restart": ord("r"),
            "fullscreen": ord("f"), "next_view": ord("v"),
            "view_player": ord("1"),
            "view_previous": ord("2"), "view_residual": ord("3"),
            "view_gray": ord("4"), "view_grid": ord("5"),
        }
        if action in action_keys:
            raw = action_keys[action]
        if is_file and raw in SEEK_BACK_KEYS:
            seek(-SEEK_SECONDS)
            continue
        if is_file and raw in SEEK_FORWARD_KEYS:
            seek(SEEK_SECONDS)
            continue
        key = raw & 0xFF if 0 <= raw < 256 else 0
        if key == ord("q"):
            break
        if key == ord(" "):
            paused = not paused
        elif key == ord("f"):
            fullscreen = not fullscreen
            cv2.setWindowProperty(
                win, cv2.WND_PROP_FULLSCREEN,
                cv2.WINDOW_FULLSCREEN if fullscreen else cv2.WINDOW_NORMAL,
            )
            if not fullscreen:
                columns = 2 if view_mode == "grid" else 1
                cv2.resizeWindow(
                    win, columns * panel_w + RAIL_W, grid_h
                )
        elif key == ord("v"):
            view_order = ("player", "previous", "residual", "gray", "grid")
            current = "player" if view_mode == "original" else view_mode
            switch_view(view_order[(view_order.index(current) + 1) %
                                   len(view_order)])
        elif key in map(ord, "12345"):
            switch_view({
                ord("1"): "player", ord("2"): "previous",
                ord("3"): "residual", ord("4"): "gray", ord("5"): "grid",
            }[key])
        elif key == ord("."):
            step = True
        elif key == ord("j") and is_file:
            seek(-SEEK_SECONDS)
        elif key == ord("l") and is_file:
            seek(SEEK_SECONDS)
        elif key == ord("r") and is_file:
            cap.set(cv2.CAP_PROP_POS_FRAMES, 0)
            prev_gray = background = track = None
            completed.clear()
            scene_frames.clear()
            landings_saved = False
            landings_video = None
            acquirer.clear()
            landing_watch.clear()
            pending_flights[:] = all_flights
            recent_matrices.clear()
            locked = False
            ended = paused = False
            cooldown = frame_idx = scene = duplicates = 0
            roi = initial_roi
            manual_mode = roi is not None
            valid_bounds = valid_bounds_for(base_gray)
            acquisition_ready_frame = max(
                5, int(round(0.15 * src_fps))
            )
            t0 = time.time()
        elif key == ord("a"):
            manual_mode = not manual_mode
            if manual_mode:
                selection = cv2.selectROI(win, composite, showCrosshair=True)
                roi = composite_to_frame_roi(
                    selection, frame.shape, panel_w, view_mode,
                    player_min_h,
                )
                manual_mode = roi is not None
            else:
                roi = None
        elif key == ord("c") and best is not None:
            track = Track.from_observations(
                [Observation(frame_idx, best)],
                allow_frame_holds=src_fps >= 45.0,
                max_recoveries=(
                    6 if src_fps >= 45.0 else
                    4 if args.scale < 0.75 else 1
                ),
            )
            track.confirmed = True
            track.weak_acquisition = False
            track.remember_impact_background(aligned, params)
            acquirer.clear()
            locked = True
        elif key == ord("d"):
            track, locked, roi, manual_mode = None, False, None, False
            acquirer.clear()
            background = gray.astype(np.float32)
        elif key == ord("s"):
            path = Path(args.outdir) / f"frame_{frame_idx:06d}.png"
            cv2.imwrite(str(path), composite)
            print(f"saved {path}")

    finder_track = getattr(track, "from_finder", False)
    if track is not None and (finder_track or credible_flight(
            track, min_flight_speed, required_flight)) and \
            not after_landing(track.history, track.start_frame):
        shot = ShotResult(len(completed) + 1, track, frame_idx, probe.shape,
                          False, scene,
                          found_by="trajectory" if finder_track else "flight")
        completed.append(shot)
        if last_frame is not None:
            scene_frames[scene] = last_frame

    if (landings_path is not None and not landings_saved and
            (args.landings_output or completed or
             (args.max_frames and frame_idx >= args.max_frames))):
        save_landing_video()

    summary = {
        "source": str(args.source),
        "fps": round(float(src_fps), 6),
        "source_size": source_size,
        "working_size": [int(probe.shape[1]), int(probe.shape[0])],
        "scale": args.scale,
        "acquire": args.acquire,
        "frames_read": int(frame_idx),
        "duplicate_frames": int(duplicates),
        # Marks are drawn in the coordinate system of the scene that produced
        # them, so a cut retires them from the overlay while the report keeps
        # them. A surprising count here explains missing on-screen marks.
        "scenes": int(scene) + 1,
        "shots": [shot.as_dict(probe.shape, src_fps, args.scale)
                  for shot in completed],
    }
    if landings_video is not None:
        summary["landings_video"] = landings_video
    if args.report:
        report_path = Path(args.report)
        report_path.parent.mkdir(parents=True, exist_ok=True)
        report_path.write_text(json.dumps(summary, indent=2) + "\n")
        print(f"saved report {report_path}")
    if args.headless:
        print(json.dumps(summary, indent=2))

    cap.release()
    if trace_file is not None:
        trace_file.close()
    if audit_file is not None:
        audit_file.close()
    if writer is not None:
        writer.release()
    if not args.headless:
        cv2.destroyAllWindows()


if __name__ == "__main__":
    main()
