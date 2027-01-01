"""After zig build, check the staged fit-out against the actual IFC and reports."""
import csv
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

import ifcopenshell
import ifcopenshell.geom
from ifcopenshell.util.element import get_psets
from ifcopenshell.util.placement import get_local_placement
from ifcopenshell.util.shape import get_volume
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
EXAMPLE = ROOT / "examples/reedbank"
WORKER = os.environ.get("SLOPIFC_WORKER", ROOT / "zig-out/bin" /
                        ("slopifc-authoring.exe" if os.name == "nt" else "slopifc-authoring"))


class FitOut(unittest.TestCase):
    def check_envelope(self, target, model, schedule, takeoff):
        window, = [r for r in schedule if r["Mark"] == "W_S06"]
        unit = model.by_guid(window["GlobalId"])
        self.assertEqual(unit.PartitioningType, "NOTDEFINED")
        self.assertEqual(get_psets(unit)["ReedBankWindow"]["Panes"], 6)
        self.assertEqual(window["Type"], "RB-W-6P")
        with (target / "orders.csv").open(encoding="utf-8-sig", newline="") as f:
            order, = [r for r in csv.DictReader(f) if r["Type"] == window["Type"]]
        self.assertEqual((order["Role"], order["OrderCount"]), ("NOTDEFINED", "1"))

        self.assertFalse([r for r in takeoff if r["Basis"] == "unavailable"])
        curbs = [r for r in takeoff if r["Path"].startswith("building/roof/accents/hall_curbs/")
                 and r["Quantity"] == "NetVolume"]
        self.assertEqual([(r["Basis"], float(r["Value"])) for r in curbs], [("measured", 6.664)] * 2)
        canopy = {r["Quantity"]: float(r["Value"]) for r in takeoff if r["Set"] == "ReedBankCanopy"}
        self.assertAlmostEqual(canopy["FaceArea"] * canopy["Thickness"], canopy["NetVolume"])

        settings = ifcopenshell.geom.settings()
        settings.set("use-world-coords", True)
        elements = {e.Name: e for e in model.by_type("IfcElement")}

        def shape(path):
            return ifcopenshell.geom.create_shape(settings, elements["building/" + path])

        wing = shape("canopy/top_wing")
        self.assertAlmostEqual(get_volume(wing.geometry), canopy["NetVolume"])
        plinth = shape("facade_relief/plinth")
        x, y, z = np.array(plinth.geometry.verts).reshape(-1, 3).T
        self.assertFalse(np.any((y < 0) & (z < 0) & (x > 17.8 + 1e-6) & (x < 30.2 - 1e-6)))
        staff = shape("walls/exterior/west/D_WEST_PERS/fill/frame")
        receiving = shape("walls/exterior/west/D_RCV/fill/frame")
        board = ifcopenshell.geom.create_shape(settings, elements["plant/power/gallery_a/3/board"])
        board_y = board.geometry.verts[1::3]
        self.assertGreater(min(board_y), max(staff.geometry.verts[1::3]))
        self.assertLess(max(board_y), min(receiving.geometry.verts[1::3]))

    def build(self, directory, scenario, halls, bays, modules):
        target = directory / scenario
        command = [WORKER, "build", EXAMPLE / "centre.slopifc"]
        if scenario != "base":
            command.extend(["--option", EXAMPLE / f"{scenario}.option.json"])
        subprocess.run([*command, "-o", target], check=True, capture_output=True)
        manifest = json.loads((target / "manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(manifest["identity"], "reed-bank-dc01")
        model = ifcopenshell.open(str(target / "model.ifc"))
        self.assertEqual(len(model.by_type("IfcSpace")), 12)
        expected = {f"{hall}-{row:02}-{bay:02}"
                    for hall in halls for row in range(1, 5) for bay in bays}
        with (target / "schedule.csv").open(encoding="utf-8-sig", newline="") as f:
            schedule = list(csv.DictReader(f))
        racks = [r for r in schedule if r["Role"] == "it_rack"]
        self.assertCountEqual([r["Mark"] for r in racks], expected)
        with (target / "takeoff.csv").open(encoding="utf-8-sig", newline="") as f:
            takeoff = list(csv.DictReader(f))
        if scenario == "base":
            self.check_envelope(target, model, schedule, takeoff)
        counts = [r for r in takeoff if (r["Set"], r["Quantity"]) == ("ReedBankCount", "Cabinets")]
        self.assertCountEqual([r["GlobalId"] for r in counts], [r["GlobalId"] for r in racks])
        self.assertTrue(all(float(r["Value"]) == 1 for r in counts))
        cooling = [get_psets(e)["ReedBank_Concept"]["Tag"]
                   for e in model.by_type("IfcUnitaryEquipment")]
        self.assertCountEqual(cooling, [f"CM-{h}{a}-{i}" for h in halls
                                        for a in (1, 2) for i in range(1, modules + 1)])
        result = {}
        for row in racks:
            element = model.by_guid(row["GlobalId"])
            info = get_psets(element)["ReedBankIT"]
            self.assertEqual(info["Tag"], row["Mark"])
            self.assertEqual(info["PlanningAllowance_kW"], 10)
            result[row["Mark"]] = element.GlobalId, get_local_placement(element.ObjectPlacement)
        return result

    def test_fit_out_in_place(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            opening = self.build(root, "opening", "A", range(3, 23), 6)
            base = self.build(root, "base", "AB", range(3, 23), 6)
            expanded = self.build(root, "expanded", "AB", range(1, 25), 7)
        for before, after in [(opening, base), (base, expanded)]:
            for mark, (guid, transform) in before.items():
                self.assertEqual(after[mark][0], guid, mark)
                np.testing.assert_allclose(after[mark][1], transform, rtol=0, atol=1e-8, err_msg=mark)


if __name__ == "__main__":
    unittest.main()
