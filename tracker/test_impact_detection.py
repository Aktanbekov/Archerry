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


class WobbleImpactTests(unittest.TestCase):
    def setUp(self):
        self.params = dict(tracker.DEFAULTS, search_px=100,
                           min_area=20, max_area=500)
        self.shape = (180, 260)

    def flight(self):
        track = tracker.Track(90.0, 80.0, velocity=(10.0, 0.0), frame_idx=10)
        track.history = [(70.0, 80.0), (80.0, 80.0), (90.0, 80.0)]
        track.tip_history = [(80.0, 80.0), (90.0, 80.0), (100.0, 80.0)]
        track.frame_history = [8, 9, 10]
        track.last_measurement = track.history[-1]
        track.peak_speed = 10.0
        track.begin_impact_search(11)
        return track

    def line(self, free, pivot):
        image = np.zeros(self.shape, np.uint8)
        cv2.line(image, free, pivot, 90, 3)
        return image

    def test_swinging_shaft_with_fixed_pivot_confirms_landing(self):
        track = self.flight()
        pivot = (120, 80)
        landing = None
        for frame, free in zip((12, 14, 16, 18),
                               ((15, 45), (10, 62), (8, 96), (20, 116))):
            difference = self.line(free, pivot)
            landing = track.observe_impact_wobble(
                difference, difference, 30, self.params, frame
            )
        self.assertTrue(track.wobble_confirmed)
        self.assertIsNotNone(landing)
        np.testing.assert_allclose(landing, pivot, atol=4)

    def test_resampled_short_shaft_with_fixed_pivot_confirms_landing(self):
        """A visible shaft need not be almost as long as the search radius."""
        track = self.flight()
        pivot = (120, 80)
        landing = None
        for frame, free in zip((12, 14, 16, 18),
                               ((44, 55), (40, 70), (40, 90), (45, 107))):
            difference = self.line(free, pivot)
            landing = track.observe_impact_wobble(
                difference, difference, 30, self.params, frame
            )
        self.assertTrue(track.wobble_confirmed)
        self.assertIsNotNone(landing)
        np.testing.assert_allclose(landing, pivot, atol=6)

    def test_static_edge_is_not_wobble(self):
        track = self.flight()
        difference = self.line((40, 60), (120, 80))
        for frame in (12, 14, 16, 18):
            landing = track.observe_impact_wobble(
                difference, difference, 30, self.params, frame
            )
        self.assertIsNone(landing)
        self.assertFalse(track.wobble_confirmed)

    def test_translating_line_without_fixed_endpoint_is_not_wobble(self):
        track = self.flight()
        landing = None
        for frame, offset in zip((12, 14, 16, 18), (0, 8, 16, 24)):
            difference = self.line((38 + offset, 60), (112 + offset, 80))
            landing = track.observe_impact_wobble(
                difference, difference, 30, self.params, frame
            )
        self.assertIsNone(landing)
        self.assertFalse(track.wobble_confirmed)

    def test_wobble_supplies_evidence_for_short_visible_flight(self):
        track = self.flight()
        self.assertFalse(tracker.credible_flight(track, 5.0))
        track.wobble_confirmed = True
        self.assertTrue(tracker.credible_flight(track, 5.0))

    def test_confirmed_landing_supplies_evidence_for_short_flight(self):
        """A landing seen on the ground is worth as much as a long flight."""
        track = self.flight()
        self.assertFalse(tracker.credible_flight(track, 5.0))
        self.assertTrue(tracker.credible_flight(track, 5.0, landed=True))


class FlightEvidenceTests(unittest.TestCase):
    def test_required_flight_is_a_duration_not_a_frame_count(self):
        """The same arrow must clear the bar at 30fps and at 240fps."""
        self.assertEqual(4, tracker.flight_frames_required(24))
        self.assertEqual(5, tracker.flight_frames_required(30))
        self.assertEqual(7, tracker.flight_frames_required(60))
        self.assertEqual(7, tracker.flight_frames_required(240))

    def test_a_long_flight_outweighs_a_faint_acquisition(self):
        """One dim blob among the first three does not condemn the flight."""
        track = tracker.Track(10.0, 10.0, velocity=(30.0, 0.0), frame_idx=1)
        track.history = [(30.0 * i, 10.0) for i in range(6)]
        track.frame_history = [1, 2, 3, 5, 7, 9]
        track.peak_speed = 30.0
        track.weak_acquisition = True
        # Nine frames of flight clears the raised bar; five would not.
        self.assertTrue(tracker.credible_flight(track, 5.0, required=5))
        track.frame_history = [1, 2, 3, 4, 5, 6]
        self.assertFalse(tracker.credible_flight(track, 5.0, required=5))

    def test_short_unconfirmed_flight_is_not_a_shot(self):
        """Without a landing, three linear blobs remain merely three blobs."""
        track = tracker.Track(10.0, 10.0, velocity=(30.0, 0.0), frame_idx=1)
        track.history = [(10.0, 10.0), (40.0, 10.0), (70.0, 10.0)]
        track.frame_history = [1, 2, 3]
        track.peak_speed = 30.0
        self.assertFalse(tracker.credible_flight(track, 5.0, required=5))
        self.assertTrue(
            tracker.credible_flight(track, 5.0, required=5, landed=True)
        )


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

    def test_reference_keeps_room_for_a_shaft_rotating_around_impact(self):
        track = tracker.Track(60, 60, velocity=(5, 0), frame_idx=10)
        track.remember_impact_background(self.gray, self.params)
        self.assertEqual((20, 20, 101, 101),
                         track.impact_references[0].bounds)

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


class StableLandingTests(unittest.TestCase):
    """A landing must be found repeatedly before it counts as confirmed."""

    def setUp(self):
        self.params = dict(tracker.DEFAULTS, search_px=100)
        self.track = tracker.Track(10.0, 10.0, velocity=(5.0, 0.0), frame_idx=1)

    def test_single_proposal_is_not_a_landing(self):
        self.assertIsNone(
            self.track.stable_landing((80.0, 60.0), 10, self.params)
        )
        self.assertIsNone(
            self.track.stable_landing((80.0, 60.0), 11, self.params)
        )

    def test_repeated_agreeing_proposals_confirm(self):
        for frame, point in ((10, (80.0, 60.0)), (11, (81.0, 61.0))):
            self.assertIsNone(
                self.track.stable_landing(point, frame, self.params)
            )
        landing = self.track.stable_landing((80.5, 59.0), 12, self.params)
        self.assertIsNotNone(landing)
        self.assertAlmostEqual(80.5, landing[0], delta=2.0)
        self.assertAlmostEqual(60.0, landing[1], delta=2.0)

    def test_wandering_proposals_never_confirm(self):
        landing = None
        for frame, point in ((10, (80.0, 60.0)), (11, (140.0, 90.0)),
                             (12, (60.0, 200.0)), (13, (300.0, 30.0))):
            landing = self.track.stable_landing(point, frame, self.params)
        self.assertIsNone(landing)

    def test_a_gap_discards_stale_proposals(self):
        self.track.stable_landing((80.0, 60.0), 10, self.params)
        self.track.stable_landing((80.0, 60.0), 11, self.params)
        self.assertIsNone(
            self.track.stable_landing((80.0, 60.0), 30, self.params)
        )
