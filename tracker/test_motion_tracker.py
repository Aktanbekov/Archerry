"""Focused unit tests for the tracker geometry and trajectory primitives."""

import math
import unittest
from types import SimpleNamespace

import cv2
import numpy as np

import motion_tracker as tracker


def make_candidate(
    cx,
    cy,
    *,
    angle=0.0,
    length=12.0,
    area=36.0,
    aspect=3.0,
    strength=100.0,
    threshold=20,
    motion_strength=100.0,
    motion_fraction=0.5,
):
    """Return the candidate-shaped object needed by the pure tracker logic."""
    theta = math.radians(angle)
    half_axis = np.array(
        [math.cos(theta), math.sin(theta)], dtype=np.float32
    ) * (length / 2.0)
    center = np.array([cx, cy], dtype=np.float32)
    p1 = tuple(map(float, center - half_axis))
    p2 = tuple(map(float, center + half_axis))
    short_side = max(1, int(round(length / max(aspect, 1.0))))
    return SimpleNamespace(
        cx=float(cx),
        cy=float(cy),
        area=float(area),
        box=(
            int(round(cx - length / 2.0)),
            int(round(cy - short_side / 2.0)),
            max(1, int(round(length))),
            short_side,
        ),
        aspect=float(aspect),
        angle=float(angle),
        length=float(length),
        p1=p1,
        p2=p2,
        strength=float(strength),
        threshold=int(threshold),
        motion_strength=float(motion_strength),
        motion_fraction=float(motion_fraction),
    )


def assert_box_contains_points(testcase, box, points):
    x, y, width, height = box
    for px, py in points:
        testcase.assertLessEqual(x, px)
        testcase.assertLessEqual(y, py)
        testcase.assertGreaterEqual(x + width, px)
        testcase.assertGreaterEqual(y + height, py)


class RoiTests(unittest.TestCase):
    def test_disjoint_intersection_remains_an_explicit_empty_roi(self):
        # None means "unrestricted" to find_candidates, so a disjoint
        # intersection must use a zero-area ROI rather than collapsing to None.
        empty = tracker._intersect_rois(
            (0, 0, 12, 12),
            (40, 40, 12, 12),
        )
        self.assertIsNotNone(empty)
        self.assertEqual((0, 0), empty[2:])

        residual = np.zeros((80, 80), dtype=np.uint8)
        cv2.line(residual, (50, 50), (70, 50), 255, 3)
        params = {
            "thresh": 20,
            "min_area": 1,
            "max_area": 1000,
            "min_aspect": 10,
            "max_aspect": 200,
        }
        candidates, _ = tracker.find_candidates(residual, params, empty)
        self.assertEqual([], candidates)

    def test_parse_roi_scales_source_pixels_to_working_pixels(self):
        roi = tracker._parse_roi("20,10,40,30", 0.5, (100, 100, 3))
        self.assertEqual((10, 5, 20, 15), roi)

    def test_parse_roi_clips_negative_source_coordinates(self):
        roi = tracker._parse_roi("-10,-5,20,15", 1.0, (100, 100, 3))
        self.assertEqual((0, 0, 10, 10), roi)


class AffineBoundingBoxTests(unittest.TestCase):
    def setUp(self):
        self.original_box = (10, 20, 30, 10)
        self.corners = np.float32(
            [[10, 20], [40, 20], [10, 30], [40, 30]]
        ).reshape(-1, 1, 2)
        self.matrix = cv2.getRotationMatrix2D((0.0, 0.0), 45.0, 1.0)
        self.transformed_corners = cv2.transform(
            self.corners, self.matrix
        ).reshape(-1, 2)

    def test_track_rotation_bounds_all_four_box_corners(self):
        track = tracker.Track(25.0, 25.0, frame_idx=1)
        track.last_box = self.original_box
        track.apply_affine(self.matrix)
        assert_box_contains_points(self, track.last_box, self.transformed_corners)

    def test_observation_rotation_bounds_all_four_box_corners(self):
        candidate = make_candidate(25.0, 25.0)
        candidate.box = self.original_box
        observation = tracker.Observation(1, candidate)
        transformed = observation.transformed(self.matrix)
        assert_box_contains_points(
            self, transformed.box, self.transformed_corners
        )


