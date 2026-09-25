"""Phone recordings and uploads must be tracked accurately and reported fully.

Covers what differs between a clip recorded in-app and one picked from the
library: variable frame rate timestamps, landing precision on a target face,
the cost of analysing large frames, and a report that always appears so a
caller waiting on it can stop waiting.
"""

import json
import tempfile
import unittest
from pathlib import Path

import cv2
import numpy as np

import motion_tracker as tracker


def textured(shape, seed=3):
    rng = np.random.default_rng(seed)
    h, w = shape
    noise = rng.standard_normal((h // 8 + 1, w // 8 + 1)).astype(np.float32)
    noise = cv2.resize(noise, (w, h), interpolation=cv2.INTER_CUBIC)
    image = 120 + 35 * noise / max(1e-6, float(noise.std()))
    return np.clip(image, 0, 255).astype(np.uint8)


def reference_line_support(image, p1, p2, threshold, thickness=3):
    """The original full-frame implementation, kept as the specification."""
    sample = np.zeros(image.shape[:2], np.uint8)
    cv2.line(sample, tuple(np.int32(p1)), tuple(np.int32(p2)), 255,
             max(1, int(thickness)))
    values = image[sample != 0]
    if not values.size:
        return 0.0, 0.0
    return (float(np.mean(values >= threshold)),
            float(np.percentile(values, 85)))


class LineSupportTests(unittest.TestCase):
    def test_cropped_rasterisation_matches_full_frame(self):
        rng = np.random.default_rng(7)
        image = rng.integers(0, 255, (240, 320), dtype=np.uint8)
        for _ in range(200):
            p1 = rng.uniform(-10, 330, 2).astype(np.float32)
            p2 = rng.uniform(-10, 330, 2).astype(np.float32)
            thickness = int(rng.integers(1, 6))
            self.assertEqual(
                reference_line_support(image, p1, p2, 100, thickness),
                tracker.Track._line_support(image, p1, p2, 100, thickness),
            )


class StabiliserTests(unittest.TestCase):
    def test_downscaled_corner_search_recovers_camera_motion(self):
        previous = textured((1920, 1080))
        shift = np.float64([[1, 0, 3.4], [0, 1, -2.1]])
        current = cv2.warpAffine(previous, shift, (1080, 1920),
                                 borderMode=cv2.BORDER_REFLECT)
        matrix, quality = tracker.Stabiliser(max_corners=300).estimate(
            previous, current
        )
        self.assertIsNotNone(matrix)
        np.testing.assert_allclose(matrix[:, 2], (3.4, -2.1), atol=0.15)
        np.testing.assert_allclose(matrix[:, :2], np.eye(2), atol=0.002)
        self.assertGreater(quality["inliers"], 50)

    def test_small_frames_use_full_resolution_corners(self):
        stabiliser = tracker.Stabiliser()
        points = stabiliser._features(textured((480, 360)))
        self.assertIsNotNone(points)
        self.assertEqual(np.float32, points.dtype)


class LandingPrecisionTests(unittest.TestCase):
    """Ring edges that touch the embedded shaft must not move the landing."""

    def shaft_with_ring_edge(self):
        image = np.zeros((240, 240), np.uint8)
        # The shaft flew up the image and its tip is at (120, 100).
        cv2.line(image, (120, 100), (120, 150), 90, 3)
        # A faint arc of target-ring edge, left over after camera warps,
        # touching the tip and continuing past it.
        cv2.ellipse(image, (95, 110), (28, 28), 0, 200, 380, 22, 2)
        return image

    def test_shaft_tip_ignores_faint_attached_ring_edge(self):
        image = self.shaft_with_ring_edge()
        params = dict(tracker.DEFAULTS, thresh=12, min_area=10,
                      max_area=5000, min_aspect=10, max_aspect=200)
        candidates, _ = tracker.find_candidates(image, params)
        shaft = max(candidates, key=lambda c: c.area)
        direction = np.float32([0.0, -1.0])
        blob_tip = np.float32(shaft.tip(direction))
        self.assertGreater(np.linalg.norm(blob_tip - (120, 100)), 8.0)
        tip = tracker.Track._shaft_tip(image, shaft, direction, 12)
        np.testing.assert_allclose(tip, (120, 100), atol=2.0)

    def test_shaft_end_stops_where_the_bright_shaft_stops(self):
        image = np.zeros((200, 200), np.uint8)
        cv2.line(image, (40, 100), (100, 100), 90, 3)
        cv2.line(image, (101, 100), (140, 100), 20, 3)   # faint continuation
        free = (40.0, 100.0)
        for hough_pivot in ((135.0, 100.0), (92.0, 100.0)):
            end = tracker.Track._shaft_end(image, hough_pivot, free, 12)
            np.testing.assert_allclose(end, (100, 100), atol=1.5)

    def test_shaft_end_does_not_jump_a_gap_to_a_separate_edge(self):
        image = np.zeros((200, 200), np.uint8)
        cv2.line(image, (40, 100), (100, 100), 90, 3)
        cv2.line(image, (110, 100), (130, 100), 90, 3)   # separate edge
        end = tracker.Track._shaft_end(image, (100.0, 100.0), (40.0, 100.0),
                                       12)
        # A 3 px cv2.line has round caps reaching 2 px past its endpoint.
        np.testing.assert_allclose(end, (100, 100), atol=2.5)


class TimestampTests(unittest.TestCase):
    def test_variable_frame_rate_times_are_relative_to_first_frame(self):
        times = tracker._relative_frame_times(
            {1: 5.0, 2: 5.033, 3: 5.1, 4: 5.12}, 30.0
        )
        np.testing.assert_allclose(
            [times[f] for f in (1, 2, 3, 4)], (0.0, 0.033, 0.1, 0.12),
            atol=1e-9,
        )

    def test_clock_that_does_not_advance_falls_back_to_nominal(self):
        self.assertIsNone(tracker._relative_frame_times({1: 0, 2: 0, 3: 0}, 30))
        self.assertIsNone(
            tracker._relative_frame_times({1: 0.0, 2: 0.1, 3: 0.05}, 30)
        )
        self.assertIsNone(tracker._relative_frame_times({1: 0.0}, 30))

    def test_report_seconds_use_frame_times(self):
        track = tracker.Track(80.0, 100.0, velocity=(10.0, 0.0), frame_idx=4)
        track.history = [(60.0, 100.0), (70.0, 100.0), (80.0, 100.0)]
        track.frame_history = [2, 3, 4]
        track.tip_history = list(track.history)
        track.start_frame = 2
        result = tracker.ShotResult(1, track, 6, (200, 200), False, 0)
        times = {f: 0.05 * (f - 1) for f in range(1, 7)}
        report = result.as_dict((200, 200), fps=30.0, frame_times=times)
        self.assertEqual(0.05, report["start_seconds"])
        self.assertEqual(0.2, report["impact_seconds"])
        self.assertEqual([0.05, 0.1, 0.15], report["path_seconds"])
        nominal = result.as_dict((200, 200), fps=30.0)
        self.assertEqual(round(4 / 30.0, 4), nominal["impact_seconds"])


def render_shot_clip(path, size=(720, 1280), fps=30.0, seconds=2.6,
                     shot_at=0.8, flight=0.35):
    """A handheld phone clip: one arrow flies into a target and stays."""
    w, h = size
    pad = 40
    rng = np.random.default_rng(11)
    world = cv2.cvtColor(textured((h + 2 * pad, w + 2 * pad), seed=5),
                         cv2.COLOR_GRAY2BGR)
    s = w / 1080.0
    target = (int(0.52 * w) + pad, int(0.42 * h) + pad)
    for i, colour in enumerate(((240, 240, 240), (30, 30, 30),
                                (200, 120, 40), (40, 40, 220),
                                (40, 220, 240))):
        cv2.circle(world, target, int(130 * s * (1 - i / 5.0)), colour, -1,
                   cv2.LINE_AA)
    start = np.float64([0.62 * w + pad, 0.97 * h + pad])
    land = np.float64([target[0] - 40 * s, target[1] + 25 * s])
    first = int(round(shot_at * fps))
    frames_in_flight = int(round(flight * fps))
    writer = cv2.VideoWriter(str(path), cv2.VideoWriter_fourcc(*"mp4v"), fps,
                             (w, h))
    cam = np.zeros(2)
    ease = lambda u: 1.0 - (1.0 - u) ** 1.8
    landed = None
    for i in range(int(round(seconds * fps))):
        image = world.copy()
        j = i - first
        if 0 <= j < frames_in_flight:
            u0, u1 = j / frames_in_flight, (j + 1) / frames_in_flight
            p0 = start + (land - start) * ease(u0)
            p1 = start + (land - start) * ease(u1)
            size = 1.0 - 0.7 * ease(u1)
            unit = (p1 - p0) / np.linalg.norm(p1 - p0)
            tail = p1 - unit * 90 * size * s - 0.5 * (p1 - p0)
            cv2.line(image, tuple(map(int, tail)), tuple(map(int, p1)),
                     (20, 20, 20), max(2, int(round(6 * size * s))),
                     cv2.LINE_AA)
            if j == frames_in_flight - 1:
                landed = (land, -unit)
        elif landed is not None:
            point, back = landed
            cv2.line(image, tuple(map(int, point)),
                     tuple(map(int, point + 34 * s * back)), (25, 25, 25),
                     max(2, int(4 * s)), cv2.LINE_AA)
        cam = 0.9 * (cam + rng.normal(0, 0.8, 2))
        view = cv2.warpAffine(
            image, np.float32([[1, 0, cam[0] - pad], [0, 1, cam[1] - pad]]),
            (w, h), borderMode=cv2.BORDER_REFLECT,
        )
        noise = rng.normal(0, 2.0, view.shape)
        writer.write(np.clip(view + noise, 0, 255).astype(np.uint8))
    writer.release()
    return (land[0] - pad, land[1] - pad), (first + frames_in_flight) / fps


class EndToEndTests(unittest.TestCase):
    def test_recorded_clip_reports_accurate_landing(self):
        with tempfile.TemporaryDirectory() as tmp:
            clip = Path(tmp) / "recorded.mp4"
            report_path = Path(tmp) / "report.json"
            landing, impact_seconds = render_shot_clip(clip)
            tracker.main(["--source", str(clip), "--headless",
                          "--report", str(report_path)])
            report = json.loads(report_path.read_text())
        self.assertEqual("ok", report["status"])
        self.assertEqual("container", report["timestamps"])
        self.assertEqual([720, 1280], report["source_size"])
        self.assertEqual([], report["warnings"])
        self.assertEqual(1, len(report["shots"]))
        shot = report["shots"][0]
        self.assertEqual("persistent", shot["confidence"])
        self.assertLess(np.hypot(shot["landing_source_px"][0] - landing[0],
                                 shot["landing_source_px"][1] - landing[1]),
                        6.0)
        self.assertLess(abs(shot["impact_seconds"] - impact_seconds), 0.1)
        self.assertEqual(len(shot["path_frames"]), len(shot["path_seconds"]))

    def test_unreadable_source_still_writes_a_report(self):
        with tempfile.TemporaryDirectory() as tmp:
            clip = Path(tmp) / "unfinished.mov"
            # A recording that is still being written has no moov atom yet.
            clip.write_bytes(b"\x00\x00\x00\x18ftypqt  " + bytes(4000))
            report_path = Path(tmp) / "report.json"
            with self.assertRaises(SystemExit):
                tracker.main(["--source", str(clip), "--headless",
                              "--report", str(report_path)])
            report = json.loads(report_path.read_text())
            leftovers = [p.name for p in Path(tmp).iterdir()
                         if p.name.endswith(".tmp")]
        self.assertEqual("error", report["status"])
        self.assertIn("could not open source", report["error"])
        self.assertEqual([], report["shots"])
        self.assertEqual([], leftovers)

    def test_low_resolution_source_is_flagged(self):
        with tempfile.TemporaryDirectory() as tmp:
            clip = Path(tmp) / "low.mp4"
            render_shot_clip(clip, size=(360, 640), seconds=1.0)
            report_path = Path(tmp) / "report.json"
            tracker.main(["--source", str(clip), "--headless",
                          "--report", str(report_path)])
            report = json.loads(report_path.read_text())
        self.assertEqual(1, len(report["warnings"]))
        self.assertTrue(report["warnings"][0].startswith("low_resolution"))


if __name__ == "__main__":
    unittest.main()
