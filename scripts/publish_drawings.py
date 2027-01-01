"""Publish drawing packs at their original paper sizes from vector PDFs and a slopifc build."""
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
from PIL import Image
from pypdf import PdfReader, PdfWriter
from pypdf.annotations import Link
from pypdf.generic import NameObject
from reportlab.lib.units import mm
from reportlab.lib.utils import ImageReader, simpleSplit
from reportlab.pdfgen.canvas import Canvas

if __package__:
    from .drawing_paper import BORDER, DEFAULT, TITLE_TOP, paper_for
else:
    from drawing_paper import BORDER, DEFAULT, TITLE_TOP, paper_for


A1 = DEFAULT.points
INK, MUTED, FAINT = 0, .25, .65  # PDF DeviceGray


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


def check_page(page, rendered, number, paper):
    # Cropping or rotating a sheet at merge time can silently invalidate the scale.
    for box in [page.mediabox, page.cropbox, page.trimbox]:
        if page.rotation or page.user_unit != 1 or not paper.matches(box):
            raise ValueError(f"{number}: supply an uncropped, unrotated {paper.name} "
                             f"{paper.orientation} page ({paper.dimensions}). "
                             f"Source is {float(page.mediabox.width)/mm:.1f} x "
                             f"{float(page.mediabox.height)/mm:.1f} mm")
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
    block = pdf.Rect(BORDER * mm, (paper.height - TITLE_TOP) * mm,
                     (paper.width - BORDER) * mm, (paper.height - BORDER) * mm)
    if (rendered.get_text(clip=block).strip() or
            rendered.get_pixmap(clip=block, colorspace=pdf.csGRAY).samples.strip(b"\xff")):
        raise ValueError(f"{number}: source content in the reserved title block")


def collect(base, issue, model_hash, issue_paper):
    sheets, seen, packs = [], set(), set()
    for pack in issue["packs"]:
        check_keys(pack, {"code", "discipline", "sources", "paper", "orientation"}, "Pack")
        pack_paper = paper_for(pack, issue_paper)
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
                    check_keys(row, {"number", "title", "scale", "subtitle", "ifc_sha256",
                                     "paper", "orientation"},
                               f"{source} page {i + 1}")
                    number = code(row, "number")
                    if "ifc_sha256" not in row and "ifc_sha256" not in issue:
                        raise ValueError(f"{number}: supply ifc_sha256 on the issue or each sheet")
                    if row.get("ifc_sha256", model_hash) != model_hash:
                        raise ValueError(f"{number}: drawing references a different IFC")
                    if number.casefold() in seen:
                        raise ValueError(f"Duplicate sheet {number}")
                    seen.add(number.casefold())
                    paper = paper_for(row, pack_paper)
                    check_page(page, doc[i], number, paper)
                    sheets.append(dict(pack=key, discipline=discipline, number=number, paper=paper,
                                       title=field(row, "title"), scale=field(row, "scale"),
                                       subtitle=field(row, "subtitle"), page=page,
                                       links=source_links(page, number, i)))
    if not sheets:
        raise ValueError("No drawings to publish")
    return sheets