class CandidateSelectionTests(unittest.TestCase):
    def test_untracked_ranking_prefers_candidate_signal_score(self):
        weaker = make_candidate(10, 10, strength=45, area=16, aspect=2)
        stronger = make_candidate(40, 40, strength=90, area=36, aspect=3)
        best = tracker.pick_best(
            [weaker, stronger], None, {"search_px": 20}, None
        )
        self.assertIs(stronger, best)

    def test_tracked_ranking_rejects_far_and_cross_axis_candidates(self):
        track = tracker.Track(0.0, 0.0, velocity=(10.0, 0.0), frame_idx=1)
        track.last_box = (0, 0, 12, 4)
        aligned = make_candidate(10, 1, angle=0)
        cross_axis = make_candidate(10, 0, angle=90, strength=255)
        outside_gate = make_candidate(80, 0, angle=0, strength=255)
        best = tracker.pick_best(
            [outside_gate, cross_axis, aligned],
            track,
            {"search_px": 20},
            pred=(10.0, 0.0),
        )
        self.assertIs(aligned, best)

    def test_tracking_can_skip_a_weak_nearer_blob_for_the_arrow(self):
        track = tracker.Track(0.0, 0.0, velocity=(10.0, 0.0), frame_idx=1)
        weak_nearer = make_candidate(
            10, 0, strength=22, threshold=20,
            motion_strength=5, motion_fraction=0.0,
        )
        arrow = make_candidate(
            12, 0, strength=80, threshold=20,
            motion_strength=50, motion_fraction=0.3,
        )
        ranked = tracker.rank_candidates(
            [arrow, weak_nearer], track, {"search_px": 30}, pred=(10, 0)
        )
        self.assertIs(weak_nearer, ranked[0])
        accepted = next(
            (candidate for candidate in ranked
             if tracker.candidate_continues_flight(track, candidate, 2)),
            None,
        )
        self.assertIs(arrow, accepted)

    def test_pairwise_motion_recovers_a_faint_arrow_not_static_residual(self):
        track = tracker.Track(0.0, 0.0, velocity=(10.0, 0.0), frame_idx=1)
        faint_arrow = make_candidate(
            10, 0, strength=22, threshold=20,
            motion_strength=24, motion_fraction=0.2,
        )
        static_residual = make_candidate(
            10, 0, strength=22, threshold=20,
            motion_strength=24, motion_fraction=0.0,
        )
        self.assertTrue(
            tracker.candidate_continues_flight(track, faint_arrow, 2)
        )
        self.assertFalse(
            tracker.candidate_continues_flight(track, static_residual, 2)
        )

    def test_recovery_budget_prevents_repeated_track_hijacks(self):
        track = tracker.Track(
            0.0, 0.0, velocity=(10.0, 0.0), frame_idx=1,
            max_recoveries=1,
        )
        track.misses = 1
        track.recovery_count = 1
        arrow_like_blob = make_candidate(
            20, 0, strength=100, threshold=20,
            motion_strength=5, motion_fraction=0,
        )
        self.assertFalse(
            tracker.candidate_continues_flight(track, arrow_like_blob, 3)
        )

    def test_high_fps_hold_uses_pair_motion_inside_radial_corridor(self):
        # Regression coordinates from output.mp4: interpolation makes the
        # centroid briefly lag the fitted tangent, despite strong pair motion.
        points = [
            (907.8, 463.5), (883.6, 475.0), (861.3, 487.3),
            (838.6, 500.7), (819.6, 512.5), (801.8, 524.2),
            (784.7, 536.1), (768.2, 549.4), (757.0, 557.2),
            (739.9, 571.9), (728.6, 577.7), (706.3, 595.8),
        ]
        track = tracker.Track(
            *points[-1], velocity=(-8.0, 14.0), frame_idx=1801,
            allow_frame_holds=True,
        )
        track.history = points
        track.tip_history = list(points)
        track.frame_history = list(range(1790, 1802))
        track.last_measurement = points[-1]
        track.last_frame = 1801
        track.peak_speed = 32.3
        held_arrow = make_candidate(
            699.5, 600.3, aspect=1.0, strength=45.2, threshold=21,
            motion_strength=50.6, motion_fraction=0.4,
        )
        self.assertTrue(track.measurement_is_flight(held_arrow, 1802))


