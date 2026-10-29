import random
import unittest

import motion_tracker as mt
from failure_audit import _Blob, propose_labels, transition_failure


def blob(x, y, angle=0.0, strength=60.0):
    return _Blob([x, y, 40.0, 3.0, angle, 12.0, strength, []])


class TransitionFailureTest(unittest.TestCase):
    def test_agrees_with_the_acquirer(self):
        """The audit's reasons must name exactly the extensions the beam drops."""
        rng = random.Random(7)
        for _ in range(4000):
            n = rng.choice([1, 2, 3])
            frame, x, y = 10, rng.uniform(0, 1000), rng.uniform(0, 1800)
            vx, vy = rng.uniform(-200, 200), rng.uniform(-200, 200)
            observations = []
            for i in range(n):
                angle = float(mt.np.degrees(mt.np.arctan2(vy, vx))) + rng.uniform(-80, 80)
                observations.append(mt.Observation(frame, blob(x, y, angle)))
                step = rng.choice([1, 1, 2])
                frame += step
                x += vx * step * rng.uniform(0.3, 1.5)
                y += vy * step * rng.uniform(0.3, 1.5)
            frame += rng.choice([-1, 0, 0, 0, 1, 2])
            cand = blob(x + rng.uniform(-40, 40), y + rng.uniform(-40, 40),
                        rng.uniform(-90, 90))
            observed = [blob(observations[-1].cx + rng.uniform(-10, 10),
                             observations[-1].cy + rng.uniform(-10, 10),
                             strength=rng.uniform(10, 90))
                        for _ in range(rng.choice([0, 0, 1]))]
            accepted = mt.TrajectoryAcquirer._transition(
                mt.Tracklet(observations), cand, frame, 15.0, 180.0, 2203.0,
                observed) is not None
            reason = transition_failure(observations, cand, frame, 15.0, 180.0,
                                        2203.0, observed)
            self.assertEqual(accepted, reason is None, reason)


class ProposeLabelsTest(unittest.TestCase):
    def test_finds_a_slowing_straight_flight_among_scenery(self):
        frames = {}
        path = [(100, 900.0, 200.0), (101, 760.0, 340.0), (102, 660.0, 440.0),
                (103, 590.0, 510.0), (104, 545.0, 555.0)]
        for f in range(90, 115):
            motion = [[300.0, 1500.0, 20.0, 1.5, 0.0, 6.0, 60.0]]  # flicker
            motion += [[x, y, 30.0, 3.0, -45.0, 10.0, 80.0]
                       for g, x, y in path if g == f]
            frames[f] = {"cut": False, "motion": motion}
        labels = propose_labels({"video_s": 3.3}, frames, 30.0, window=(90, 114))
        self.assertEqual([p[0] for p in labels], [100, 101, 102, 103, 104])


if __name__ == "__main__":
    unittest.main()
