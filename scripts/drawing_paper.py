"""Sheet sizes in millimetres, shared by the publisher and standalone PDF checker."""
from dataclasses import dataclass
import json
from pathlib import Path


MM = 72 / 25.4
BORDER = 12
TITLE_TOP = 57
SIZES = json.loads(Path(__file__).with_suffix(".json").read_text(encoding="utf-8"))
ALIASES = {"LETTER": "ANSI A", "TABLOID": "ANSI B", "LEDGER": "ANSI B"}


@dataclass(frozen=True)
class Paper:
    name: str
    width: float
    height: float

    @property
    def orientation(self):
        return "landscape" if self.width > self.height else "portrait"

    @property
    def points(self):
        return self.width * MM, self.height * MM

    def matches(self, box):
        return all(abs(float(a) - b) <= .2 * MM for a, b in zip(box, (0, 0, *self.points)))

    @property
    def dimensions(self):
        return f"{self.width:g} x {self.height:g} mm"


DEFAULT = Paper("A1", *SIZES["A1"])


def paper_for(record, default=DEFAULT):
    name = record.get("paper", default.name)
    orientation = record.get("orientation", default.orientation)
    if isinstance(name, str):
        name = name.strip().upper()
        name = ALIASES.get(name, name)
    if not isinstance(name, str) or name not in SIZES:
        raise ValueError(f"Unknown paper {name!r}. Choose from {', '.join(SIZES)}")
    if orientation not in ("landscape", "portrait"):
        raise ValueError("Use landscape or portrait for orientation")
    long, short = SIZES[name]
    return Paper(name, long, short) if orientation == "landscape" else Paper(name, short, long)


def detect_paper(box):
    for name, (long, short) in SIZES.items():
        for paper in (Paper(name, long, short), Paper(name, short, long)):
            if paper.matches(box):
                return paper
    return None
