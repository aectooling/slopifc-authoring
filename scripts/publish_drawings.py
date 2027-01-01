"""Publish A1 drawing packs from vector PDFs, an issue register and a slopifc build."""
import argparse
import csv
from hashlib import sha256
from io import BytesIO
import json
from pathlib import Path
import re
import shutil
from uuid import uuid4

import pymupdf as pdf
from pypdf import PdfReader, PdfWriter
from pypdf.annotations import Link
from pypdf.generic import NameObject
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
    try:
        value.encode("cp1252")  # The standard PDF fonts use WinAnsi.
    except UnicodeEncodeError as exc:
        raise ValueError(f"Use WinAnsi characters in the printed {key} field: {value!r}") from exc
    return value.strip()


def code(record, key):
    value = field(record, key)
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]*", value):
        raise ValueError(f"Invalid {key}: {value!r}")
    return value


def check_keys(record, allowed, context):
    if not isinstance(record, dict):
        raise ValueError(f"{context}: expected a JSON object")
    extra = sorted(record.keys() - allowed)
    if extra:
        raise ValueError(f"{context}: unsupported fields {', '.join(extra)}")


def link_target(annotation):
    action = annotation.get("/A")
    if action is not None and action.get_object().get("/S") == "/GoTo":
        return action.get_object(), "/D"
    return annotation, "/Dest"


def source_links(page, number, index):
    offsets = {}
    for pos, ref in enumerate(page.annotations or []):
        annotation = ref.get_object()
        if annotation.get("/Subtype") != "/Link":
            raise ValueError(f"{number}: remove review annotations and form fields")
        # Resolve names against the source catalogue before independent packs
        # can collide on a destination such as "Sheet2" in the combined file.
        link, key = link_target(annotation)
        if key not in link:
            continue
        target = link[key]
        if isinstance(target, str):
            destination = page.pdf.named_destinations.get(target)
            if destination is None:
                raise ValueError(f"{number}: unknown link destination {target}")
            link[NameObject(key)] = destination.dest_array
        target = link[key]
        if not isinstance(target, list) or not target:
            raise ValueError(f"{number}: invalid internal link")
        dest = page.pdf.get_page_number(target[0].get_object())
        if dest is None or dest < 0:
            raise ValueError(f"{number}: unresolved internal link")
        offsets[pos] = dest - index
    return offsets


def check_page(page, rendered, number):
    # Cropping or rotating a sheet at merge time can silently invalidate the scale.
    for box in [page.mediabox, page.cropbox, page.trimbox]:
        if (page.rotation or page.user_unit != 1 or
                any(abs(float(a) - b) > 0.2 * mm for a, b in zip(box, (0, 0, *A1)))):
            raise ValueError(f"{number}: supply an uncropped, unrotated A1 landscape page")
    # An unmatched graphics state can carry a transform into the overlay.
    contents = page.get_contents()
    depth = 0
    for _, op in contents.operations if contents is not None else ():
        depth += (op == b"q") - (op == b"Q")
        if depth < 0:
            break
    if depth:
        raise ValueError(f"{number}: unbalanced PDF graphics state, re-export the sheet")
    # Check actual ink as well as searchable text. A white mask can hide old
    # revision text on paper while leaving it searchable in the issued file.
    block = pdf.Rect(12 * mm, 537 * mm, 829 * mm, 582 * mm)
    if (rendered.get_text(clip=block).strip() or
            rendered.get_pixmap(clip=block, colorspace=pdf.csGRAY).samples.strip(b"\xff")):
        raise ValueError(f"{number}: source content in the reserved title block")


