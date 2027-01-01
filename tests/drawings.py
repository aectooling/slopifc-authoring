"""Run with python tests/drawings.py after installing reportlab and pypdf."""
import csv
import hashlib
import json
from pathlib import Path
import tempfile
import sys
import unittest

from pypdf import PdfReader
from reportlab.pdfgen.canvas import Canvas

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from publish_drawings import A1, mm, publish


class DrawingTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.out = self.root / "out"
        self.issue = dict(code="DC-01", revision="P01", identity="trial", build="model",
                          project="Model trial", status="For coordination", date="01 JAN 2027",
                          packs=[dict(discipline="Architecture", code="A", sources=["A"]),
                                 dict(discipline="Services", code="M", sources=["M"])])
        self.manifest = {"identity": "trial"}
        (self.root / "model").mkdir()
        for file, key in [("model.ifc", "ifc_sha256"), ("plan.json", "plan_sha256")]:
            (self.root / "model" / file).write_bytes(file.encode())
            self.manifest[key] = hashlib.sha256(file.encode()).hexdigest()
        self.write("model/manifest.json", self.manifest)
        self.write("issue.json", self.issue)
        for pack in ("A", "M"):
            (self.root / pack).mkdir()
            self.page(pack)
            self.register(pack, pack + "-101")

    def write(self, path, data):
        (self.root / path).write_text(json.dumps(data), encoding="utf-8")

    def page(self, pack, size=A1):
        c = Canvas(str(self.root / pack / "pages.pdf"), pagesize=size)
        c.drawString(50 * mm, 88 * mm, "Drawing " + pack)
        c.line(50 * mm, 90 * mm, 150 * mm, 90 * mm)
        c.showPage()
        c.save()

    def register(self, pack, number):
        self.write(pack + "/sheets.json", [dict(number=number, title="Ground floor",
                                                 subtitle="North, block C", scale="1:100")])

    def publish(self):
        return publish(self.root / "issue.json", self.out)

    def test_merged_and_discipline_files(self):
        self.assertEqual(self.publish(), 2)
        combined = PdfReader(self.out / "DC-01-P01.pdf")
        self.assertEqual(len(combined.pages), 2)
        for i, pack in enumerate(("A", "M")):
            page = combined.pages[i]
            self.assertAlmostEqual(float(page.mediabox.width) / mm, 841, places=3)
            text = page.extract_text()
            self.assertIn("Drawing " + pack, text)
            self.assertIn(pack + "-101", text)
            self.assertIn(self.manifest["ifc_sha256"][:16], text)
            moves = [(float(x) / mm, float(y) / mm) for operands, op in page.get_contents().operations
                     if op == b"m" for x, y in [operands]]
            self.assertTrue(any(abs(x - 50) < 0.001 and abs(y - 90) < 0.001 for x, y in moves))
            separate = PdfReader(self.out / f"DC-01-{pack}-P01.pdf")
            self.assertEqual(len(separate.pages), 1)
            self.assertEqual(separate.pages[0].extract_text(), text)
        with (self.out / "register.csv").open(encoding="utf-8-sig") as f:
            self.assertEqual([r["Drawing"] for r in csv.DictReader(f)], ["A-101", "M-101"])
        with self.assertRaises(FileExistsError):
            self.publish()

    def rejects(self, message):
        with self.assertRaisesRegex(ValueError, message):
            self.publish()
        self.assertFalse(self.out.exists())

    def test_duplicate_numbers_across_disciplines(self):
        self.register("M", "a-101")
        self.rejects("Duplicate sheet")

    def test_register_navigation_and_discipline_labels(self):
        from PIL import Image
        Image.new("RGB", (20, 20)).save(self.root / "render.png")
        self.write("issue.json", {**self.issue, "cover_image": ["render.png"]})
        self.assertEqual(self.publish(), 3)
        doc = PdfReader(self.out / "DC-01-P01.pdf")
        self.assertEqual(doc.page_labels, ["G-001", "A-101", "M-101"])
        for i in (1, 2):
            link = doc.pages[0].annotations[i - 1].get_object()
            self.assertEqual(link["/Dest"][0], doc.pages[i].indirect_reference)
            back = doc.pages[i].annotations[0].get_object()
            self.assertEqual(back["/Dest"][0], doc.pages[0].indirect_reference)
        subset = PdfReader(self.out / "DC-01-A-P01.pdf")
        self.assertEqual(subset.page_labels, ["A-101"])
        self.assertFalse(subset.pages[0].annotations)

    def test_wrong_page_size(self):
        self.page("M", (842, 595))
        self.rejects("A1 landscape")

    def test_missing_sheet(self):
        self.write("A/sheets.json", [])
        self.rejects("register count")

    def test_model_mismatch(self):
        (self.root / "model/model.ifc").write_bytes(b"superseded")
        self.rejects("does not match")

    def test_outdated_issue_or_single_drawing(self):
        self.write("issue.json", {**self.issue, "ifc_sha256": "old"})
        self.rejects("issue references a different IFC")
        self.write("issue.json", self.issue)
        self.write("M/sheets.json", [dict(number="M-101", ifc_sha256="old")])
        self.rejects("M-101: drawing references a different IFC")

    def test_unissued_model(self):
        self.write("model/manifest.json", {**self.manifest, "draft": True})
        self.rejects("saved build")


if __name__ == "__main__":
    unittest.main()
