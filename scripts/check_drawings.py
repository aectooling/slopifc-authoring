"""Flag small, overlapping and out-of-field labels in A1 PDFs for visual review."""
import argparse
from dataclasses import dataclass
from math import isfinite
from pathlib import Path

import pymupdf as pdf


MM = 72 / 25.4


@dataclass
class Label:
    text: str
    size: float
    box: pdf.Rect
    upright: bool

    def __str__(self):
        return f"{self.text[:55]!r} near ({self.box.x0/MM:.1f}, {self.box.y0/MM:.1f}) mm"


def labels(page):
    # Glyph boxes usually include line spacing. Use the body of the letters,
    # from just above the baseline to the cap height, to avoid flagging lines
    # of a paragraph. MuPDF folds adjacent runs into a line when possible.
    data = page.get_text("dict", flags=pdf.TEXTFLAGS_DICT & ~pdf.TEXT_PRESERVE_IMAGES)
    for block in data["blocks"]:
        for line in block.get("lines", []):
            dx, dy = line["dir"]
            for span in line["spans"]:
                text = span["text"].strip()
                if not text:
                    continue
                x, y = span["origin"]
                size = span["size"]
                box = pdf.Rect(span["bbox"])
                straight = abs(dx) < .001 or abs(dy) < .001
                if abs(dy) < .001:
                    box.y0, box.y1 = sorted((y, y - .70 * size * dx))
                elif abs(dx) < .001:
                    box.x0, box.x1 = sorted((x, x + .70 * size * dy))
                yield Label(text, size / MM, box, straight)


def check(page, source=False, minimum=2.5):
    if page.rotation or any(abs(n / MM - expected) > .2 for n, expected in
                            zip(page.rect, (0, 0, 841, 594))):
        yield "expected an unrotated 841 x 594 mm page"
        return
    if page.first_annot or page.first_widget:
        yield "review annotations or form fields are present"
    # PyMuPDF uses a top-left origin. The source field leaves space for the block.
    limits = (18, 19, 823, 528) if source else (12, 12, 829, 582)
    field = pdf.Rect(*(n * MM for n in limits)) + (-.5, -.5, .5, .5)
    items = sorted(labels(page), key=lambda t: t.box.x0)
    if not items:
        yield "no extractable labels, inspect the page manually"
    active = []
    for item in items:
        if item.size < minimum - .01:
            yield f"small type ({item.size:.2f} mm) {item}"
        if item.box not in field:
            yield f"outside field {item}"
        if not item.upright:
            continue  # Diagonal labels have large empty areas in their bounding boxes.
        active = [a for a in active if a.box.x1 > item.box.x0]
        for other in active:
            overlap = other.box & item.box
            if min(overlap.width, overlap.height) > .3 * MM:
                yield f"possible overlap {other} / {item}"
        active.append(item)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pdf", type=Path, nargs="+")
    parser.add_argument("--source", action="store_true", help="Reserve the publisher's title block")
    parser.add_argument("--minimum", type=float, default=2.5, help="Minimum plotted type size in mm")
    args = parser.parse_args()
    if not isfinite(args.minimum) or args.minimum <= 0:
        parser.error("Use a positive minimum text size")
    pages = flags = 0
    for path in args.pdf:
        with pdf.open(path) as doc:
            for page in doc:
                pages += 1
                for message in check(page, args.source, args.minimum):
                    print(f"{path} p{page.number + 1}: {message}")
                    flags += 1
    print(f"Checked {pages} pages, {flags} items to review")
    return int(flags > 0)


if __name__ == "__main__":
    raise SystemExit(main())
