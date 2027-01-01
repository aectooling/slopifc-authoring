"""Publish A1 drawing packs from vector PDFs, an issue register and a slopifc build."""
import argparse
import csv
from hashlib import sha256
from io import BytesIO
import json
from pathlib import Path
import re
import shutil
import tempfile

from pypdf import PdfReader, PdfWriter
from pypdf.annotations import Link
from reportlab.lib.colors import HexColor
from reportlab.lib.units import mm
from reportlab.pdfgen.canvas import Canvas


A1 = (841 * mm, 594 * mm)
INK, FAINT, MUTED, WHITE = "#17323b", "#d2dcda", "#495e63", "#ffffff"
TEAL, COPPER = "#007b78", "#c95d2e"


def load(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def digest(path):
    with path.open("rb") as f:
        h = sha256()
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
        return h.hexdigest()


def field(record, key):
    value = record.get(key)
    if not isinstance(value, str) or not value.strip() or not value.isprintable():
        raise ValueError(f"Missing or invalid {key} in {record!r}")
    value.strip().encode("cp1252")  # The standard PDF fonts use WinAnsi.
    return value.strip()


def code(record, key):
    value = field(record, key)
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]*", value):
        raise ValueError(f"Invalid {key}: {value!r}")
    return value


def check_page(page, number):
    # Cropping or rotating a sheet at merge time can silently invalidate the scale.
    for box in [page.mediabox, page.cropbox, page.trimbox]:
        if (page.rotation or page.user_unit != 1 or
                any(abs(float(a) - b) > 0.2 * mm for a, b in zip(box, (0, 0, *A1)))):
            raise ValueError(f"{number}: supply an uncropped, unrotated A1 landscape page")


def collect(base, issue, model_hash):
    sheets, seen, packs = [], set(), set()
    for pack in issue["packs"]:
        key, discipline = code(pack, "code"), field(pack, "discipline")
        if key.casefold() in packs:
            raise ValueError(f"Duplicate pack {key}")
        packs.add(key.casefold())
        pack["code"] = key
        if not pack["sources"]:
            raise ValueError(f"Empty pack {key}")
        for source in pack["sources"]:
            directory = base / source
            rows = load(directory / "sheets.json")
            reader = PdfReader(directory / "pages.pdf")
            if not rows or len(rows) != len(reader.pages):
                raise ValueError(f"{source}: register count must match PDF pages")
            for row, page in zip(rows, reader.pages):
                number = code(row, "number")
                if row.get("ifc_sha256", model_hash) != model_hash:
                    raise ValueError(f"{number}: drawing references a different IFC")
                if number.casefold() in seen:
                    raise ValueError(f"Duplicate sheet {number}")
                seen.add(number.casefold())
                check_page(page, number)
                sheets.append(dict(pack=key, discipline=discipline, number=number,
                                   title=field(row, "title"), scale=field(row, "scale"),
                                   subtitle=field(row, "subtitle"), page=page))
    if not sheets:
        raise ValueError("No drawings to publish")
    return sheets


