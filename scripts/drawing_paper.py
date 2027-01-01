"""Sheet sizes in millimetres, shared by the publisher and standalone PDF checker."""
from dataclasses import dataclass


MM = 72 / 25.4
BORDER = 12
TITLE_TOP = 57
SIZES = {
    "A0": (1189, 841), "A1": (841, 594), "A2": (594, 420),
    "A3": (420, 297), "A4": (297, 210),
    "ANSI A": (279.4, 215.9), "ANSI B": (431.8, 279.4), "ANSI C": (558.8, 431.8),
    "ANSI D": (863.6, 558.8), "ANSI E": (1117.6, 863.6), "LEGAL": (355.6, 215.9),
    "ARCH A": (304.8, 228.6), "ARCH B": (457.2, 304.8), "ARCH C": (609.6, 457.2),
    "ARCH D": (914.4, 609.6), "ARCH E": (1219.2, 914.4), "ARCH E1": (1066.8, 762),
}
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
