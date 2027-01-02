"""Regression tests for IFC cut geometry and DXF metadata."""
from io import StringIO
from pathlib import Path
import sys
import tempfile
import unittest

import ezdxf
import ifcopenshell
from ifcopenshell.api.aggregate import assign_object
from ifcopenshell.api.context import add_context
from ifcopenshell.api.geometry import add_wall_representation, assign_representation
from ifcopenshell.api.root import create_entity
from ifcopenshell.api.unit import assign_unit
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from scripts.section import cut, dxf, join_edges, section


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

    def test_missing_body_does_not_look_like_a_plane_miss(self):
        model = ifcopenshell.file(schema="IFC4")
        create_entity(model, ifc_class="IfcProject")
        assign_unit(model)
        parent = add_context(model, context_type="Model")
        body = add_context(model, context_type="Model", context_identifier="Body",
                           target_view="MODEL_VIEW", parent=parent)
        for name in ("North", "South"):
            wall = create_entity(model, ifc_class="IfcWall", name=name)
            rep = add_wall_representation(model, context=body, length=4, height=3, thickness=.2)
            assign_representation(model, product=wall, representation=rep)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "walls.ifc"
            create_entity(model, ifc_class="IfcTask", name="Strip out")
            model.write(str(path))
            result = section(path, "z", 1.2)
            self.assertEqual(result["stages"], "all")
            drawing = ezdxf.read(StringIO(dxf(result)))
            self.assertIn("ALL STAGES", drawing.header["$PROJECTNAME"])
            for poly in drawing.modelspace():
                self.assertEqual(poly.get_xdata("SLOPIFC")[-1].value, "ALL_STAGES")
            self.assertCountEqual([p["name"] for p in result["products"]], ["North", "South"])
            self.assertEqual(max(x for x, y in result["products"][0]["paths"][0]), 4000)
            rep.Items[0].Depth = 1e-9
            model.write(str(path))
            with self.assertRaisesRegex(ValueError, "Missing body geometry") as error:
                section(path, "z", 1.2)
            self.assertIn(wall.GlobalId, str(error.exception))

    def test_component_and_assembly_survive_export(self):
        model = ifcopenshell.file(schema="IFC4")
        create_entity(model, ifc_class="IfcProject")
        assign_unit(model)
        context = add_context(model, context_type="Model")
        body = add_context(model, context_type="Model", context_identifier="Body",
                           target_view="MODEL_VIEW", parent=context)
        door = create_entity(model, ifc_class="IfcDoor", name="Receiving")
        leaf = create_entity(model, ifc_class="IfcPlate", name="Leaf")
        rep = add_wall_representation(model, context=body, length=1, height=2, thickness=.04)
        assign_representation(model, product=leaf, representation=rep)
        assign_object(model, products=[leaf], relating_object=door)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "door.ifc"
            model.write(str(path))
            data = section(path, "z", 1.2)
        product, = data["products"]
        self.assertEqual((product["guid"], product["kind"]), (leaf.GlobalId, "IfcPlate"))
        self.assertEqual(product["parent"], dict(guid=door.GlobalId, kind="IfcDoor", name="Receiving"))
        for stage_tags in ([], ["ALL_STAGES"]):
            if stage_tags:
                data["stages"] = "all"
            drawing = ezdxf.read(StringIO(dxf(data)))
            poly, = drawing.modelspace()
            self.assertEqual(poly.dxf.layer, "IfcDoor")
            self.assertEqual([t.value for t in poly.get_xdata("SLOPIFC")],
                             [leaf.GlobalId, data["ifc_sha256"], *stage_tags, door.GlobalId, "IfcPlate"])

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
