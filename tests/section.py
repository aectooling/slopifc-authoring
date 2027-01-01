"""Regression tests for IFC cut geometry and DXF metadata."""
from io import StringIO
from pathlib import Path
import sys
import unittest

import ezdxf
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from section import cut, dxf, join_edges, section


class CutTests(unittest.TestCase):
    vertices = np.array([[x, y, z] for z in [1., 5.] for x, y in
                         [(2., -1.), (4., -1.), (4., 2.), (2., 2.)]])
    faces = [(0, 1, 2), (0, 2, 3), (4, 5, 6), (4, 6, 7),
             (0, 1, 5), (0, 5, 4), (1, 2, 6), (1, 6, 5),
             (2, 3, 7), (2, 7, 6), (3, 0, 4), (3, 4, 7)]

    def test_world_axes_and_mm(self):
        for axis, station, bounds in [(2, 3, (2000, -1000, 4000, 2000)),
                                      (1, 0, (2000, 1000, 4000, 5000)),
                                      (0, 3, (-1000, 1000, 2000, 5000))]:
            path, = cut(self.vertices, self.faces, axis, station)
            x, y = zip(*path)
            self.assertEqual(path[0], path[-1])
            self.assertEqual((min(x), min(y), max(x), max(y)), bounds)
            self.assertEqual(len(set(path)), len(path) - 1)

    def test_coplanar_boundary_and_empty_plane(self):
        self.assertEqual(len(cut(self.vertices, self.faces, 2, 1)), 1)
        for z in (0, 5, 6):
            self.assertEqual(cut(self.vertices, self.faces, 2, z), [])
        with self.assertRaisesRegex(ValueError, "finite"):
            section(Path("unused"), "z", float("nan"))

    def test_junctions_are_separate_paths(self):
        edges = {((0, 0), (1, 0)), ((1, 0), (2, 0)), ((1, 0), (1, 1))}
        self.assertEqual(len(join_edges(edges)), 3)

    def test_reopen_cad(self):
        paths = cut(self.vertices, self.faces, 2, 3)
        paths.append([(0., 0.), (1., 1.)])
        content = dxf(dict(ifc_sha256="b"*64, products=[
            dict(guid="example", kind="IfcWall", paths=paths)]))
        document = ezdxf.read(StringIO(content))
        self.assertFalse(document.audit().has_errors)
        self.assertEqual(document.units, ezdxf.units.MM)
        ring, segment = list(document.modelspace())
        self.assertTrue(ring.closed)
        self.assertFalse(segment.closed)
        self.assertEqual(ring.dxf.layer, "IfcWall")
        self.assertEqual([t.value for t in ring.get_xdata("SLOPIFC")], ["example", "b"*64])


if __name__ == "__main__":
    unittest.main()
