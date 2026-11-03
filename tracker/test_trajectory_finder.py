"""The trajectory finder on synthetic candidate caches."""

import contextlib
import io
import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import cv2
import numpy as np

import motion_tracker as mt
import trajectory_finder as tf


class FakeCache:
    """A candidate cache built from (frame, x, y, peak, area[, length, width])
    rows, every frame a picture frame of one scene, no camera motion."""

    def __init__(self, blobs, frames=90, fps=30.0):
        self.fps = fps
        self.meta = {"fps": fps}
        rows = sorted(blobs)
        numbers = np.arange(1, frames + 1)
        counts = np.array([sum(1 for b in rows if b[0] == f) for f in numbers])
        starts = np.concatenate([[0], np.cumsum(counts)[:-1]])
        self.frames = {
            "frame": numbers, "time_s": (numbers - 1) / fps,
            "first": numbers == 1, "duplicate": np.zeros(frames, bool),
            "hard_cut": np.zeros(frames, bool),
            "scene": np.zeros(frames, np.int16),
            "blob_start": starts, "blob_count": counts,
        }
        self.matrix = np.tile(np.array([[1.0, 0, 0], [0, 1.0, 0]]), (frames, 1, 1))

        def column(i, default):
            return np.array([b[i] if len(b) > i else default for b in rows], float)

        self.blobs = {
            "frame": np.array([b[0] for b in rows], int),
            "cx": column(1, 0), "cy": column(2, 0),
            "peak": column(3, 90), "area": column(4, 60),
            "length": column(5, 10), "width": column(6, 6),
            "ghost": np.zeros(len(rows), bool),
        }


def flight(first_frame, start, steps, peak=95.0):
    """Blobs along a straight diagonal path with these per-frame steps."""
    x, y = start
    rows = [(first_frame, x, y, peak, 80)]
    for k, step in enumerate(steps, 1):
        x, y = x - step * 0.6, y + step * 0.8
        rows.append((first_frame + k, x, y, peak, 80))
    return rows


class TrajectoryFinderTest(unittest.TestCase):
    def shots(self, blobs, sounds=None):
        return tf.find(FakeCache(blobs), tf.PARAMS, sounds)

    def test_constant_speed_flight(self):
        shots = self.shots(flight(20, (900, 200), [90] * 6))
        self.assertEqual([20], [s["start_frame"] for s in shots])
        self.assertEqual(7, shots[0]["visible_points"])

    def test_flight_slowing_into_the_distance(self):
        # An arrow flying away from the camera: steps shrink frame by frame,
        # which a constant-velocity prediction loses after the first step.
        shots = self.shots(flight(20, (1000, 100), [230, 160, 110, 80, 55, 35]))
        self.assertEqual(1, len(shots))
        self.assertEqual(7, shots[0]["visible_points"])

    def test_jittering_scenery_is_not_a_flight(self):
        rng = np.random.default_rng(3)
        leaf = [(f, 400 + rng.normal(0, 2), 900 + rng.normal(0, 2), 95, 80)
                for f in range(2, 80)]
        self.assertEqual([], self.shots(leaf))

    def test_flight_does_not_hide_the_next_one(self):
        # Two flights 0.6 s apart: the first must not block the second, as
        # a live track did in the tracker.
        blobs = flight(20, (900, 200), [90] * 6) + flight(38, (950, 150), [100] * 6)
        self.assertEqual([20, 38], [s["start_frame"] for s in self.shots(blobs)])

    def test_landing_shake_is_not_a_new_shot(self):
        # The first flight ends at about (576, 632); a short wobble right
        # there 0.3 s later is the target shaking, not the next arrow.
        arrow = flight(20, (900, 200), [90] * 6)
        shake = [(38 + k, 560 - 25 * k, 640, 95, 80) for k in range(4)]
        self.assertEqual([20], [s["start_frame"] for s in self.shots(arrow + shake)])
        unsettled = tf.find(FakeCache(arrow + shake),
                            dict(tf.PARAMS, settle_s=-1.0))
        self.assertEqual([20, 38], [s["start_frame"] for s in unsettled])

    def test_flight_does_not_grow_into_the_impact_shake(self):
        # 0908-4: after the impact the backstop shakes and every frame fills
        # with blobs, one of them right on the arrow's line.
        arrow = flight(20, (900, 200), [90] * 3)
        rng = np.random.default_rng(7)
        shake = [(f, rng.uniform(100, 1000), rng.uniform(100, 1800), 30, 40)
                 for f in range(24, 30) for _ in range(120)]
        on_line = [(25, 738.0, 416.0, 95, 80)]
        shots = self.shots(arrow + shake + on_line)
        self.assertEqual([20], [s["start_frame"] for s in shots])
        self.assertEqual(23, shots[0]["end_frame"])

    def test_flight_through_scenery_is_still_found(self):
        rng = np.random.default_rng(5)
        leaves = [(f, x + rng.normal(0, 1.5), y + rng.normal(0, 1.5), 60, 40)
                  for f in range(2, 80) for x, y in ((300, 700), (700, 500))]
        shots = self.shots(leaves + flight(30, (900, 200), [120, 100, 85, 70, 60]))
        self.assertEqual([30], [s["start_frame"] for s in shots])

    def test_a_busy_frame_seeds_from_its_strongest_blobs_only(self):
        # A hand-held walk through brush (IMG_0066) fills every frame with
        # hundreds of seedable blobs; trying every triplet of them took more
        # memory than a phone has. An arrow stronger than the clutter still
        # seeds.
        rng = np.random.default_rng(11)
        clutter = [(f, x, y, 50.0, 60) for f in range(18, 30)
                   for x, y in rng.uniform([0, 0], [1080, 1920], (150, 2))]
        arrow = flight(20, (900, 200), [90] * 6)
        cache = FakeCache(arrow + clutter)
        cache.params = tf.PARAMS
        seg = tf.Segment(cache, np.arange(1, 90))
        self.assertEqual(tf.PARAMS["seed_max"], max(int(s.sum()) for s in seg.seedable))
        arrow_seedable = [bool(seg.seedable[k][i]) for k, idx in enumerate(seg.index)
                          for i, b in enumerate(idx) if cache.blobs["peak"][b] == 95]
        self.assertEqual([True] * 7, arrow_seedable)
        # This much clutter lends the flight a point or two of its own.
        self.assertEqual([20], [s["start_frame"] for s in self.shots(arrow + clutter)])

    def test_faint_short_chain_needs_a_heard_release_once_releases_are_heard(self):
        strong = flight(10, (900, 200), [90] * 9)
        faint = flight(60, (900, 300), [80] * 5, peak=55.0)
        heard_both = self.shots(strong + faint, sounds=[0.2, 1.9])
        heard_first = self.shots(strong + faint, sounds=[0.2])
        self.assertEqual([10, 60], [s["start_frame"] for s in heard_both])
        self.assertEqual([10], [s["start_frame"] for s in heard_first])


