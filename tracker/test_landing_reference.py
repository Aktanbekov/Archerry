"""Recent landing references retain only supported, camera-aligned pixels."""

import unittest

import cv2
import numpy as np

import motion_tracker as tracker


class FramePatchTests(unittest.TestCase):
    def test_recent_reference_is_bounded_and_detects_only_local_change(self):
        gray = np.full((100, 150), 80, np.uint8)
        patch = tracker.FramePatch(gray, (40, 30, 30, 20))
        gray[35:39, 50:56] = 104
        gray[75:80, 100:110] = 255
        residual = patch.residual(gray)
        self.assertEqual((20, 30), patch.image.shape)
        self.assertEqual((40, 30, 70, 50), patch.bounds)
        self.assertTrue(np.all(residual[35:39, 50:56] == 24))
        self.assertEqual(0, int(residual[75:80, 100:110].sum()))
        self.assertEqual(600, np.count_nonzero(patch.valid_mask()))

    def test_translation_aligns_nonuniform_reference(self):
        gray = np.arange(120 * 160, dtype=np.uint8).reshape(120, 160)
        patch = tracker.FramePatch(gray, (40, 30, 30, 20))
        matrix = np.float64([[1, 0, 7], [0, 1, -4]])
        current = cv2.warpAffine(gray, matrix, (160, 120))
        patch.apply_affine(matrix)
        self.assertEqual((47, 26, 77, 46), patch.bounds)
        self.assertEqual(0, int(patch.residual(current).sum()))

    def test_rotation_and_subpixel_warps_do_not_create_bright_crop_edges(self):
        gray = np.full((160, 160), 180, np.uint8)
        patch = tracker.FramePatch(gray, (50, 50, 40, 30))
        matrix = cv2.getRotationMatrix2D((80, 80), 17, 1.0)
        matrix[:, 2] += (0.3, -0.4)
        patch.apply_affine(matrix)
        self.assertGreater(np.count_nonzero(patch.valid == 0), 0)
        self.assertEqual(0, int(patch.residual(gray).sum()))
        # Unsupported pixels must remain excluded even if the current image
        # differs drastically there, or another warp interpolates across them.
        current = gray.copy()
        current[patch.valid_mask() == 0] = 255
        self.assertEqual(0, int(patch.residual(current).sum()))
        patch.apply_affine(np.float64([[1, 0, 0.45], [0, 1, -0.3]]))
        self.assertEqual(0, int(patch.residual(gray).sum()))

    def test_partial_out_of_frame_warp_preserves_only_visible_reference(self):
        gray = np.full((80, 100), 100, np.uint8)
        patch = tracker.FramePatch(gray, (2, 10, 20, 20))
        patch.apply_affine(np.float64([[1, 0, -10], [0, 1, 0]]))
        self.assertEqual((0, 10, 12, 30), patch.bounds)
        self.assertEqual(240, np.count_nonzero(patch.valid_mask()))
        patch.apply_affine(np.float64([[1, 0, 10], [0, 1, 0]]))
        self.assertEqual((10, 10, 22, 30), patch.bounds)
        self.assertEqual(0, int(patch.residual(gray).sum()))

    def test_out_of_frame_and_empty_rois_produce_no_evidence(self):
        gray = np.full((80, 100), 100, np.uint8)
        for roi in ((200, 20, 10, 10), (20, 20, 0, 10), (-30, -30, 10, 10)):
            patch = tracker.FramePatch(gray, roi)
            self.assertEqual(0, int(patch.residual(gray).sum()))
            self.assertEqual(0, np.count_nonzero(patch.valid_mask()))
        patch = tracker.FramePatch(gray, (20, 20, 10, 10))
        patch.apply_affine(np.float64([[1, 0, 200], [0, 1, 0]]))
        self.assertEqual(0, patch.image.size)
        self.assertEqual(0, int(patch.residual(gray).sum()))

    def test_negative_roi_coordinates_are_clipped_to_existing_pixels(self):
        gray = np.full((80, 100), 100, np.uint8)
        patch = tracker.FramePatch(gray, (-5, -8, 20, 20))
        self.assertEqual((0, 0, 15, 12), patch.bounds)
        self.assertEqual((12, 15), patch.image.shape)


if __name__ == "__main__":
    unittest.main()
