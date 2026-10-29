"""
End-to-end tests for the player controls in main().

highgui is stubbed out, so these drive the real loop -- decode, seek, pause,
redraw -- with a scripted key sequence and no window on screen.
"""

import contextlib
import io
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import cv2
import numpy as np

import motion_tracker as tracker

FPS = 30.0
CLIP_FRAMES = 360          # 12 seconds, long enough for several 5s seeks


def write_clip(path):
    writer = cv2.VideoWriter(str(path), cv2.VideoWriter_fourcc(*"mp4v"),
                             FPS, (96, 64))
    for i in range(CLIP_FRAMES):
        frame = np.full((64, 96, 3), 40, np.uint8)
        cv2.circle(frame, (10 + i % 80, 32), 3, (255, 255, 255), -1)
        writer.write(frame)
    writer.release()


def cache_for(source):
    """The finder's candidate cache beside the clip, not in captures/."""
    return str(Path(source).with_suffix(".npz"))


def run(source, keys):
    """
    Play `source` with `keys` fed to waitKeyEx, one per loop pass.

    Returns the rail readout of every frame drawn into the window, which is
    what the user actually sees.
    """
    drawn = []
    real_compose = tracker.compose
    pressed = iter(list(keys))

    def compose(*args, **kwargs):
        drawn.append(dict(kwargs["rail_info"]))
        return real_compose(*args, **kwargs)

    with mock.patch.multiple(
        cv2,
        namedWindow=mock.DEFAULT, resizeWindow=mock.DEFAULT,
        setMouseCallback=mock.DEFAULT, imshow=mock.DEFAULT,
        destroyAllWindows=mock.DEFAULT,
        waitKeyEx=lambda *a, **k: next(pressed, ord("q")),
    ), mock.patch.object(tracker, "compose", compose), \
            mock.patch("sys.argv", ["motion_tracker.py", "--source",
                                    str(source), "--panel-w", "96",
                                    "--candidates", cache_for(source)]), \
            contextlib.redirect_stdout(io.StringIO()):
        tracker.main()
    return [d["frame_idx"] for d in drawn]


class PlayerControls(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._dir = tempfile.TemporaryDirectory()
        cls.clip = Path(cls._dir.name) / "clip.mp4"
        write_clip(cls.clip)

    @classmethod
    def tearDownClass(cls):
        cls._dir.cleanup()

    def test_forward_seek_jumps_five_seconds(self):
        frames = run(self.clip, [-1, -1, -1, ord("l"), -1, ord("q")])
        self.assertEqual(frames[3], 4)
        self.assertEqual(frames[4], 4 + int(tracker.SEEK_SECONDS * FPS))

    def test_back_seek_returns_to_where_it_started(self):
        forward = ord("l")
        back = ord("j")
        frames = run(self.clip,
                     [-1, -1, -1, forward, -1, -1, back, -1, ord("q")])
        self.assertEqual(frames[4] - frames[3], int(tracker.SEEK_SECONDS * FPS))
        self.assertEqual(frames[7], frames[3] + 2)

    def test_arrow_keys_seek_too(self):
        for code in sorted(tracker.SEEK_FORWARD_KEYS):
            frames = run(self.clip, [-1, -1, code, -1, ord("q")])
            self.assertEqual(frames[3] - frames[2],
                             int(tracker.SEEK_SECONDS * FPS), code)

    def test_back_seek_clamps_to_the_first_frame(self):
        frames = run(self.clip, [-1, ord("j"), -1, ord("q")])
        self.assertEqual(frames[2], 1)

    def test_forward_seek_clamps_to_the_end(self):
        keys = [-1] * 2 + [ord("l")] * 4 + [-1, ord("q")]
        frames = run(self.clip, keys)
        self.assertLessEqual(max(frames), CLIP_FRAMES)

    def test_paused_window_keeps_redrawing(self):
        """
        The rail is drawn into the image, so a paused window that stops
        redrawing freezes the sliders under the mouse and looks broken.
        """
        frames = run(self.clip, [-1, ord(" "), -1, -1, -1, ord("q")])
        self.assertGreaterEqual(frames.count(frames[-1]), 4)

    def test_step_advances_exactly_one_frame_while_paused(self):
        frames = run(self.clip,
                     [-1, ord(" "), -1, ord("."), -1, ord("q")])
        self.assertEqual(frames[-1], frames[1] + 1)

    def test_seek_while_paused_shows_the_target_frame(self):
        frames = run(self.clip, [-1, ord(" "), ord("l"), -1, ord("q")])
        self.assertEqual(frames[-1], frames[1] + int(tracker.SEEK_SECONDS * FPS))

    def test_seek_drops_the_stale_track_like_a_shot_cut(self):
        """Nothing tracked before a jump neighbours the frame after it."""
        seen = []
        real_compose = tracker.compose
        pressed = iter([-1, -1, ord("l"), -1, ord("q")])

        def compose(*args, **kwargs):
            seen.append(kwargs["rail_info"]["mode"])
            return real_compose(*args, **kwargs)

        with mock.patch.multiple(
            cv2, namedWindow=mock.DEFAULT, resizeWindow=mock.DEFAULT,
            setMouseCallback=mock.DEFAULT, imshow=mock.DEFAULT,
            destroyAllWindows=mock.DEFAULT,
            waitKeyEx=lambda *a, **k: next(pressed, ord("q")),
        ), mock.patch.object(tracker, "compose", compose), \
                mock.patch("sys.argv", ["motion_tracker.py", "--source",
                                        str(self.clip), "--panel-w", "96",
                                        "--candidates", cache_for(self.clip)]), \
                contextlib.redirect_stdout(io.StringIO()):
            tracker.main()
        self.assertEqual(seen[-1], "AUTO-CONFIRM")


if __name__ == "__main__":
    unittest.main()