def collect(base, issue, model_hash):
    sheets, seen, packs = [], set(), set()
    for pack in issue["packs"]:
        check_keys(pack, {"code", "discipline", "sources"}, "Pack")
        key, discipline = code(pack, "code"), field(pack, "discipline")
        if key.casefold() in packs:
            raise ValueError(f"Duplicate pack {key}")
        packs.add(key.casefold())
        pack["code"] = key
        if not isinstance(pack["sources"], list) or not pack["sources"]:
            raise ValueError(f"Empty pack {key}")
        for source in pack["sources"]:
            directory = base / source
            rows = load(directory / "sheets.json")
            data = (directory / "pages.pdf").read_bytes()
            reader = PdfReader(BytesIO(data))
            if "/OCProperties" in reader.trailer["/Root"]:
                raise ValueError(f"{source}: flatten CAD layers before publishing")
            if not isinstance(rows, list) or not rows or len(rows) != len(reader.pages):
                raise ValueError(f"{source}: register count must match PDF pages")
            with pdf.open(stream=data, filetype="pdf") as doc:
                for i, (row, page) in enumerate(zip(rows, reader.pages)):
                    check_keys(row, {"number", "title", "scale", "subtitle", "ifc_sha256"},
                               f"{source} page {i + 1}")
                    number = code(row, "number")
                    if "ifc_sha256" not in row and "ifc_sha256" not in issue:
                        raise ValueError(f"{number}: supply ifc_sha256 on the issue or each sheet")
                    if row.get("ifc_sha256", model_hash) != model_hash:
                        raise ValueError(f"{number}: drawing references a different IFC")
                    if number.casefold() in seen:
                        raise ValueError(f"Duplicate sheet {number}")
                    seen.add(number.casefold())
                    check_page(page, doc[i], number)
                    sheets.append(dict(pack=key, discipline=discipline, number=number,
                                       title=field(row, "title"), scale=field(row, "scale"),
                                       subtitle=field(row, "subtitle"), page=page,
                                       links=source_links(page, number, i)))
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
    sheet.c.drawImage(str(image), 26, 163, 445, 323, preserveAspectRatio=True, anchor="c", mask="auto")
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
    def link(src, dest, rect):
        annotation = writer.add_annotation(src, Link(rect=rect, target_page_index=dest))
        # pypdf 5 and 6 can write an integer, valid only for remote destinations.
        annotation["/Dest"][0] = writer.pages[dest].indirect_reference

    # Add both directions only to the combined set, after every page exists.
    indices = {r["number"]: i for i, r in enumerate(rows)}
    for i, row in enumerate(rows):
        # Source pages remain contiguous in each output. Earlier pypdf versions
        # otherwise retain detached copies of forward-referenced pages.
        for pos, offset in row.get("links", {}).items():
            annotation = writer.pages[i].annotations[pos].get_object()
            target, key = link_target(annotation)
            target[key][0] = writer.pages[i + offset].indirect_reference
        for j, number in enumerate(row.get("targets", [])):
            dest = indices[number]
            y = 509 - j * 16
            link(i, dest, (497*mm, (y-5)*mm, 814*mm, (y+11)*mm))
            link(dest, i, (710*mm, 12*mm, 787*mm, 57*mm))
    writer.write(path)


def publish(register, output):
    base = register.parent
    issue = load(register)
    if output.exists():
        raise FileExistsError(f"Choose a new output directory: {output}")
    check_keys(issue, {"code", "project", "revision", "date", "status", "identity", "build",
                       "ifc_sha256", "packs", "cover_image", "notes"}, "Issue")
    if "notes" in issue and not isinstance(issue["notes"], list):
        raise ValueError("Use a list of issue notes")
    if issue.get("notes") and not issue.get("cover_image"):
        raise ValueError("Issue notes require a cover_image")
    prefix, revision = code(issue, "code"), code(issue, "revision")
    for key in ("project", "status", "date"):
        issue[key] = field(issue, key)
    build = base / issue["build"]
    model = load(build / "manifest.json")
    # Identity is an exact key in the build manifest, never printed on paper.
    identity = issue.get("identity")
    if (not isinstance(identity, str) or not identity.strip() or
            model.get("draft") or model.get("identity") != identity):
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
    # Inherit ordinary project-folder permissions on shared drives. A renamed
    # private temporary directory would remain private after publication.
    temp = output.parent / f".publishing-{uuid4().hex}"
    temp.mkdir()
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
    try:
        total = publish(args.register, args.output)
    except (ValueError, OSError, KeyError) as exc:
        parser.error(str(exc))
    print(f"{total} sheets published in {args.output}")
