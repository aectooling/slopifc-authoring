"""Run with python tests/drawings.py after installing reportlab, pypdf and pymupdf."""
import csv
import hashlib
import json
from pathlib import Path
import tempfile
import sys
import unittest

import pymupdf as pdf
from PIL import Image
from pypdf import PdfReader, PdfWriter
from pypdf.annotations import Link
from pypdf.generic import NameObject, TextStringObject
from reportlab.pdfgen.canvas import Canvas

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from scripts.publish_drawings import A1, mm, publish
from scripts.check_drawings import check
from scripts.drawing_paper import SIZES, paper_for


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
        self.issue["ifc_sha256"] = self.manifest["ifc_sha256"]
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

    def register(self, pack, number, **extra):
        self.write(pack + "/sheets.json", [dict(number=number, title="Ground floor",
                                                 subtitle="North, block C", scale="1:100", **extra)])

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
        Image.new("RGBA", (20, 20), (255, 0, 0, 0)).save(self.root / "render.png")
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
        with pdf.open(self.out / "DC-01-P01.pdf") as issued:
            self.assertEqual(issued[0].get_pixmap().pixel(650, 800), (255, 255, 255))

    def test_missing_or_misspelled_pin(self):
        pin = self.issue.pop("ifc_sha256")
        self.write("issue.json", self.issue)
        self.rejects("supply ifc_sha256")
        self.register("A", "A-101", ifc_sha265=pin)
        self.rejects("unsupported fields ifc_sha265")
        self.register("A", "A-101", ifc_sha256=pin)
        self.rejects("M-101: supply")
        self.register("M", "M-101", ifc_sha256=pin)
        self.assertEqual(self.publish(), 2)

    def test_named_links_stay_with_their_source(self):
        for pack in ("A", "M"):
            doc = PdfWriter()
            source = PdfReader(self.root / pack / "pages.pdf")
            for _ in range(2):
                doc.add_page(source.pages[0])
            doc.add_named_destination("Detail", 1)
            link = doc.add_annotation(0, Link(rect=(75, 250, 110, 270), target_page_index=1))
            link[NameObject("/Dest")] = TextStringObject("Detail")
            doc.write(self.root / pack / "pages.pdf")
            self.write(pack + "/sheets.json", [
                dict(number=f"{pack}-{n}", title="Plan", subtitle="Detail", scale="1:50")
                for n in (101, 102)])
        self.assertEqual(self.publish(), 4)
        with pdf.open(self.out / "DC-01-P01.pdf") as combined:
            self.assertEqual(combined[0].get_links()[0]["page"], 1)
            self.assertEqual(combined[2].get_links()[0]["page"], 3)
        with pdf.open(self.out / "DC-01-M-P01.pdf") as mechanical:
            self.assertEqual(mechanical[0].get_links()[0]["page"], 1)

    def test_unsupported_revision_and_invisible_notes(self):
        self.register("A", "A-101", revision="C04", status="SUPERSEDED")
        self.rejects("unsupported fields revision, status")
        self.write("issue.json", {**self.issue, "notes": ["Hold for review"]})
        self.rejects("notes require a cover")

    def test_hidden_layers_and_review_comments(self):
        for layer in (True, False):
            with pdf.open() as doc:
                page = doc.new_page(width=A1[0], height=A1[1])
                if layer:
                    page.insert_text((200, 300), "Previous wall", oc=doc.add_ocg("Old", on=False))
                else:
                    page.add_freetext_annot((200, 300, 450, 350), "HOLD")
                doc.save(self.root / "A/pages.pdf")
            self.rejects("flatten CAD" if layer else "review annotations")

    def test_title_strip_and_graphics_state(self):
        for op in ["old text", "line", "unbalanced"]:
            c = Canvas(str(self.root / "M/pages.pdf"), pagesize=A1)
            if op == "old text":
                c.drawString(60 * mm, 30 * mm, "SUPERSEDED")
            elif op == "line":
                c.line(20 * mm, 50 * mm, 40 * mm, 20 * mm)
            else:
                c.addLiteral("q 0.5 0 0 0.5 0 0 cm")
            c.showPage()
            c.save()
            self.rejects("unbalanced" if op == "unbalanced" else "reserved title block")

    def test_issue_permissions_follow_siblings(self):
        self.publish()
        self.assertEqual(self.out.stat().st_mode, (self.root / "model").stat().st_mode)

    def test_wrong_page_size(self):
        self.page("M", (842, 595))
        self.rejects("A1 landscape")

    def test_issue_pack_sheet_overrides_and_scale(self):
        self.issue.update(paper="A3", orientation="portrait")
        self.issue["packs"][1].update(paper="ARCH D")
        self.write("issue.json", self.issue)
        self.page("A", (297 * mm, 420 * mm))
        c = Canvas(str(self.root / "M/pages.pdf"))
        for w, h in [(609.6, 914.4), (279.4, 215.9)]:
            c.setPageSize((w * mm, h * mm))
            c.line(25 * mm, 90 * mm, 125 * mm, 90 * mm)
            c.showPage()
        c.save()
        detail = dict(title="Roof detail", subtitle="Parapet", scale="1:5")
        self.write("M/sheets.json", [dict(detail, number="M-201"),
                                     dict(detail, number="M-202", paper="Letter", orientation="landscape")])
        self.assertEqual(self.publish(), 3)
        with (self.out / "register.csv").open(encoding="utf-8-sig") as f:
            rows = list(csv.DictReader(f))
        self.assertEqual([r["Scale"] for r in rows], ["1:100", "1:5", "1:5"])
        self.assertEqual([r["Paper"] for r in rows], ["A3", "ARCH D", "ANSI A"])
        self.assertEqual([r["Orientation"] for r in rows], ["portrait", "portrait", "landscape"])
        with pdf.open(self.out / "DC-01-P01.pdf") as combined, pdf.open(self.out / "DC-01-M-P01.pdf") as pack:
            for i, page in enumerate(combined):
                self.assertAlmostEqual(page.rect.width / mm, float(rows[i]["Width (mm)"]), places=3)
                self.assertAlmostEqual(page.rect.height / mm, float(rows[i]["Height (mm)"]), places=3)
                self.assertIn("SCALE AT " + rows[i]["Paper"], page.get_text())
                self.assertEqual(list(check(page)), [])
                if i:
                    self.assertEqual(pack[i-1].rect, page.rect)
                    self.assertEqual(pack[i-1].get_text(), page.get_text())
                    line = page.get_drawings()[0]["rect"]
                    self.assertAlmostEqual(line.width / mm, 100, places=3)
                    self.assertAlmostEqual(line.x0 / mm, 25, places=3)

    def test_mixed_register_link_rectangles_and_monochrome(self):
        Image.new("RGB", (32, 24), "blue").save(self.root / "cover.png")
        self.issue.update(paper="A4", cover_image="cover.png", notes=["Check scale before use"] * 5)
        self.issue["packs"] = self.issue["packs"][:1]
        self.write("issue.json", self.issue)
        sheets = []
        c = Canvas(str(self.root / "A/pages.pdf"))
        for name in SIZES:
            for orientation in ("portrait", "landscape"):
                row = dict(number=f"A-{len(sheets)+1:03d}", title="Building section",
                           subtitle="Grid 5", scale="1:50", paper=name, orientation=orientation)
                sheets.append(row)
                c.setPageSize(paper_for(row).points)
                c.drawString(50 * mm, 88 * mm, "Body")
                c.showPage()
        c.save()
        self.write("A/sheets.json", sheets)
        covers = self.publish() - len(sheets)
        self.assertGreater(covers, 1)
        with pdf.open(self.out / "DC-01-P01.pdf") as doc:
            dests = []
            for page in doc:
                self.assertEqual(list(check(page)), [], page.get_label())
                if page.number < covers:
                    self.assertAlmostEqual(page.rect.width / mm, 297, places=3)
                    for link in page.get_links():
                        dest = doc[link["page"]]
                        dests.append(dest.get_label())
                        self.assertIn(dest.get_label(), page.get_textbox(link["from"]))
                        back, = dest.get_links()
                        self.assertEqual(back["page"], page.number)
                        self.assertIn(dest.get_label(), dest.get_textbox(back["from"]))
                # A saturated cover must also print with neutral grays.
                pixels = page.get_pixmap(matrix=pdf.Matrix(.2, .2)).samples
                self.assertEqual(pixels[0::3], pixels[1::3])
                self.assertEqual(pixels[0::3], pixels[2::3])
            self.assertEqual(dests, [s["number"] for s in sheets])

    def test_invalid_paper_and_wrong_orientation(self):
        for value in ("A99", [], None):
            self.write("issue.json", {**self.issue, "paper": value})
            self.rejects("Unknown paper")
        self.write("issue.json", {**self.issue, "orientation": "sideways"})
        self.rejects("landscape or portrait")
        self.write("issue.json", {**self.issue, "orientation": "portrait"})
        self.rejects("A-101.*A1 portrait")

    def test_non_a1_reserved_strip_and_crop(self):
        self.register("A", "A-101", paper="A4", orientation="portrait")
        c = Canvas(str(self.root / "A/pages.pdf"), pagesize=(210*mm, 297*mm))
        c.line(30*mm, 42*mm, 110*mm, 42*mm)
        c.showPage()
        c.save()
        self.rejects("reserved title block")
        self.page("A", (210*mm, 297*mm))
        writer = PdfWriter()
        page = writer.add_page(PdfReader(self.root / "A/pages.pdf").pages[0])
        page.cropbox.lower_left = (0, 5*mm)
        writer.write(self.root / "A/pages.pdf")
        self.rejects("A4 portrait")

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

    def test_identity_is_an_exact_unicode_key(self):
        self.write("model/manifest.json", {**self.manifest, "identity": "葦岸-01"})
        self.write("issue.json", {**self.issue, "identity": "葦岸-01 "})
        self.rejects("saved build")
        self.write("issue.json", {**self.issue, "identity": "葦岸-01"})
        self.assertEqual(self.publish(), 2)

    def test_unsupported_printed_text_names_the_field(self):
        self.write("issue.json", {**self.issue, "project": "葦岸"})
        self.rejects("WinAnsi.*project")


if __name__ == "__main__":
    unittest.main()