class Sheet:
    """Paper coordinates in millimetres from the bottom left. Never scale the source."""
    def __init__(self, paper):
        self.paper = paper
        self.stream = BytesIO()
        self.c = Canvas(self.stream, pagesize=paper.points, invariant=1)
        self.c.scale(mm, mm)

    def line(self, x, y, xx, yy, width=0.25, gray=INK):
        self.c.setStrokeGray(gray)
        self.c.setLineWidth(width)
        self.c.line(x, y, xx, yy)

    def text(self, x, y, label, width, size=4, gray=INK, bold=False):
        font = "Helvetica-Bold" if bold else "Helvetica"
        length = self.c.stringWidth(label, font, size)
        if length > width:
            size *= width / length
        if size < 2.5:
            raise ValueError(f"Field too long for {self.paper.name} {self.paper.orientation}: {label}")
        self.c.setFont(font, size)
        self.c.setFillGray(gray)
        self.c.drawString(x, y, label)

    def title(self, issue, row, model):
        paper = self.paper
        width = paper.width - 2 * BORDER
        self.c.setStrokeGray(INK)
        self.c.setLineWidth(0.5)
        self.c.rect(BORDER, BORDER, width, paper.height - 2 * BORDER, stroke=1, fill=0)
        self.line(BORDER, TITLE_TOP, BORDER + width, TITLE_TOP, 0.55)

        # Use two tiers on narrow sheets. Column boundaries also locate the
        # return link, so clicking the number works at either orientation.
        compact = paper.width < 550
        if compact:
            grid = [[("brand", 22), ("project", 29), ("scale", 20), ("number", 19), ("rev", 10)],
                    [("title", 58), ("status", 42)]]
            self.line(BORDER, 34, BORDER + width, 34)
        else:
            grid = [[("brand", 108), ("project", 140), ("title", 218), ("status", 161),
                     ("scale", 71), ("number", 77), ("rev", 42)]]
        fields = {
            "project": ("PROJECT", issue["project"], issue["date"]),
            "title": ("DRAWING TITLE", row["title"], row["subtitle"]),
            "status": ("ISSUE STATUS", issue["status"], "IFC SHA-256   /   " + model["ifc_sha256"][:16]),
            "scale": ("SCALE AT " + paper.name, row["scale"], "PRINT AT 100%"),
            "number": ("DRAWING NUMBER", row["number"], None),
            "rev": ("REV", issue["revision"], None),
        }
        tiers = [(34, TITLE_TOP), (BORDER, 34)] if compact else [(BORDER, TITLE_TOP)]
        for (y0, y1), columns in zip(tiers, grid):
            x = BORDER
            unit = width / sum(weight for _, weight in columns)
            for key, weight in columns:
                w = weight * unit
                if key == "brand":
                    self.brand(x, y0, w, y1 - y0, issue["code"], row["discipline"], compact)
                else:
                    if x > BORDER:
                        self.line(x, y0, x, y1)
                    if key == "number":
                        row["number_rect"] = (x, y0, x + w, y1)
                    self.title_cell(key, fields[key], x, y0, w, compact)
                x += w
        self.c.showPage()
        self.c.save()
        return PdfReader(self.stream).pages[0]

    def brand(self, x, y, width, height, code, discipline, compact):
        pad = 2 if compact else 6
        w = width - 2 * pad
        paper = self.paper
        label = f"{paper.name} / {paper.dimensions}"
        if not compact:
            label = "DRAWING SET   /   " + label
        self.text(x + pad, y + .73 * height, code, w, 3.3 if compact else 5, bold=True)
        self.text(x + pad, y + .42 * height, discipline.upper(), w, 4 if compact else 6.6, bold=True)
        self.text(x + pad, y + .15 * height, label, w, 2.8 if compact else 3.2)

    def title_cell(self, key, field, x, y, width, compact):
        heading, value, note = field
        pad = 2 if compact else 6
        x, w = x + pad, width - 2 * pad
        self.text(x, y + (17.5 if compact else 37), heading, w, 2.6 if compact else 3.3, MUTED, True)
        if note is None:
            size = 13 if key == "number" else 10.5
            self.text(x, y + (6 if compact else 15), value, w, size * (.55 if compact else 1), bold=True)
            return
        size = {"status": 5.1, "scale": 6.7}.get(key, 8)
        self.text(x, y + (10.5 if compact else 22), value, w, size * (.6 if compact else 1), bold=True)
        if compact and self.c.stringWidth(note, "Helvetica", 2.5) > w:
            lines = simpleSplit(note, "Helvetica", 2.5, w)
            if len(lines) > 2:
                raise ValueError(f"Title block field too long: {note}")
            for i, line in enumerate(lines):
                self.text(x, y + 6.5 - i * 3.5, line, w, 2.5)
        else:
            self.text(x, y + (3.5 if compact else 7), note, w, 3 if compact else 4)


