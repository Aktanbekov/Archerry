"""Landing coordinates must belong to the frame named in the shot report."""

import unittest

import cv2
import numpy as np

import motion_tracker as tracker


class LandingCoordinateTests(unittest.TestCase):
    @staticmethod
    def missing_track():
        track = tracker.Track(80.0, 100.0, velocity=(10.0, 0.0), frame_idx=10)
        track.tip_history = [(90.0, 100.0)]
        track.begin_impact_search(11)
        track.coast()
        return track

    def test_confirmation_camera_motion_is_removed_from_report(self):
        track = self.missing_track()
        first = np.float64([[1, 0, 7], [0, 1, -3]])
        second = cv2.getRotationMatrix2D((150.0, 150.0), 12.0, 1.03)
        original_landing = np.float64([110.0, 100.0])
        current_landing = original_landing.copy()
        for matrix in (first, second):
            track.apply_affine(matrix)
            track.coast()
            current_landing = matrix[:, :2] @ current_landing + matrix[:, 2]

        result = tracker.ShotResult(
            1, track, 13, (400, 400), True, 0, landing=current_landing
        )
        self.assertEqual(11, result.impact_frame)
        self.assertEqual(13, result.confirmed_frame)
        np.testing.assert_allclose(result.landing, current_landing, atol=1e-4)
        np.testing.assert_allclose(result.report_landing, original_landing,
                                   atol=1e-4)
        report = result.as_dict((400, 400), fps=30.0, scale=0.5)
        self.assertEqual([220.0, 200.0], report["landing_source_px"])
        self.assertEqual([0.275, 0.25], report["landing_normalized"])

    def test_estimated_landing_at_eof_uses_impact_frame_coordinates(self):
        track = self.missing_track()
        track.apply_affine(np.float64([[1, 0, 9], [0, 1, -4]]))
        track.coast()
        result = tracker.ShotResult(1, track, 12, (400, 400), False, 0)
        self.assertEqual("estimated", result.confidence)
        self.assertEqual(11, result.impact_frame)
        np.testing.assert_allclose(result.report_landing, (95.0, 100.0))
        np.testing.assert_allclose(result.landing, (104.0, 96.0))

    def test_camera_pan_outside_image_does_not_clip_original_report_point(self):
        track = self.missing_track()
        track.apply_affine(np.float64([[1, 0, -150], [0, 1, 0]]))
        track.coast()
        result = tracker.ShotResult(
            1, track, 12, (400, 400), True, 0, landing=(-40.0, 100.0)
        )
        np.testing.assert_allclose(result.report_landing, (110.0, 100.0))

    def test_resumed_flight_starts_a_new_camera_reference(self):
        track = self.missing_track()
        track.apply_affine(np.float64([[1, 0, 20], [0, 1, 10]]))
        contour = np.int32([[[118, 108]], [[122, 108]],
                            [[122, 112]], [[118, 112]]])
        track.predict()
        track.correct(tracker.Candidate(contour), frame_idx=12)
        self.assertFalse(track.impact_search)
        self.assertIsNone(track.impact_camera_transform)

        track.begin_impact_search(13)
        track.coast()
        track.apply_affine(np.float64([[1, 0, 3], [0, 1, -2]]))
        track.coast()
        result = tracker.ShotResult(
            1, track, 14, (400, 400), True, 0, landing=(133.0, 118.0)
        )
        self.assertEqual(13, result.impact_frame)
        np.testing.assert_allclose(result.report_landing, (130.0, 120.0))

    def test_visible_arrow_at_eof_needs_no_missing_frame_transform(self):
        track = tracker.Track(80.0, 100.0, velocity=(10.0, 0.0), frame_idx=10)
        result = tracker.ShotResult(1, track, 10, (400, 400), False, 0)
        self.assertEqual(10, result.impact_frame)
        np.testing.assert_allclose(result.report_landing, result.landing)


if __name__ == "__main__":
    unittest.main()
