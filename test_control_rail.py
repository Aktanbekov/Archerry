"""Interaction tests for the on-image control rail and its readouts."""

import unittest

import cv2

import motion_tracker as tracker


def build_rail(origin_x=0, height=900):
    """A drawn rail: draw() is what fills in each slider's hit box."""
    params = dict(tracker.DEFAULTS)
    rail = tracker.ControlRail(tracker.TRACKBARS, params)
    rail.origin_x = origin_x
    rail.draw(height, mode="TRACKING", track=None, frame_idx=1, fps=30.0,
              locked=False, shot_count=0, position=(1.0, 10.0))
    return rail


def slider(rail, key):
    return next(s for s in rail.sliders if s.key == key)


class ControlRailInteraction(unittest.TestCase):
    def test_click_on_groove_sets_value(self):
        rail = build_rail()
        s = slider(rail, "thresh")
        x0, y0, x1, y1 = s.groove
        rail.on_mouse(cv2.EVENT_LBUTTONDOWN, x1, (y0 + y1) // 2, 0)
        self.assertEqual(s.value, s.hi)
        self.assertIs(rail.dragging, s)

    def test_click_on_label_row_grabs_without_moving_the_value(self):
        """The whole row is a target, but only the bar itself jumps."""
        rail = build_rail()
        s = slider(rail, "blur")
        before = s.value
        x0, y0, x1, _ = s.track
        rail.on_mouse(cv2.EVENT_LBUTTONDOWN, (x0 + x1) // 2, y0 + 1, 0)
        self.assertIs(rail.dragging, s)
        self.assertEqual(s.value, before)
        rail.on_mouse(cv2.EVENT_MOUSEMOVE, x1, y0 + 1, cv2.EVENT_FLAG_LBUTTON)
        self.assertEqual(s.value, s.hi)

    def test_rows_do_not_overlap(self):
        rail = build_rail()
        boxes = sorted(s.track for s in rail.sliders)
        for (_, _, _, y1), (_, y0_next, _, _) in zip(boxes, boxes[1:]):
            self.assertLess(y1, y0_next)

    def test_click_left_of_the_rail_is_ignored(self):
        """Clicks land in the video panels far more often than in the rail."""
        rail = build_rail(origin_x=1280)
        s = slider(rail, "thresh")
        before = s.value
        _, y0, _, y1 = s.track
        rail.on_mouse(cv2.EVENT_LBUTTONDOWN, 40, (y0 + y1) // 2, 0)
        self.assertIsNone(rail.dragging)
        self.assertEqual(s.value, before)

    def test_drag_uses_rail_relative_x(self):
        rail = build_rail(origin_x=1280)
        s = slider(rail, "search_px")
        x0, y0, x1, y1 = s.track
        rail.on_mouse(cv2.EVENT_LBUTTONDOWN, 1280 + x0, (y0 + y1) // 2, 0)
        rail.on_mouse(cv2.EVENT_MOUSEMOVE, 1280 + (x0 + x1) // 2, 0,
                      cv2.EVENT_FLAG_LBUTTON)
        self.assertAlmostEqual(s.value, (s.lo + s.hi) // 2, delta=2)
        rail.on_mouse(cv2.EVENT_LBUTTONUP, 0, 0, 0)
        self.assertIsNone(rail.dragging)

    def test_wheel_nudges_the_row_under_the_pointer(self):
        rail = build_rail()
        s = slider(rail, "thresh")
        _, y0, _, y1 = s.track
        mid = ((s.track[0] + s.track[2]) // 2, (y0 + y1) // 2)
        before = s.value
        up = cv2.EVENT_MOUSEWHEEL | (120 << 16)
        rail.on_mouse(cv2.EVENT_MOUSEWHEEL, mid[0], mid[1], up)
        self.assertGreater(s.value, before)
        down = cv2.EVENT_MOUSEWHEEL | ((-120 & 0xFFFF) << 16)
        rail.on_mouse(cv2.EVENT_MOUSEWHEEL, mid[0], mid[1], down)
        self.assertEqual(s.value, before)

    def test_wheel_stays_inside_the_slider_range(self):
        rail = build_rail()
        s = slider(rail, "blur")
        _, y0, _, y1 = s.track
        x = (s.track[0] + s.track[2]) // 2
        down = cv2.EVENT_MOUSEWHEEL | ((-120 & 0xFFFF) << 16)
        for _ in range(500):
            rail.on_mouse(cv2.EVENT_MOUSEWHEEL, x, (y0 + y1) // 2, down)
        self.assertEqual(s.value, s.lo)


class SeekKeys(unittest.TestCase):
    def test_arrow_codes_never_collide_with_the_letter_keys(self):
        """Letters are matched after a & 0xFF mask; arrows must not alias."""
        letters = {ord(c) for c in "qr.acdsjl "}
        for code in tracker.SEEK_BACK_KEYS | tracker.SEEK_FORWARD_KEYS:
            self.assertGreater(code, 255)
            self.assertNotIn(code, letters)

    def test_back_and_forward_sets_are_disjoint(self):
        self.assertFalse(tracker.SEEK_BACK_KEYS & tracker.SEEK_FORWARD_KEYS)


class Clock(unittest.TestCase):
    def test_formats_minutes_and_tenths(self):
        self.assertEqual(tracker.clock(0.0), "0:00.0")
        self.assertEqual(tracker.clock(9.25), "0:09.2")
        self.assertEqual(tracker.clock(61.5), "1:01.5")
        self.assertEqual(tracker.clock(600.0), "10:00.0")

    def test_negative_time_clamps_to_zero(self):
        self.assertEqual(tracker.clock(-3.0), "0:00.0")


if __name__ == "__main__":
    unittest.main()
