"""Run after zig build with IfcOpenShell. Check the CSVs against issued IFCs."""
import csv
import io
import math
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

import ifcopenshell
from ifcopenshell.util.element import get_type
from ifcopenshell.util.placement import get_local_placement

ROOT = Path(__file__).resolve().parents[1]
WORKER = os.environ.get("SLOPIFC_WORKER", ROOT / "zig-out/bin" / ("slopifc-authoring.exe" if os.name == "nt" else "slopifc-authoring"))
EXAMPLES = ROOT / "examples/components"


def cli(*args):
    result = subprocess.run([WORKER, *args], capture_output=True)
    if result.returncode:
        raise AssertionError(result.stderr.decode())
    return result


def rows(data):
    result = list(csv.DictReader(io.StringIO(data.decode("utf-8"), newline="")))
    for row in result:
        if None in row or None in row.values():
            raise AssertionError(f"wrong column count in {row}")
    return result


class Schedules(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.folder = Path(directory.name)

    def issue(self, name, source):
        entry = self.folder / (name + ".slopifc")
        entry.write_text(source, encoding="utf-8")
        target = self.folder / name
        cli("build", entry, "-o", target)
        model = ifcopenshell.open(str(target / "model.ifc"))
        reports = {}
        for report in ("schedule", "orders", "takeoff"):
            data = (target / (report + ".csv")).read_bytes()
            self.assertEqual(data, cli(report, entry).stdout)
            reports[report] = rows(data)
            if report != "orders":
                for row in reports[report]:
                    self.assertEqual(model.by_guid(row["GlobalId"]).is_a(), row["Class"])
        return model, reports

    def test_sill_edit(self):
        source = (EXAMPLES / "orders.slopifc").read_text(encoding="utf-8")
        old = self.issue("issued", source)
        new = self.issue("revised", source.replace("sill = 900mm", "sill = 950mm"))
        for model, reports in (old, new):
            self.assertEqual(len(reports["schedule"]), 6)
            self.assertEqual(len(model.by_type("IfcWindowType")), 1)
            self.assertEqual(len(model.by_type("IfcDoorType")), 1)
            self.assertEqual({r["Type"]: r["OrderCount"] for r in reports["orders"]}, {"W18": "2", "D10": "1"})
            for row in reports["schedule"]:
                if row["Class"] not in {"IfcWindow", "IfcDoor"}:
                    continue
                item = model.by_guid(row["GlobalId"])
                self.assertEqual(row["Built"], "Enclosure")
                self.assertEqual(row["Mark"], item.Tag)
                self.assertEqual(row["Type"], get_type(item).Name)
                self.assertAlmostEqual(float(row["Width_mm"]), 1000 * item.OverallWidth)
                self.assertAlmostEqual(float(row["Height_mm"]), 1000 * item.OverallHeight)
                self.assertAlmostEqual(float(row["Sill_mm"]), 1000 * get_local_placement(item.ObjectPlacement)[2, 3])
        self.assertEqual(old[1]["orders"], new[1]["orders"])
        a = {r["Mark"]: r for r in old[1]["schedule"]}
        b = {r["Mark"]: r for r in new[1]["schedule"]}
        self.assertEqual(a["W02"]["Sill_mm"], "900")
        a["W02"]["Sill_mm"] = "950"
        self.assertEqual(a, b)

    def test_nested_joinery(self):
        model, reports = self.issue("vision", """
            panel = aggregate(assemble(glass:part(kind: :plate,body:box(0.3m,10mm,0.6m))),:window,code:"W1")
            unit = aggregate(assemble(panel:panel),:door,code:"D1")
            g = level("Ground",0m)
            front = wall((0m,0m),(6m,0m),200mm,from:g,to:g+3m)
              |> host({D01:opening(1m,2m,fill:unit) |> at(2m)})
            assemble(front:front)
        """)
        self.assertEqual(len(model.by_type("IfcWindowType")), 1)
        self.assertEqual([r["Type"] for r in reports["orders"]], ["D1"])
        self.assertEqual([r["Type"] for r in reports["schedule"] if r["Type"]], ["D1"])

    def test_work_stages(self):
        source = (EXAMPLES / "orders.slopifc").read_text(encoding="utf-8")
        stages = 'stage("Enclosure", built: "front")'
        source = source.replace('front: front,', 'front: front, other: front |> move(0m, 6m),')
        source = source.replace(stages, 'stage("Install", built: "front"), stage("Remove", removed: ["front/W01/fill", "other/W02/fill"])')
        _, reports = self.issue("stages", source)
        orders = {r["Type"]: r for r in reports["orders"]}
        for key in ("OrderCount", "Existing", "Temporary", "Demolish"):
            self.assertEqual(orders["W18"][key], "1", key)

    def test_takeoff(self):
        model, reports = self.issue("concrete", (EXAMPLES / "quantities.slopifc").read_text(encoding="utf-8"))
        values = {}
        for row in reports["takeoff"]:
            product = model.by_guid(row["GlobalId"])
            sets = [rel.RelatingPropertyDefinition for rel in product.IsDefinedBy if rel.is_a("IfcRelDefinesByProperties")]
            matching = [q for s in sets if s.is_a("IfcElementQuantity") and s.Name == row["Set"]
                        for q in s.Quantities if q.Name == row["Quantity"]]
            self.assertEqual(len(matching), 1, row)
            q = matching[0]
            self.assertEqual(row["Basis"], q.Description)
            self.assertEqual(row["Unit"], {"IfcQuantityLength": "m", "IfcQuantityArea": "m2",
                                          "IfcQuantityVolume": "m3", "IfcQuantityCount": "1"}[q.is_a()])
            self.assertTrue(math.isclose(float(row["Value"]), q[3]), row)
            self.assertEqual(row["Material"], "Concrete")
            self.assertEqual(row["Built"], "Enclosure" if row["Mark"] == "front" else "Foundation")
            values[row["Mark"], row["Quantity"]] = row["Value"], row["Basis"]
        for mark, name, value in (("front", "GrossVolume", "5.4"), ("front", "NetVolume", "4.8"),
                                  ("deck", "GrossArea", "24"), ("deck", "NetArea", "23")):
            self.assertEqual(values[mark, name], (value, "measured"))
        self.assertEqual(values["front", "TestCubes"], ("3", "declared"))
        self.assertEqual(values["front", "ConcreteAllowance"], ("0.27", "declared"))
        alder = rows(cli("takeoff", ROOT / "examples/alder/house.slopifc").stdout)
        unavailable = [r for r in alder if r["Basis"] == "unavailable"]
        self.assertTrue(unavailable)
        self.assertTrue(all(r["Note"] and not r["Value"] for r in unavailable))
        lid = [r for r in alder if r["Path"] == "roof/dormer/lid"]
        self.assertTrue(any(r["Basis"] == "unavailable" for r in lid))
        self.assertFalse(any(r["Quantity"] in {"GrossArea", "NetArea", "Depth"} for r in lid))

    def test_stock(self):
        model, reports = self.issue("beams", (EXAMPLES / "stock.slopifc").read_text(encoding="utf-8"))
        profiles = [p for p in model.by_type("IfcProfileDef") if p.ProfileName == "WF500"]
        self.assertEqual(len(profiles), 1)
        self.assertEqual(sorted((r["Profile"], r["Length_mm"]) for r in reports["schedule"]),
                         [("WF500", "6000"), ("WF500", "7000")])
        bolts = [r for r in rows(cli("schedule", EXAMPLES / "bolts.slopifc").stdout) if r["Role"] == "BOLT"]
        self.assertEqual([(r["NominalDiameter_mm"], r["NominalLength_mm"]) for r in bolts], [("12", "40")] * 2)

    def test_room_warnings(self):
        source = (EXAMPLES / "orders.slopifc").read_text(encoding="utf-8")
        entry = self.folder / "rooms.slopifc"
        for offset, allow, warn in ((4, False, False), (3, False, True), (3, True, False)):
            text = source.replace("move(4m, 100mm)", f"move({offset}m, 100mm)")
            if allow:
                text = text.replace("label, from: ground", "label, allow_overlap: true, from: ground")
            entry.write_text(text, encoding="utf-8")
            result = cli("schedule", entry)
            self.assertEqual("overlap by 3 m²" in result.stderr.decode(), warn)
            self.assertEqual({r["Room"]: r["Footprint_m2"] for r in rows(result.stdout) if r["Room"]},
                             {"Meeting": "12", "Studio": "12"})


if __name__ == "__main__":
    unittest.main()