class Register:
    """Lay out the register once, then use the same row boxes for ink and links."""
    def __init__(self, paper, notes):
        self.paper = paper
        self.side_by_side = paper.width >= 550 and paper.orientation == "landscape"
        s = self.factor = max(.6, min(1.25, min(paper.width / 841, paper.height / 594)))
        self.margin = max(18, 26 * s)
        self.top = paper.height - self.margin
        available = paper.width - 2 * self.margin
        self.note_size = max(2.75, 5.3 * s)
        if len(notes) > 5:
            raise ValueError("The cover allows at most five issue notes")
        note_width = available * .56 if self.side_by_side else available
        self.notes = [simpleSplit(field({"note": n}, "note"), "Helvetica",
                                  self.note_size, note_width - 17 * s) for n in notes]
        note_height = sum((len(lines) * 1.35 + .65) * self.note_size for lines in self.notes)
        if self.side_by_side:
            self.x = self.margin + .59 * available
            self.table_top = self.top - 48 * s
            self.image = (self.margin, TITLE_TOP + 38 * s + note_height, note_width,
                          self.top - TITLE_TOP - 118 * s - note_height)
        else:
            self.x = self.margin
            self.table_top = self.top - 112 * s - note_height
            self.image = (self.margin + .65 * available, self.top - 53 * s,
                          .35 * available, 53 * s)
        self.width = paper.width - self.margin - self.x
        self.pitch = 16 * s
        self.capacity = int((self.table_top - TITLE_TOP - 16 * s) / self.pitch)
        if self.capacity < 1 or self.image[3] < 20:
            raise ValueError(f"Shorten the issue notes to fit the {paper.name} register")

    def heading(self, sheet, issue, image):
        x, top, s = self.margin, self.top, self.factor
        width = self.image[2] if self.side_by_side else self.image[0] - x - 8 * s
        sheet.text(x, top - 8*s, issue["code"] + "    /    " + issue["date"], width, 5*s, bold=True)
        sheet.text(x, top - 36*s, issue["project"], width, 22*s, bold=True)
        sheet.text(x, top - 52*s, issue["status"], width, 7*s, bold=True)
        # Composite transparent pixels on white before embedding a grayscale cover.
        with Image.open(image) as source:
            rgba = source.convert("RGBA")
            gray = Image.new("L", source.size, 255)
            gray.paste(rgba.convert("L"), mask=rgba.getchannel("A"))
        sheet.c.drawImage(ImageReader(gray), *self.image, preserveAspectRatio=True, anchor="c")
        y = self.image[1] - 10*s
        if self.side_by_side:
            sheet.line(self.x - 13*s, TITLE_TOP + 15*s, self.x - 13*s, top, .32, FAINT)
        else:
            width = self.width
        sheet.line(x, y, x + width, y, .6)
        for i, lines in enumerate(self.notes, 1):
            y -= self.note_size * 2
            sheet.text(x, y, f"{i:02d}", 12*s, self.note_size, bold=True)
            for j, line in enumerate(lines):
                if j:
                    y -= self.note_size * 1.35
                sheet.text(x + 17*s, y, line, width - 17*s, self.note_size)

    def page(self, issue, rows, model, image, index, total):
        sheet = Sheet(self.paper)
        self.heading(sheet, issue, image)
        x, top, w, s = self.x, self.table_top, self.width, self.factor
        sheet.text(x, top + 30*s, "Drawing register", .36*w, 10*s, bold=True)
        sheet.text(x + .38*w, top + 30*s, "Select a row to open the sheet", .46*w, 4.2*s, MUTED)
        sheet.text(x + .86*w, top + 30*s, f"{index:02d} / {total:02d}", .14*w, 5.4*s, bold=True)
        sheet.line(x, top + self.pitch, x + w, top + self.pitch, .6)
        sheet.line(x, top, x + w, top, .35)
        columns = [(0, .14, "NUMBER"), (.14, .54, "DRAWING"), (.68, .14, "PAPER"), (.82, .18, "SCALE")]
        for offset, width, label in columns:
            sheet.text(x + offset*w + 3*s, top + 6*s, label, width*w - 6*s, max(2.5, 3.6*s), bold=True)
        targets = []
        for j, row in enumerate(rows):
            y = top - (j + 1) * self.pitch
            paper = row["paper"]
            values = [row["number"], row["title"], paper.name + " " + paper.orientation[0].upper(), row["scale"]]
            for col, ((offset, width, _), value) in enumerate(zip(columns, values)):
                sheet.text(x + offset*w + 3*s, y + 5*s, value, width*w - 6*s, 4.5*s, bold=col == 0)
            sheet.line(x, y, x + w, y, .22, FAINT)
            targets.append((row["number"], (x, y, x + w, y + self.pitch)))
        item = dict(pack="", discipline="General", number=f"G-{index:03d}", title="Drawing register",
                    subtitle=issue["project"], scale="NTS", targets=targets, paper=self.paper)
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
        points = tuple(n * mm for n in rect)
        annotation = writer.add_annotation(src, Link(rect=points, target_page_index=dest))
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
        for number, rect in row.get("targets", []):
            dest = indices[number]
            link(i, dest, rect)
            link(dest, i, rows[dest]["number_rect"])
    writer.write(path)


def publish(register, output):
    base = register.parent
    issue = load(register)
    if output.exists():
        raise FileExistsError(f"Choose a new output directory: {output}")
    check_keys(issue, {"code", "project", "revision", "date", "status", "identity", "build",
                       "ifc_sha256", "packs", "cover_image", "notes", "paper", "orientation"}, "Issue")
    paper = paper_for(issue)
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
    rows = collect(base, issue, model["ifc_sha256"], paper)
    for row in rows:
        row["overlay"] = Sheet(row["paper"]).title(issue, row, model)
    if issue.get("cover_image"):
        images = issue["cover_image"]
        if isinstance(images, str):
            images = [images]
        layout = Register(paper, issue.get("notes", []))
        count = (len(rows) + layout.capacity - 1) // layout.capacity
        length = (len(rows) + count - 1) // count
        chunks = [rows[i:i+length] for i in range(0, len(rows), length)]
        covers = [layout.page(issue, part, model, base / images[(i-1) % len(images)], i, len(chunks))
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
            scale = "Scale at A1" if all(r["paper"] == DEFAULT for r in rows) else "Scale"
            w.writerow(["Page", "Pack", "Drawing", "Title", scale, "Revision",
                        "Date", "Status", "IFC SHA-256", "Paper", "Orientation", "Width (mm)", "Height (mm)"])
            for i, r in enumerate(rows, 1):
                stock = r["paper"]
                w.writerow([i, r["pack"], r["number"], r["title"], r["scale"], revision,
                            issue["date"], issue["status"], model["ifc_sha256"], stock.name,
                            stock.orientation, stock.width, stock.height])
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