def write_clip(path, frames):
    writer = cv2.VideoWriter(str(path), cv2.VideoWriter_fourcc(*"mp4v"),
                             30.0, (96, 64))
    for i in range(frames):
        frame = np.full((64, 96, 3), 40, np.uint8)
        cv2.circle(frame, (10 + 3 * i % 80, 32), 3, (255, 255, 255), -1)
        writer.write(frame)
    writer.release()


class TrackerAcquisitionTest(unittest.TestCase):
    """Which acquisition motion_tracker.py picks, and which cache it trusts."""

    def acquisition(self, *extra):
        with tempfile.TemporaryDirectory() as directory:
            clip = Path(directory) / "clip.mp4"
            report = Path(directory) / "report.json"
            write_clip(clip, 20)
            with mock.patch("sys.argv", [
                "motion_tracker.py", "--source", str(clip), "--headless",
                "--report", str(report),
                "--candidates", str(clip.with_suffix(".npz")), *extra,
            ]), contextlib.redirect_stdout(io.StringIO()):
                mt.main()
            return json.loads(report.read_text())["acquire"]

    def test_a_video_file_gets_the_finder(self):
        self.assertEqual("trajectory", self.acquisition())

    def test_a_scaled_run_gets_the_beam(self):
        # The candidate cache is built at full resolution.
        self.assertEqual("beam", self.acquisition("--scale", "0.5"))

    def test_the_beam_can_still_be_asked_for(self):
        self.assertEqual("beam", self.acquisition("--acquire", "beam"))

    def test_a_cache_of_another_clip_with_the_same_name_is_refused(self):
        with tempfile.TemporaryDirectory() as directory:
            first, second = Path(directory) / "a", Path(directory) / "b"
            first.mkdir()
            second.mkdir()
            write_clip(first / "clip.mp4", 20)
            write_clip(second / "clip.mp4", 40)
            cache = Path(directory) / "clip_candidates.npz"
            with contextlib.redirect_stdout(io.StringIO()):
                mt.finder_flights(first / "clip.mp4", cache)
                with self.assertRaises(SystemExit):
                    mt.finder_flights(second / "clip.mp4", cache)


if __name__ == "__main__":
    unittest.main()