class TrajectoryAcquirerTests(unittest.TestCase):
    def test_confirms_three_coherent_fast_observations(self):
        acquirer = tracker.TrajectoryAcquirer(max_hypotheses=12)
        shape = (200, 300)
        self.assertIsNone(
            acquirer.update([make_candidate(20, 30, angle=10)], 1, 5.0, shape)
        )
        self.assertIsNone(
            acquirer.update([make_candidate(30, 32, angle=10)], 2, 5.0, shape)
        )
        observations = acquirer.update(
            [make_candidate(40, 34, angle=10)], 3, 5.0, shape
        )
        self.assertIsNotNone(observations)
        self.assertEqual([1, 2, 3], [item.frame for item in observations])

    def test_clutter_raises_the_confirmation_bar(self):
        """A three-blob chain is not enough evidence in a noisy frame.

        Wind shaking a hillside puts hundreds of blobs on screen, and some
        trio of them lines up by luck alone. Asking for two more points is
        what separates that coincidence from an arrow, which stays visible.
        """
        shape = (200, 300)
        frames = [(20, 30), (30, 32), (40, 34), (50, 36), (60, 38)]

        strict = tracker.TrajectoryAcquirer(max_hypotheses=12)
        for index, (cx, cy) in enumerate(frames[:3], start=1):
            self.assertIsNone(
                strict.update([make_candidate(cx, cy, angle=10)], index, 5.0,
                              shape, min_observations=5),
                f"confirmed on only {index} observations under clutter",
            )

        relaxed = tracker.TrajectoryAcquirer(max_hypotheses=12)
        for index, (cx, cy) in enumerate(frames[:2], start=1):
            relaxed.update([make_candidate(cx, cy, angle=10)], index, 5.0, shape)
        self.assertIsNotNone(
            relaxed.update([make_candidate(40, 34, angle=10)], 3, 5.0, shape),
            "the same three observations must still confirm in a quiet frame",
        )

    def test_a_real_flight_still_confirms_under_clutter(self):
        """The higher bar must cost length, not the arrow itself."""
        acquirer = tracker.TrajectoryAcquirer(max_hypotheses=12)
        shape = (200, 300)
        observations = None
        for index, (cx, cy) in enumerate(
                [(20, 30), (30, 32), (40, 34), (50, 36), (60, 38)], start=1):
            observations = acquirer.update(
                [make_candidate(cx, cy, angle=10)], index, 5.0, shape,
                min_observations=5,
            )
        self.assertIsNotNone(observations)
        self.assertEqual([1, 2, 3, 4, 5], [item.frame for item in observations])

    def test_a_slow_long_range_flight_is_not_acquired(self):
        """A known limitation, recorded so a change to the floor is noticed.

        These are measured positions from session05 at 2:19, a shot at a
        distant backstop flying nearly away from the camera: it crawls at
        13-17 px/frame against a floor of 15, so no three consecutive
        observations clear it and the shot is never acquired, though the
        arrow is plainly visible and lands in frame.

        Lowering the floor does find it and costs seven real shots on
        session1 -- see the note beside ACQUIRE_SIGNAL_RATIO. If this test
        starts failing, the floor moved: re-measure both sessions before
        keeping the change.
        """
        shape = (1920, 1080)
        path = [(704, 1452), (711, 1477), (716, 1505), (720, 1539)]
        acquirer = tracker.TrajectoryAcquirer(max_hypotheses=24)
        confirmed = None
        for index, (cx, cy) in enumerate(path):
            confirmed = acquirer.update(
                [make_candidate(cx, cy, angle=80.0, strength=38.0,
                                threshold=23)],
                4212 + 2 * index, 15.0, shape,
            ) or confirmed
        self.assertIsNone(confirmed)
        # The same flight, one third slower a floor, is unambiguous.
        relaxed = tracker.TrajectoryAcquirer(max_hypotheses=24)
        confirmed = None
        for index, (cx, cy) in enumerate(path):
            confirmed = relaxed.update(
                [make_candidate(cx, cy, angle=80.0, strength=38.0,
                                threshold=23)],
                4212 + 2 * index, 9.75, shape,
            ) or confirmed
        self.assertIsNotNone(
            confirmed, "the speed floor is what rejects this flight")

    def test_a_row_of_static_blobs_is_not_a_flight(self):
        """Three stationary blobs must not be chained into one fast object.

        This is the wind-shaken guy rope in the sample footage: thresholding
        breaks one static vertical line into pieces, and picking a different
        piece on each frame draws a perfectly linear, perfectly fast path.
        """
        acquirer = tracker.TrajectoryAcquirer(max_hypotheses=12)
        shape = (2000, 1200)
        # All three pieces are present, in place, on every frame.
        row = [
            (655.0, 1841.0, 30.0),
            (655.0, 1750.0, 33.0),
            (655.0, 1680.0, 26.0),
        ]
        result = None
        for frame in (1, 2, 3, 4):
            result = acquirer.update(
                [make_candidate(x, y, angle=90, strength=s) for x, y, s in row],
                frame, 20.0, shape,
            )
        self.assertIsNone(result)

    def test_a_fading_ghost_does_not_block_a_real_flight(self):
        """The arrow's old position keeps a weak residual; that is not the arrow.

        Rejecting a step because *anything* remains behind would throw away
        every real flight, so only a signal comparable to the one previously
        measured there counts as "still occupied".
        """
        acquirer = tracker.TrajectoryAcquirer(max_hypotheses=12)
        shape = (2000, 1200)
        acquirer.update([make_candidate(190, 1241, angle=48, strength=53)],
                        1, 20.0, shape)
        acquirer.update(
            [make_candidate(282, 1389, angle=56, strength=33),
             make_candidate(186, 1236, angle=46, strength=19)],
            2, 20.0, shape,
        )
        observations = acquirer.update(
            [make_candidate(336, 1490, angle=62, strength=33)],
            3, 20.0, shape,
        )
        self.assertIsNotNone(observations)
        self.assertEqual([1, 2, 3], [item.frame for item in observations])

    def test_rejects_a_sharp_turn_and_slow_motion(self):
        shape = (200, 300)
        turning = tracker.TrajectoryAcquirer(max_hypotheses=12)
        turning.update([make_candidate(10, 10, angle=0)], 1, 5.0, shape)
        turning.update([make_candidate(20, 10, angle=0)], 2, 5.0, shape)
        result = turning.update(
            [make_candidate(20, 25, angle=90)], 3, 5.0, shape
        )
        self.assertIsNone(result)

        slow = tracker.TrajectoryAcquirer(max_hypotheses=12)
        slow.update([make_candidate(10, 50)], 1, 5.0, shape)
        slow.update([make_candidate(12, 50)], 2, 5.0, shape)
        result = slow.update([make_candidate(14, 50)], 3, 5.0, shape)
        self.assertIsNone(result)


