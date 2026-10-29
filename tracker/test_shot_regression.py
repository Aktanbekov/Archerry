"""The shot regression's matching, baseline comparison and baseline guard."""

import contextlib
import io
import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import shot_regression as regression


class MatchTests(unittest.TestCase):
    def test_pairs_each_shot_with_its_flight(self):
        pairs = regression.match([10.0, 20.0], [(9.8, 10.1), (20.3, 20.6)])
        self.assertEqual({0: 0, 1: 1}, pairs)

    def test_flight_starting_before_the_release_is_not_it(self):
        self.assertEqual({}, regression.match([10.0], [(9.6, 10.1)]))

    def test_long_shot_seen_late_still_counts(self):
        self.assertEqual({0: 0}, regression.match([10.0], [(11.1, 11.4)]))

    def test_one_flight_cannot_count_for_two_shots(self):
        self.assertEqual(1, len(regression.match([10.0, 10.3],
                                                 [(10.4, 10.5)])))

    def test_prefers_more_pairs_to_a_closer_pair(self):
        # Nearest-first would give shot 10.5 the flight at 10.6 and leave
        # shot 10.0 with nothing.
        pairs = regression.match([10.0, 10.5], [(10.6, 10.7), (11.5, 11.6)])
        self.assertEqual({0: 0, 1: 1}, pairs)


class PathTests(unittest.TestCase):
    SHOT = {"id": 1, "timeline": "0:20:00", "video_s": 10.0,
            "arrow_px": [[302, 900, 200], [303, 760, 340], [305, 600, 500]]}

    @staticmethod
    def detection(start, points):
        return {"start_seconds": start, "impact_seconds": start + 0.1,
                "path_frames": [f for f, _, _ in points],
                "path_px": [[x, y] for _, x, y in points]}

    def test_a_path_along_the_arrow_follows_it(self):
        on = self.detection(10.03, [(302, 905, 196), (303, 765, 338),
                                    (304, 680, 420)])
        self.assertTrue(regression.follows_arrow(self.SHOT, on))

    def test_a_path_elsewhere_at_the_right_time_does_not(self):
        foliage = self.detection(10.03, [(302, 100, 1500), (303, 130, 1480),
                                         (304, 160, 1460)])
        self.assertFalse(regression.follows_arrow(self.SHOT, foliage))

    def test_a_path_following_the_arrow_past_its_labels_follows_it(self):
        streak = {"id": 6, "timeline": "0:20:00", "video_s": 10.0,
                  "arrow_px": [[300, 98, 504], [300, 167, 582], [300, 236, 660]]}
        onward = self.detection(10.0, [(300, 167, 582), (301, 382, 805),
                                       (302, 499, 943), (303, 560, 1018)])
        self.assertTrue(regression.follows_arrow(streak, onward))

    def test_unlabelled_shots_are_judged_on_timing(self):
        shot = {key: value for key, value in self.SHOT.items()
                if key != "arrow_px"}
        foliage = self.detection(10.03, [(302, 100, 1500), (303, 130, 1480)])
        self.assertTrue(regression.follows_arrow(shot, foliage))

    def test_path_mode_refuses_the_wrong_path(self):
        truth = {"shots": [self.SHOT]}
        report = {"shots": [self.detection(10.03, [(302, 100, 1500),
                                                   (303, 130, 1480),
                                                   (304, 160, 1460)])]}
        self.assertEqual([1], regression.evaluate(truth, report)["matched"])
        self.assertEqual([], regression.evaluate(truth, report,
                                                 path=True)["matched"])


class EvaluateTests(unittest.TestCase):
    def test_closest_flight_is_the_shot_and_the_other_is_false(self):
        truth = {"shots": [{"id": 1, "timeline": "0:20:00", "video_s": 10.0}]}
        report = {"shots": [
            {"start_seconds": 10.9, "impact_seconds": 11.0},
            {"start_seconds": 9.9, "impact_seconds": 10.1},
        ]}
        result = regression.evaluate(truth, report)
        self.assertEqual([1], result["matched"])
        self.assertEqual([], result["missed"])
        self.assertEqual([10.9], result["false_s"])
        self.assertEqual({1: 9.9}, result["detected_s"])

    def test_compare_names_lost_and_gained_shots(self):
        baseline = {"matched": [1, 2, 3], "false_s": [5.0]}
        result = {"matched": [1, 3, 4], "false_s": [5.0, 7.0]}
        self.assertEqual(([2], [4], 1), regression.compare(result, baseline))

    def test_session1_truth_loads(self):
        truth = regression.load_truth(regression.DEFAULT_TRUTH)
        self.assertEqual(list(range(1, 43)),
                         [shot["id"] for shot in truth["shots"]])


class BaselineGuardTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.dir = Path(directory.name)
        self.truth = self.dir / "clip_truth.json"
        self.baseline = self.dir / "clip_baseline.json"
        self.report = self.dir / "report.json"
        self.truth.write_text(json.dumps({
            "video": "clip.mp4", "expected_shots": 2,
            "shots": [{"id": 1, "timeline": "0:10:00", "video_s": 5.0},
                      {"id": 2, "timeline": "0:20:00", "video_s": 10.0}],
        }))
        self.baseline.write_text(json.dumps({
            "version": "abc", "date": "2026-01-01",
            "matched": [1, 2], "missed": [], "false_s": [],
        }))
        # Shot 2 is no longer found.
        self.report.write_text(json.dumps({
            "source": "clip.mp4", "fps": 30.0, "frames_read": 600,
            "shots": [{"start_seconds": 5.0, "impact_seconds": 5.1}],
        }))

    def run_main(self, *extra):
        argv = ["shot_regression.py", "--truth", str(self.truth),
                "--report", str(self.report), *extra]
        output = io.StringIO()
        with mock.patch("sys.argv", argv), \
                contextlib.redirect_stdout(output):
            status = regression.main()
        return status, output.getvalue()

    def test_lost_shot_is_a_regression(self):
        status, output = self.run_main()
        self.assertEqual(1, status)
        self.assertIn("#2 0:20:00", output)
        self.assertIn("REGRESSION", output)

    def test_baseline_is_not_updated_over_a_regression(self):
        before = self.baseline.read_text()
        status, output = self.run_main("--update-baseline")
        self.assertEqual(1, status)
        self.assertIn("NOT updated", output)
        self.assertEqual(before, self.baseline.read_text())

    def test_force_accepts_the_regression(self):
        status, _ = self.run_main("--update-baseline", "--force")
        self.assertEqual(0, status)
        self.assertEqual([1], json.loads(self.baseline.read_text())["matched"])


if __name__ == "__main__":
    unittest.main()
