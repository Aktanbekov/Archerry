"""Regressions for faint-arrow recovery without following residual ghosts."""

import unittest

import cv2
import numpy as np

import motion_tracker as tracker


def moving_candidate(x, y=50, *, motion_strength=40, motion_fraction=0.5):
    contour = np.int32([
        [[x - 6, y - 2]], [[x + 6, y - 2]],
        [[x + 6, y + 2]], [[x - 6, y + 2]],
    ])
    candidate = tracker.Candidate(contour)
    candidate.strength = 100.0
    candidate.threshold = 20
    candidate.motion_strength = float(motion_strength)
    candidate.motion_fraction = float(motion_fraction)
    return candidate


def established_track():
    observations = [
        tracker.Observation(frame, moving_candidate(10 + 10 * frame))
        for frame in range(1, 6)
    ]
    return tracker.Track.from_observations(observations, max_recoveries=1)


class DeceleratingFlightTests(unittest.TestCase):
    """An arrow flying away from the camera slows in the image.

    These are the measured centroids from session05 frames 11866-11874. A
    quadratic fitted through that deceleration forecast the arrow would slow
    to ~10 px/frame and bend harder than it did; the arrow -- the strongest
    blob in the frame, carrying fresh pairwise motion -- then sat 12 px
    off-axis from a cross-track corridor 7.5 px wide and was rejected. Two
    such rejections spent the dropout budget and the track died 30 frames
    early, reporting its landing where it lost the arrow instead of where the
    arrow stopped.
    """

    HISTORY = [
        (996, 485), (960, 498), (936, 510), (916.2, 519.6),
        (893.8, 530.5), (878.0, 538.7), (863.7, 546.3), (854.0, 559.4),
    ]
    FIRST_FRAME = 11866
    NEXT_FRAME = 11874

    def flight(self):
        observations = [
            tracker.Observation(self.FIRST_FRAME + index,
                                moving_candidate(int(x), int(y)))
            for index, (x, y) in enumerate(self.HISTORY)
        ]
        return tracker.Track.from_observations(observations, max_recoveries=1)

    def test_arrow_is_kept_when_the_fit_over_predicts_deceleration(self):
        track = self.flight()
        # Where the arrow actually was on frame 11874.
        arrow = moving_candidate(832, 567, motion_strength=83,
                                 motion_fraction=0.52)
        reason = []
        self.assertTrue(
            track.measurement_is_flight(arrow, self.NEXT_FRAME, reason),
            f"the visible arrow was dropped by the {reason} gate",
        )

    def test_widening_does_not_admit_a_blob_off_the_path(self):
        track = self.flight()
        for label, (x, y) in (("below", (832, 640)),
                              ("beside", (869, 578)),
                              ("behind", (880, 545))):
            with self.subTest(label):
                reason = []
                self.assertFalse(
                    track.measurement_is_flight(
                        moving_candidate(x, y), self.NEXT_FRAME, reason),
                    "allowing for a disagreeing fit must not admit "
                    "every nearby blob",
                )
                self.assertTrue(reason, "a rejection must name its gate")


class FlightCandidateRecoveryTests(unittest.TestCase):
    def setUp(self):
        self.params = dict(tracker.DEFAULTS)
        self.params.update(thresh=55, min_area=200, max_area=1000)
        self.roi = (20, 20, 140, 60)
        self.residual = np.zeros((100, 180), dtype=np.uint8)
        self.pair_diff = np.zeros_like(self.residual)

    def recover(self):
        return tracker.find_flight_candidates(
            self.residual, self.pair_diff, self.params, self.roi,
            noise_threshold=12,
        )

    def test_faint_current_arrow_is_recovered_below_residual_threshold(self):
        # A small distant shaft remains visible in both difference images,
        # despite falling below the ordinary brightness and area settings.
        for image in (self.residual, self.pair_diff):
            cv2.line(image, (110, 50), (130, 50), 24, 3)
        ordinary, _ = tracker.find_candidates(
            self.residual, self.params, self.roi
        )
        self.assertEqual([], ordinary)

        candidates = self.recover()
        self.assertEqual(1, len(candidates))
        self.assertAlmostEqual(120, candidates[0].cx, delta=1)
        self.assertAlmostEqual(50, candidates[0].cy, delta=1)
        self.assertGreater(candidates[0].motion_fraction, 0.15)

    def test_old_arrow_ghost_cannot_replace_current_arrow(self):
        # Frame differencing contains both positions. Background interpolation
        # can also leave a weaker ghost at the departed position.
        cv2.line(self.residual, (60, 50), (80, 50), 24, 3)
        cv2.line(self.pair_diff, (60, 50), (80, 50), 90, 3)
        cv2.line(self.residual, (110, 50), (130, 50), 30, 3)
        cv2.line(self.pair_diff, (110, 50), (130, 50), 30, 3)

        candidates = self.recover()
        self.assertEqual(1, len(candidates))
        self.assertAlmostEqual(120, candidates[0].cx, delta=1)

    def test_pair_difference_without_current_foreground_is_not_an_arrow(self):
        cv2.line(self.pair_diff, (110, 50), (130, 50), 90, 3)
        self.assertEqual([], self.recover())

    def test_bright_static_texture_and_low_level_noise_are_rejected(self):
        self.residual.fill(7)
        self.pair_diff.fill(7)
        cv2.line(self.residual, (60, 50), (100, 50), 130, 3)
        self.assertEqual([], self.recover())

    def test_isolated_motion_speck_does_not_recover_a_track(self):
        self.residual[50, 120] = 50
        self.pair_diff[50, 120] = 50
        self.assertEqual([], self.recover())


class RepeatedFlightRecoveryTests(unittest.TestCase):
    def test_repeated_dropouts_recover_with_fresh_motion_on_trajectory(self):
        track = established_track()
        for frame in (7, 9, 11):
            track.coast()
            candidate = moving_candidate(10 + 10 * frame)
            self.assertTrue(
                tracker.candidate_continues_flight(track, candidate, frame),
                f"visible arrow should recover after dropout at frame {frame}",
            )
            track.correct(candidate, frame)
        self.assertEqual(3, track.recovery_count)
        self.assertEqual(11, track.last_frame)

    def test_exhausted_budget_requires_both_motion_strength_and_coverage(self):
        for strength, fraction in ((18, 0.5), (40, 0.1)):
            with self.subTest(strength=strength, fraction=fraction):
                track = established_track()
                track.coast()
                track.recovery_count = track.max_recoveries
                candidate = moving_candidate(
                    80, motion_strength=strength, motion_fraction=fraction
                )
                self.assertTrue(track.measurement_is_flight(candidate, 7))
                self.assertFalse(
                    tracker.candidate_continues_flight(track, candidate, 7)
                )

    def test_repeated_recovery_uses_tighter_corridor_than_ordinary_flight(self):
        track = established_track()
        track.coast()
        candidate = moving_candidate(88)
        self.assertTrue(track.measurement_is_flight(candidate, 7))
        self.assertTrue(tracker.candidate_continues_flight(track, candidate, 7))

        track.recovery_count = track.max_recoveries
        self.assertFalse(tracker.candidate_continues_flight(track, candidate, 7))

    def test_bright_static_artifact_cannot_exceed_recovery_budget(self):
        track = established_track()
        track.coast()
        track.recovery_count = track.max_recoveries
        candidate = moving_candidate(80, motion_strength=5, motion_fraction=0)
        self.assertTrue(track.measurement_is_flight(candidate, 7))
        self.assertFalse(tracker.candidate_continues_flight(track, candidate, 7))


if __name__ == "__main__":
    unittest.main()