class ShotResultTests(unittest.TestCase):
    def test_report_contains_frame_times_and_normalized_landing(self):
        track = tracker.Track(10.0, 20.0, velocity=(4.0, 0.0), frame_idx=12)
        track.history.append((20.0, 20.0))
        track.tip_history.append((20.0, 20.0))
        result = tracker.ShotResult(
            7,
            track,
            end_frame=30,
            frame_shape=(100, 200),
            persistent=True,
            scene=2,
            landing=(50.0, 25.0),
        )
        report = result.as_dict((100, 200), fps=20.0, scale=0.5)
        self.assertEqual(0.55, report["start_seconds"])
        self.assertEqual(0.6, report["impact_seconds"])
        self.assertEqual(1.45, report["confirmed_seconds"])
        self.assertEqual(12, report["last_visible_frame"])
        self.assertEqual(13, report["impact_frame"])
        self.assertEqual(30, report["confirmed_frame"])
        self.assertEqual([100.0, 50.0], report["landing_px"])
        self.assertEqual([100.0, 50.0], report["landing_source_px"])
        self.assertEqual([50.0, 25.0], report["landing_working_px"])
        self.assertEqual([0.25, 0.25], report["landing_normalized"])
        self.assertEqual(2, report["visible_points"])
        self.assertEqual(2, report["scene"])

    def test_affine_updates_overlay_but_preserves_report_coordinates(self):
        track = tracker.Track(10.0, 20.0, velocity=(4.0, 0.0), frame_idx=1)
        result = tracker.ShotResult(
            1,
            track,
            end_frame=2,
            frame_shape=(100, 200),
            persistent=False,
            scene=0,
            landing=(30.0, 40.0),
        )
        original_report = result.as_dict((100, 200), fps=30.0)
        matrix = np.float32([[1, 0, 7], [0, 1, -3]])
        result.apply_affine(matrix)
        transformed_report = result.as_dict((100, 200), fps=30.0)
        self.assertEqual((37.0, 37.0), result.landing)
        self.assertEqual((30.0, 40.0), result.report_landing)
        self.assertEqual(
            original_report["landing_source_px"],
            transformed_report["landing_source_px"],
        )


class DuplicateFrameTests(unittest.TestCase):
    """Repeated frames carry no evidence and must not count as misses."""

    def setUp(self):
        rng = np.random.default_rng(7)
        self.frame = rng.integers(0, 255, (400, 300), dtype=np.uint8)

    def test_identical_frame_is_a_duplicate(self):
        self.assertTrue(tracker.is_duplicate_frame(self.frame, self.frame))

    def test_codec_noise_still_reads_as_a_duplicate(self):
        noisy = self.frame.copy()
        noisy[10, 10] = min(255, int(noisy[10, 10]) + 40)
        self.assertTrue(tracker.is_duplicate_frame(self.frame, noisy))

    def test_a_small_distant_arrow_is_not_a_duplicate(self):
        moved = self.frame.copy()
        cv2.line(moved, (60, 120), (96, 150), 255, 2)
        self.assertFalse(tracker.is_duplicate_frame(self.frame, moved))

    def test_mismatched_or_missing_frames_are_not_duplicates(self):
        self.assertFalse(tracker.is_duplicate_frame(None, self.frame))
        self.assertFalse(
            tracker.is_duplicate_frame(self.frame, self.frame[:100])
        )


if __name__ == "__main__":
    unittest.main()
