import math
import unittest

from slopifc_authoring.layout import Run, cut_grid, joist_runs


def box(x, y, u, v):
    return [(x, y), (u, y), (u, v), (x, v)]


def signed_area(piece):
    return sum(x * v - y * u for (x, y), (u, v) in zip(piece, piece[1:] + piece[:1])) / 2


ROOM = [(0, 0), (6.3, 0), (6.3, 3), (3.9, 3), (3.9, 5.2), (0, 5.2)]
BAY = box(0, 0, 8, 4)


class LayoutTests(unittest.TestCase):
    def test_fractional_module_uses_the_same_rounding_as_grid_crossings(self):
        cells, _ = cut_grid(box(-1, -1, 1, 1), (1 / 3, 1 / 3))
        self.assertEqual(len(cells), 36)
        self.assertTrue(all(cell.whole for cell in cells))

    def test_area_and_shared_rows_after_rotation_with_a_hole(self):
        for turn in (13, 47, 129, 243, 356):
            kwargs = {"holes": [box(1, 1, 2, 2)], "origin": (-1.3, 1.2), "turn": turn}
            cells, bars = cut_grid(ROOM, (0.6, 0.6), **kwargs)
            self.assertAlmostEqual(sum(c.area for c in cells), 26.48)
            self.assertEqual(
                [b for b in bars if b.key[0] == "row"], joist_runs(ROOM, 0.6, **kwargs)
            )

    def test_grid_and_joists_share_rows(self):
        for origin, turn, whole, cut in [
            ((0, 0), 0, 68, 15),
            ((0.15, 0.3), 0, 64, 40),
            ((3.9, 3), 45, 59, 50),
        ]:
            with self.subTest(origin=origin, turn=turn):
                cells, bars = cut_grid(ROOM, (0.6, 0.6), origin=origin, turn=turn)
                runs = joist_runs(ROOM, 0.6, origin=origin, turn=turn)
                self.assertEqual([b for b in bars if b.key[0] == "row"], runs)
                self.assertEqual(sum(c.whole for c in cells), whole)
                self.assertEqual(len(cells), whole + cut)
                self.assertAlmostEqual(sum(c.area for c in cells), 27.48)
                self.assertEqual(len({c.key for c in cells}), len(cells))
                for cell in cells:
                    areas = [signed_area(p) for p in cell.pieces]
                    self.assertTrue(all(a > 0 for a in areas))
                    self.assertAlmostEqual(sum(areas), cell.area)

    def test_turned_column_grazes_inside_corner(self):
        _, bars = cut_grid(ROOM, (0.6, 0.6), origin=(3.9, 3), turn=45)
        (tangent,) = [b for b in bars if b.key == ("column", 0)]
        self.assertAlmostEqual(math.dist(tangent.start, tangent.end), 4.6 * math.sqrt(2))

    def test_split_cell_does_not_bridge_notch(self):
        u = [(0, 0), (4, 0), (4, 4), (3, 4), (3, 1), (1, 1), (1, 4), (0, 4)]
        cells, bars = cut_grid(u, (4, 2))
        self.assertEqual(
            [(c.key, c.area, c.whole) for c in cells], [((0, 0), 6, False), ((0, 1), 4, False)]
        )
        self.assertEqual([signed_area(p) for p in cells[1].pieces], [2, 2])
        self.assertEqual(bars, [Run(("row", 1), (0, 2), (1, 2)), Run(("row", 1), (3, 2), (4, 2))])

    def test_hole_inside_one_cell_and_negative_indices(self):
        hole = box(1, 1, 3, 3)
        cells, bars = cut_grid(BAY, (4, 4), holes=[hole], origin=(4, 4))
        self.assertEqual(
            [(c.key, c.area, c.whole) for c in cells], [((-1, -1), 12, False), ((0, -1), 16, True)]
        )
        self.assertEqual(bars, [Run(("column", 0), (4, 0), (4, 4))])
        for piece in cells[0].pieces:
            self.assertTrue(
                any(
                    all(coord <= 1 for coord in axis) or all(coord >= 3 for coord in axis)
                    for axis in zip(*piece)
                )
            )

    def test_boundary_intervals_removed_on_both_sides(self):
        holes = [box(1, 1, 2, 3), box(5, 1, 7, 3)]
        runs = joist_runs(BAY, 1, holes=holes)
        self.assertEqual(
            runs,
            [
                Run(("row", j), (x, j), (u, j))
                for j in (1, 2, 3)
                for x, u in [(0, 1), (2, 5), (7, 8)]
            ],
        )
        self.assertEqual(
            runs, joist_runs(BAY[::-1] + [BAY[-1]], 1, holes=[h[::-1] for h in reversed(holes)])
        )

    def test_joist_bay_with_prepared_clearance(self):
        bay = box(4.275, 0.3, 8.1, 6.7)
        # First centreline is 20 mm plus half the 75 mm width from the lower edge.
        origin = (4.275, 0.3 + 0.02 + 0.075 / 2)
        runs = joist_runs(bay, 0.5, origin=origin)
        self.assertEqual(len(runs), 13)
        self.assertAlmostEqual(sum(math.dist(r.start, r.end) for r in runs), 13 * 3.825)
        hole = box(5.65, 2.35, 6.25, 2.95)
        cut = joist_runs(bay, 0.5, origin=origin, holes=[hole])
        self.assertEqual([r.key for r in cut if r not in runs], [("row", 4)] * 2 + [("row", 5)] * 2)
        self.assertAlmostEqual(sum(math.dist(r.start, r.end) for r in cut), 13 * 3.825 - 2 * 0.6)

    def test_point_touches_and_moving_hole_keep_source_indices(self):
        diamond = [(1, 2), (2, 1), (3, 2), (2, 3)]
        runs = joist_runs(BAY, 1, holes=[diamond])
        self.assertEqual(
            runs,
            [
                Run(("row", 1), (0, 1), (8, 1)),
                Run(("row", 2), (0, 2), (1, 2)),
                Run(("row", 2), (3, 2), (8, 2)),
                Run(("row", 3), (0, 3), (8, 3)),
            ],
        )
        moved = joist_runs(BAY, 1, holes=[box(2, 0.5, 3, 1.5)])
        self.assertEqual(moved[-1], runs[-1])
        self.assertEqual(moved[-2], Run(("row", 2), (0, 2), (8, 2)))
        self.assertEqual(joist_runs(diamond, 1), [Run(("row", 2), (1, 2), (3, 2))])

    def test_touching_sloped_edge_rejected_for_every_hole_start_and_winding(self):
        outline = [(0, 0), (3, 1), (3, 3), (0, 3)]
        hole = [(0.4, 1.1), (0.2, 1.1), (0.3, 0.1)]
        for vertices in (hole, hole[::-1]):
            for i in range(len(vertices)):
                with self.assertRaisesRegex(ValueError, "touch or cross"):
                    cut_grid(outline, (0.6, 0.6), holes=[vertices[i:] + vertices[:i]])

    def test_reject_unsupported_topology(self):
        for outline in [
            [],
            [(0, 0), (1, 1)],
            [(0, 0), (1, 1), (2, 2)],
            [(0, 0), (2, 2), (0, 2), (2, 0)],
            BAY + [(0, 1)],
            BAY + [BAY[1]],
            box(0, 0, math.nan, 1),
        ]:
            with self.subTest(outline=outline), self.assertRaises(ValueError):
                joist_runs(outline, 1)
        for holes in [
            [box(0, 0, 1, 1)],
            [box(0, 1, 1, 2)],
            [box(7, 1, 9, 2)],
            [box(10, 1, 11, 2)],
            [box(1, 1, 4, 3), box(2, 1.5, 3, 2)],
            [box(1, 1, 4, 3), box(3, 2, 5, 3.5)],
        ]:
            with self.subTest(holes=holes), self.assertRaises(ValueError):
                cut_grid(BAY, (1, 1), holes=holes)

    def test_reject_invalid_rules(self):
        for step in [0, -1, math.nan, math.inf, 1e-10, 0.0001]:
            with self.subTest(step=step), self.assertRaises(ValueError):
                cut_grid(BAY, (step, 1))
        with self.assertRaises(ValueError):
            joist_runs(BAY, 1, turn=math.inf)
        with self.assertRaises(ValueError):
            cut_grid(BAY, (1, 1), origin=(math.nan, 0))
