import unittest
from graphlib import CycleError

from slopifc_authoring import cut_grid, impact

WARD = {
    "L2": [],
    "column": [],
    "wall": ["L2"],
    "room": ["wall"],
    "ceiling": ["room"],
    "grid": ["ceiling"],
    "skirting": ["wall", "room"],
    "stair": ["L2"],
    "rail": ["stair"],
}


class ImpactTests(unittest.TestCase):
    def test_explicit_ties_only_and_diamond_once(self):
        changed, blocked = impact(WARD, {"L2"}, {})
        self.assertFalse(blocked)
        self.assertNotIn("column", changed)
        self.assertEqual(changed["grid"], ["L2", "wall", "room", "ceiling", "grid"])
        self.assertEqual(changed["rail"], ["L2", "stair", "rail"])
        self.assertEqual(list(changed).count("skirting"), 1)
        self.assertLess(list(changed).index("room"), list(changed).index("skirting"))

    def test_bad_loop_blocks_every_dependent_even_if_another_parent_succeeded(self):
        changed, blocked = impact(WARD, {"L2"}, {"room": "open loop"})
        self.assertEqual(set(changed), {"L2", "wall", "stair", "rail"})
        self.assertEqual(set(blocked), {"room", "ceiling", "grid", "skirting"})
        self.assertEqual(blocked["grid"], (["L2", "wall", "room", "ceiling", "grid"], "open loop"))

    def test_width_change_reaches_ceiling_layout(self):
        def panels(width):
            cells, _ = cut_grid([(0, 0), (width, 0), (width, 3), (0, 3)], (0.6, 0.6))
            return {c.key: c for c in cells}

        changed, blocked = impact(WARD, {"wall"}, {})
        self.assertIn("grid", changed)
        self.assertFalse(blocked)
        old, new = panels(4.8), panels(5.2)
        self.assertEqual(len(old.keys() & new.keys()), 40)
        self.assertEqual(len(new.keys() - old.keys()), 5)
        self.assertAlmostEqual(sum(c.area for c in new.values()), 15.6)

    def test_keys_are_atomic_and_input_iterators_are_consumed_once(self):
        self.assertEqual(impact(WARD, iter(["L2"])), impact(WARD, ["L2"]))
        with self.assertRaises(ValueError):
            impact(WARD, "L2")
        with self.assertRaises(ValueError):
            impact({"A": [], "B": "A"}, ["A"])

    def test_no_partial_result_on_cycle_or_unknown_reference(self):
        with self.assertRaises(CycleError):
            impact(WARD | {"L2": ["rail"]}, {"L2"}, {})
        with self.assertRaisesRegex(ValueError, "missing keys"):
            impact(WARD | {"rail": ["absent"]}, {"L2"}, {})