class Sheet:
    """Paper coordinates in millimetres from the bottom left. Never scale the source."""
    def __init__(self):
        self.stream = BytesIO()
        self.c = Canvas(self.stream, pagesize=A1, invariant=1)
        self.c.scale(mm, mm)

    def rect(self, x, y, width, height, colour):
        self.c.setFillColor(HexColor(colour))
        self.c.rect(x, y, width, height, stroke=0, fill=1)

    def line(self, x, y, xx, yy, width=0.25, colour=INK):
        self.c.setStrokeColor(HexColor(colour))
        self.c.setLineWidth(width)
        self.c.line(x, y, xx, yy)

    def text(self, x, y, label, width, size=4, colour=INK, bold=False):
        font = "Helvetica-Bold" if bold else "Helvetica"
        length = self.c.stringWidth(label, font, size)
        if length > width:
            size *= width / length
        if size < 2.5:
            raise ValueError(f"Title block field too long: {label}")
        self.c.setFont(font, size)
        self.c.setFillColor(HexColor(colour))
        self.c.drawString(x, y, label)

    def title(self, issue, row, model):
        # One block across every sheet, independent of the authoring discipline.
        self.c.setStrokeColor(HexColor(INK))
        self.c.setLineWidth(0.5)
        self.c.rect(12, 12, 817, 570, stroke=1, fill=0)
        self.line(12, 57, 829, 57, 0.55)
        self.rect(12, 12, 108, 45, INK)
        self.rect(12, 12, 3.5, 45, COPPER)
        self.text(21, 45, issue["code"], 91, 5, WHITE, True)
        self.text(21, 31, row["discipline"].upper(), 94, 6.6, WHITE, True)
        self.text(21, 19, "DRAWING SET   /   A1   /   841 x 594 mm", 91, 3.2, WHITE)
        for x in (260, 478, 639, 710, 787):
            self.line(x, 12, x, 57)
        for x, heading in [(126, "PROJECT"), (266, "DRAWING TITLE"), (484, "ISSUE STATUS"),
                           (645, "SCALE AT A1"), (716, "DRAWING NUMBER"), (793, "REV")]:
            self.text(x, 49, heading, 64, 3.3, MUTED, True)
        self.text(126, 34, issue["project"], 128, 8, INK, True)
        self.text(126, 19, issue["date"], 126, 4)
        self.text(266, 34, row["title"], 206, 8, INK, True)
        self.text(266, 19, row["subtitle"], 206, 4.4)
        self.text(484, 35, issue["status"], 149, 5.1, COPPER, True)
        self.text(484, 19, "IFC SHA-256   /   " + model["ifc_sha256"][:16], 149, 3.5)
        self.text(645, 34, row["scale"], 59, 6.7, INK, True)
        self.text(645, 19, "PRINT AT 100%", 59, 3.4)
        self.text(716, 27, row["number"], 65, 13, TEAL, True)
        self.text(793, 27, issue["revision"], 30, 10.5, INK, True)
        self.c.showPage()
        self.c.save()
        return PdfReader(self.stream).pages[0]


def cover(issue, rows, model, image, index, total):
    sheet = Sheet()
    sheet.text(26, 558, issue["code"] + "    /    " + issue["date"], 350, 5, TEAL, True)
    sheet.text(26, 525, issue["project"], 443, 24, INK, True)
    sheet.text(26, 506, issue["status"], 445, 7, COPPER, True)
    sheet.c.drawImage(str(image), 26, 163, 445, 323, preserveAspectRatio=True, anchor="c")
    sheet.line(26, 150, 471, 150, 0.6, TEAL)
    for j, note in enumerate(issue.get("notes", [])):
        if j >= 5:
            raise ValueError("The cover allows at most five issue notes")
        line = field({"note": note}, "note")
        sheet.text(26, 132 - 13 * j, f"{j+1:02d}", 16, 4.6, TEAL, True)
        sheet.text(47, 132 - 13 * j, line, 424, 5.3)
    sheet.line(484, 72, 484, 565, 0.32, FAINT)
    sheet.text(497, 551, "Drawing register", 115, 10, INK, True)
    sheet.text(612, 551, "Select a row to open the sheet", 150, 4, MUTED)
    sheet.text(778, 551, f"{index:02d} / {total:02d}", 37, 5.4, TEAL, True)
    sheet.rect(497, 520, 317, 17, INK)
    for x, label in [(501, "NUMBER"), (540, "DRAWING"), (761, "SCALE")]:
        sheet.text(x, 526, label, 38, 3.6, WHITE, True)
    for j, item in enumerate(rows):
        y = 509 - j * 16
        sheet.text(501, y, item["number"], 36, 4.4, TEAL, True)
        sheet.text(540, y, item["title"], 214, 4.7)
        sheet.text(761, y, item["scale"], 51, 4.1)
        sheet.line(497, y - 5, 814, y - 5, 0.22, FAINT)
    number = f"G-{index:03d}"
    if any(s["number"].lower() == number.lower() for s in rows):
        raise ValueError(f"Duplicate sheet {number}")
    item = dict(pack="", discipline="General", number=number, title="Drawing register",
                subtitle=issue["project"], scale="NTS", targets=[r["number"] for r in rows])
    item["page"] = sheet.title(issue, item, model)
    return item


