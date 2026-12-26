import math
import unittest

from slopifc_authoring import ramp, stair


class FlightTests(unittest.TestCase):
    def test_stair_equal_risers_and_level_landing(self):
        plan = stair(2.8, 0.18, 0.28, max_risers_per_flight=8, landing=1)
        self.assertEqual([f.risers for f in plan.flights], [8, 8])
        self.assertAlmostEqual(plan.riser, 0.175)
        self.assertAlmostEqual(plan.pace, 0.63)
        a, b = plan.flights
        self.assertAlmostEqual(a.end, 1.96)
        self.assertAlmostEqual(b.start - a.end, 1)
        self.assertEqual(a.top, b.bottom)
        self.assertEqual(b.top, 2.8)
        self.assertAlmostEqual(plan.length, 4.92)

    def test_remainder_and_single_flight(self):
        self.assertEqual(
            [f.risers for f in stair(3, 0.18, 0.3, max_risers_per_flight=8).flights], [6, 6, 5]
        )
        self.assertAlmostEqual(stair(0.54, 0.18, 0.3).length, 0.6)

    def test_ramp_landing_does_not_add_rise(self):
        layout = ramp(0.6, 0.06, 6)
        self.assertAlmostEqual(layout.length, 11.5)
        self.assertEqual(len(layout.flights), 2)
        for f in layout.flights:
            self.assertAlmostEqual((f.top - f.bottom) / (f.end - f.start), 0.06)
        self.assertEqual(len(ramp(0.6, 0.06, 6, max_rise=0.2).flights), 3)
        self.assertEqual(len(ramp(0.42, 0.07, 6).flights), 1)

    def test_rejects_degenerate_layouts(self):
        for v in (0, -1, math.nan, math.inf, True, "1"):
            with self.assertRaises(ValueError):
                ramp(0.6, v, 6)
            with self.assertRaises(ValueError):
                stair(2.8, v, 0.28)
        with self.assertRaises(ValueError):
            ramp(1, 0.00001, 1)
        with self.assertRaises(ValueError):
            stair(0.5, 0.18, 0.28, max_risers_per_flight=2)
