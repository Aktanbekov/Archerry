"""The post-playback recap retains every scene's landing positions."""

import contextlib
import io
import json
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

import cv2
import numpy as np

import motion_tracker as tracker


def make_clip(path, frames=4):
    writer = cv2.VideoWriter(str(path), cv2.VideoWriter_fourcc(*"mp4v"),
                             10.0, (320, 240))
    for _ in range(frames):
        writer.write(np.full((240, 320, 3), 40, np.uint8))
    writer.release()


class LandingVideoTests(unittest.TestCase):
    def test_recap_has_all_shots_on_their_scene_frames(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "landings.mp4"
            frames = {
                0: np.full((240, 320, 3), 40, np.uint8),
                1: np.full((240, 320, 3), 90, np.uint8),
            }
            shots = [
                SimpleNamespace(scene=0, shot_id=1, landing=(100, 120),
                                confidence="persistent", history=[]),
                SimpleNamespace(scene=0, shot_id=2, landing=(220, 170),
                                confidence="estimated", history=[]),
                SimpleNamespace(scene=1, shot_id=3, landing=(150, 130),
                                confidence="persistent", history=[]),
            ]
            self.assertTrue(tracker.write_landing_video(
                output, frames, shots, 10.0, hold_seconds=0.3,
            ))
            capture = cv2.VideoCapture(str(output))
            self.assertTrue(capture.isOpened())
            self.assertEqual(6, int(capture.get(cv2.CAP_PROP_FRAME_COUNT)))
            images = []
            while True:
                ok, image = capture.read()
                if not ok:
                    break
                images.append(image)
            capture.release()
            self.assertEqual(6, len(images))
            self.assertGreater(int(images[0][120, 100, 2]), 150)
            self.assertGreater(int(images[0][170, 220, 1]), 100)
            self.assertGreater(int(images[3][130, 150, 2]), 150)
            self.assertLess(int(images[3][120, 100, 2]), 130)

    def test_player_saves_recap_when_clip_finishes(self):
        with tempfile.TemporaryDirectory() as directory:
            clip = Path(directory) / "clip.mp4"
            outdir = Path(directory) / "captures"
            make_clip(clip)
            with mock.patch.multiple(
                cv2, namedWindow=mock.DEFAULT, resizeWindow=mock.DEFAULT,
                setMouseCallback=mock.DEFAULT, imshow=mock.DEFAULT,
                destroyAllWindows=mock.DEFAULT,
                waitKeyEx=mock.Mock(side_effect=[-1] * 5 + [ord("q")]),
            ), mock.patch("sys.argv", [
                "motion_tracker.py", "--source", str(clip),
                "--outdir", str(outdir), "--panel-w", "320",
                "--candidates", str(clip.with_suffix(".npz")),
            ]), contextlib.redirect_stdout(io.StringIO()):
                tracker.main()
            recap = outdir / "clip_landings.mp4"
            self.assertTrue(recap.is_file())
            capture = cv2.VideoCapture(str(recap))
            self.assertEqual(30, int(capture.get(cv2.CAP_PROP_FRAME_COUNT)))
            capture.release()

    def test_headless_explicit_output_is_recorded_in_report(self):
        with tempfile.TemporaryDirectory() as directory:
            clip = Path(directory) / "clip.mp4"
            recap = Path(directory) / "recap.mp4"
            report = Path(directory) / "report.json"
            make_clip(clip)
            with mock.patch("sys.argv", [
                "motion_tracker.py", "--source", str(clip), "--headless",
                "--landings-output", str(recap), "--report", str(report),
                "--candidates", str(clip.with_suffix(".npz")),
            ]), contextlib.redirect_stdout(io.StringIO()):
                tracker.main()
            self.assertTrue(recap.is_file())
            self.assertEqual(str(recap), json.loads(
                report.read_text())["landings_video"])


if __name__ == "__main__":
    unittest.main()