def write_pack(path, rows, issue):
    writer = PdfWriter()
    writer.add_metadata({"/Title": issue["project"] + " / " + path.stem,
                         "/Subject": issue["status"]})
    last = None
    for i, row in enumerate(rows):
        page = writer.add_page(row["page"])
        if "overlay" in row:
            page.merge_page(row["overlay"])
            page.compress_content_streams()
        writer.set_page_label(i, i, prefix=row["number"])
        if row["discipline"] != last:
            last = row["discipline"]
            parent = writer.add_outline_item(title=last, page_number=i)
        writer.add_outline_item(title=row["number"] + "   " + row["title"],
                                page_number=i, parent=parent)
    # Add both directions only to the combined set, after every page exists.
    indices = {r["number"]: i for i, r in enumerate(rows)}
    for i, row in enumerate(rows):
        for j, number in enumerate(row.get("targets", [])):
            dest = indices[number]
            y = 509 - j * 16
            writer.add_annotation(i, Link(rect=(497*mm, (y-5)*mm, 814*mm, (y+11)*mm),
                                          target_page_index=dest))
            writer.add_annotation(dest, Link(rect=(710*mm, 12*mm, 787*mm, 57*mm),
                                             target_page_index=i))
    writer.write(path)


def publish(register, output):
    base = register.parent
    issue = load(register)
    if output.exists():
        raise FileExistsError(f"Choose a new output directory: {output}")
    prefix, revision = code(issue, "code"), code(issue, "revision")
    for key in ("project", "status", "date", "identity"):
        issue[key] = field(issue, key)
    build = base / issue["build"]
    model = load(build / "manifest.json")
    if model.get("draft") or model["identity"] != issue["identity"]:
        raise ValueError("Choose a saved build with the registered project identity")
    for filename, key in [("model.ifc", "ifc_sha256"), ("plan.json", "plan_sha256")]:
        if digest(build / filename) != model[key]:
            raise ValueError(f"{filename} does not match the build manifest")
    if issue.get("ifc_sha256", model["ifc_sha256"]) != model["ifc_sha256"]:
        raise ValueError("The issue references a different IFC")
    rows = collect(base, issue, model["ifc_sha256"])
    for row in rows:
        row["overlay"] = Sheet().title(issue, row, model)
    if issue.get("cover_image"):
        images = issue["cover_image"]
        if isinstance(images, str):
            images = [images]
        count = (len(rows) + 26) // 27
        length = (len(rows) + count - 1) // count
        chunks = [rows[i:i+length] for i in range(0, len(rows), length)]
        covers = [cover(issue, part, model, base / images[(i-1) % len(images)], i, len(chunks))
                  for i, part in enumerate(chunks, 1)]
        rows = covers + rows
    if len({r["number"].lower() for r in rows}) != len(rows):
        raise ValueError("A drawing number conflicts with a register page")
    output.parent.mkdir(parents=True, exist_ok=True)
    temp = Path(tempfile.mkdtemp(dir=output.parent))
    try:
        write_pack(temp / f"{prefix}-{revision}.pdf", rows, issue)
        for pack in issue["packs"]:
            subset = [r for r in rows if r["pack"] == pack["code"]]
            write_pack(temp / f"{prefix}-{pack['code']}-{revision}.pdf", subset, issue)
        with (temp / "register.csv").open("w", newline="", encoding="utf-8-sig") as f:
            w = csv.writer(f)
            w.writerow(["Page", "Pack", "Drawing", "Title", "Scale at A1", "Revision",
                        "Date", "Status", "IFC SHA-256"])
            for i, r in enumerate(rows, 1):
                w.writerow([i, r["pack"], r["number"], r["title"], r["scale"], revision,
                            issue["date"], issue["status"], model["ifc_sha256"]])
        with (temp / "SHA256SUMS.txt").open("w", encoding="utf-8") as f:
            for p in sorted(temp.iterdir()):
                if p.name != "SHA256SUMS.txt":
                    f.write(f"{digest(p)}  {p.name}\n")
        temp.rename(output)
    finally:
        if temp.exists():
            shutil.rmtree(temp)
    return len(rows)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("register", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    print(f"{publish(args.register, args.output)} sheets published in {args.output}")
