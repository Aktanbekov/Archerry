"""Landing evidence must survive tracking dropouts without inventing impact."""

import unittest

import cv2
import numpy as np

import motion_tracker as tracker


class ImpactDetectionTests(unittest.TestCase):
    def setUp(self):
        self.params = dict(tracker.DEFAULTS, search_px=100,
                           min_area=20, max_area=500)
        self.shape = (180, 260)
        self.background = np.full(self.shape, 100, np.uint8)

    def flight(self, speed=10.0):
        track = tracker.Track(90.0, 80.0, velocity=(speed, 0), frame_idx=10)
        track.history = [(90.0 - 2 * speed, 80.0),
                         (90.0 - speed, 80.0), (90.0, 80.0)]
        track.frame_history = [8, 9, 10]
        track.tip_history = [(x + 10.0, y) for x, y in track.history]
        track.last_measurement = track.history[-1]
        track.last_box = (80, 78, 20, 4)
        return track

    def shaft(self, start, end, strength=80):
        image = np.zeros(self.shape, np.uint8)
        cv2.line(image, (start, 80), (end, 80), strength, 2)
        return image

    def detect(self, track, frames, threshold=30):
        track.begin_impact_search(11)
        for frame in frames:
            track.coast()
            track.add_impact_residual(frame)
        return track.persistent_impact(threshold, self.params, self.shape)

    def test_faint_stationary_shaft_survives_tracking_level_threshold(self):
        landing = self.detect(self.flight(), [self.shaft(105, 120, 25)] * 5)
        self.assertIsNotNone(landing)
        np.testing.assert_allclose(landing, (120, 80), atol=3)

    def test_landed_shaft_body_can_remain_behind_last_leading_tip(self):
        landing = self.detect(self.flight(), [self.shaft(85, 103)] * 5)
        self.assertIsNotNone(landing)
        np.testing.assert_allclose(landing, (103, 80), atol=3)

    def test_compact_landing_requires_recent_prearrival_reference(self):
        compact = np.zeros(self.shape, np.uint8)
        cv2.circle(compact, (110, 80), 4, 80, -1)
        self.assertIsNone(self.detect(self.flight(), [compact] * 5))

        track = self.flight()
        track.remember_impact_background(self.background, self.params)
        difference, threshold = track.impact_difference(
            self.background + compact, np.zeros(self.shape, np.uint8), 30
        )
        landing = self.detect(track, [difference] * 5, threshold)
        self.assertIsNotNone(landing)
        np.testing.assert_allclose(landing, (110, 80), atol=1)

    def test_change_that_disappears_in_latest_frames_is_not_landing(self):
        visible = self.shaft(105, 120)
        absent = np.zeros(self.shape, np.uint8)
        self.assertIsNone(self.detect(self.flight(),
                                     [visible] * 3 + [absent] * 2))

    def test_arrow_that_keeps_moving_does_not_persist(self):
        frames = [self.shaft(105 + offset, 115 + offset)
                  for offset in (0, 12, 24, 36, 48)]
        self.assertIsNone(self.detect(self.flight(), frames))

    def test_overlapping_shaft_still_moving_is_not_a_landing(self):
        # Most shaft pixels overlap between frames, but the endpoint continues
        # moving: per-pixel persistence alone cannot establish that it stopped.
        frames = [self.shaft(100 + 2 * frame, 120 + 2 * frame)
                  for frame in range(5)]
        self.assertIsNone(self.detect(self.flight(), frames))

    def test_old_reference_arrow_disappearance_is_not_new_landing(self):
        track = self.flight(speed=3.0)
        for tip in (91, 94, 97):
            reference = self.background.copy()
            cv2.line(reference, (tip - 18, 80), (tip, 80), 180, 2)
            track.remember_impact_background(reference, self.params)
        difference, threshold = track.impact_difference(
            self.background, np.zeros(self.shape, np.uint8), 30
        )
        self.assertIsNone(self.detect(track, [difference] * 5, threshold))


class ImpactReferenceLifecycleTests(unittest.TestCase):
    def setUp(self):
        self.params = dict(tracker.DEFAULTS, search_px=20)
        self.gray = np.full((120, 160), 80, np.uint8)

    def test_fallback_is_used_until_a_recent_reference_exists(self):
        track = tracker.Track(60, 60, velocity=(5, 0), frame_idx=10)
        fallback = np.full(self.gray.shape, 35, np.uint8)
        residual, threshold = track.impact_difference(self.gray, fallback, 30)
        self.assertIs(residual, fallback)
        self.assertEqual(30, threshold)

    def test_reference_history_is_bounded_and_uses_prearrival_frame(self):
        track = tracker.Track(60, 60, velocity=(5, 0), frame_idx=10)
        for level in (80, 81, 82, 83):
            track.remember_impact_background(
                np.full(self.gray.shape, level, np.uint8), self.params
            )
        self.assertEqual(3, len(track.impact_references))
        residual, _ = track.impact_difference(
            np.full(self.gray.shape, 90, np.uint8),
            np.zeros(self.gray.shape, np.uint8), 30
        )
        self.assertEqual(9, int(residual[60, 60]))
        self.assertEqual(0, int(residual[0, 0]))

    def test_reference_stays_fixed_during_missing_frames(self):
        track = tracker.Track(60, 60, velocity=(5, 0), frame_idx=10)
        track.remember_impact_background(self.gray, self.params)
        original = track.impact_references[0]
        track.begin_impact_search(11)
        for _ in range(5):
            track.coast()
            residual, _ = track.impact_difference(
                self.gray + 10, np.zeros(self.gray.shape, np.uint8), 30
            )
            track.add_impact_residual(residual)
        self.assertIs(original, track.impact_references[0])
        self.assertEqual(10, int(residual[60, 60]))

    def test_reference_is_aligned_with_track_camera_motion(self):
        track = tracker.Track(60, 60, velocity=(5, 0), frame_idx=10)
        gray = np.arange(120 * 160, dtype=np.uint8).reshape(120, 160)
        track.remember_impact_background(gray, self.params)
        matrix = np.float64([[1, 0, 7], [0, 1, -3]])
        current = cv2.warpAffine(gray, matrix, (160, 120))
        track.apply_affine(matrix)
        residual, _ = track.impact_difference(
            current, np.zeros(self.gray.shape, np.uint8), 30
        )
        self.assertEqual(0, int(residual.sum()))
        self.assertEqual((67.0, 57.0), track.last_measurement)


if __name__ == "__main__":
    unittest.main()
