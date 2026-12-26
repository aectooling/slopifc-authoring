"""Clip room-scale panel grids and joist centrelines. Coordinates are local XY metres, turn is CCW degrees.

Use simple rings of either winding without redundant collinear vertices.
Holes must be strictly inside and disjoint. Intended for room-scale inputs
with features well above the 1 nm rounding used for grid intersections.
Runs are centrelines only: supply already cleared holes. A point touch does
not split a run, but an interval on either boundary is excluded. Keys refer
to source grid lines or cells, never to positions in the output list.
"""

from dataclasses import dataclass
from itertools import combinations, pairwise, product
from math import ceil, cos, floor, isclose, isfinite, radians, sin

Point = tuple[float, float]


@dataclass(frozen=True)
class Run:
    key: tuple[str, int]  # All fragments on a source line share its key.
    start: Point
    end: Point


@dataclass(frozen=True)
class Cell:
    key: tuple[int, int]
    pieces: tuple[tuple[Point, ...], ...]  # Convex patches with disjoint interiors.
    area: float
    whole: bool


def _edges(ring):
    return list(zip(ring, ring[1:] + ring[:1]))


def _cross(a, b, p):
    return (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])


def _separate(a, b, c, d):
    """Are c and d strictly on one side of ab, or beyond its bounding box?"""
    return _cross(a, b, c) * _cross(a, b, d) > 0 or any(
        max(a[k], b[k]) < min(c[k], d[k]) for k in (0, 1)
    )


def _at(a, b, y):
    """X on a non-horizontal edge. Snap local coordinates to a nanometre."""
    return round(a[0] + (b[0] - a[0]) * (y - a[1]) / (b[1] - a[1]), 9)


def _inside(ring, x, y):
    return (
        sum(
            (_cross(a, b, (x, y)) > 0) == (b[1] > a[1])
            for a, b in _edges(ring)
            if (a[1] > y) != (b[1] > y)
        )
        % 2
    )


def _prepare(outline, holes, origin, turn):
    ox, oy = origin
    if not all(map(isfinite, (ox, oy, turn))):
        raise ValueError("expected finite origin and turn")
    c, s = cos(radians(turn)), sin(radians(turn))

    def local(x, y):
        if not (isfinite(x) and isfinite(y)):
            raise ValueError("expected finite XY vertices")
        # Exact integer predicates on a common nanometre lattice before
        # rotation. A point on a diagonal must not switch sides with winding.
        return round((x - ox) * 1_000_000_000), round((y - oy) * 1_000_000_000)

    def rotate(x, y):
        return round(x * c + y * s) / 1e9, round(y * c - x * s) / 1e9

    def world(x, y):
        return ox + c * x - s * y, oy + s * x + c * y

    rings, edges, seen = [], [], set()
    for points in (outline, *holes):
        ring = [local(x, y) for x, y in points]
        if ring and ring[-1] == ring[0]:
            ring.pop()
        if len(set(ring)) < 3 or len(set(ring)) != len(ring):
            raise ValueError("expected at least three distinct vertices per ring")
        if seen.intersection(ring):
            raise ValueError("rings cannot share a vertex")
        seen.update(ring)
        if any(_cross(ring[i - 2], ring[i - 1], p) == 0 for i, p in enumerate(ring)):
            raise ValueError("omit collinear vertices")
        rings.append(ring)
        edges.extend(_edges(ring))
    for (a, b), (p, q) in combinations(edges, 2):
        if a in (p, q) or b in (p, q):
            continue
        if not (_separate(a, b, p, q) or _separate(p, q, a, b)):
            raise ValueError("rings must be simple and cannot touch or cross")
    for hole in rings[1:]:
        if not _inside(rings[0], *hole[0]) or any(
            _inside(r, *hole[0]) for r in rings[1:] if r is not hole
        ):
            raise ValueError("holes must be strictly inside and cannot nest")
    # Validate before rounding rotated edges so a shared boundary stays detectable.
    return [(rotate(*a), rotate(*b)) for a, b in edges], world


def _bands(edges, step):
    """Between successive vertices and rows, sorted crossings bound trapezoids."""
    if type(step) not in (float, int) or not isfinite(step) or step < 1e-6:
        raise ValueError("spacing must be finite and at least one micrometre")
    levels = {p[1] for p, _ in edges}
    first, last = floor(min(levels) / step), ceil(max(levels) / step)
    if last - first > 10000:
        raise ValueError("layout exceeds 10000 intervals")
    rows = {round(i * step, 9): i for i in range(first, last + 1)}
    for low, high in pairwise(sorted(levels | rows.keys())):
        mid = (low + high) / 2
        hits = sorted(
            (_at(a, b, low), _at(a, b, high)) for a, b in edges if (a[1] > mid) != (b[1] > mid)
        )
        yield rows.get(low), floor(mid / step), low, high, list(zip(hits[::2], hits[1::2]))


def _runs(bands, axis, world):
    runs, below = [], []
    for index, _, low, _, spans in bands:
        # A boundary interval has material on only one side of the line.
        if index is not None:
            intervals = []
            for (a, b), ((x, _), (y, _)) in product(below, spans):
                left, right = max(a, x), min(b, y)
                if left < right:
                    if intervals and intervals[-1][1] == left:
                        left = intervals.pop()[0]
                    intervals.append((left, right))
            runs.extend(Run((axis, index), world(a, low), world(b, low)) for a, b in intervals)
        below = [(b, d) for (_, b), (_, d) in spans]
    return runs


def _cells(bands, width, height, world):
    patches = {}
    for _, row, low, high, spans in bands:
        for (a, b), (c, d) in spans:
            # Swap axes and reuse the same sweep to subdivide at columns.
            patch = [(low, a), (low, c), (high, d), (high, b)]
            for _, col, x, y, parts in _bands(_edges(patch), width):
                for (p, q), (r, t) in parts:
                    area = (y - x) * ((r - p) + (t - q)) / 2
                    if area > 0:
                        points = dict.fromkeys([(x, p), (y, q), (y, t), (x, r)])
                        piece = tuple(world(*point) for point in points)
                        patches.setdefault((col, row), []).append((area, piece))
    for key, parts in sorted(patches.items()):
        area = sum(a for a, _ in parts)
        # Compare with this cell's snapped bounds, especially for fractional
        # spacing such as thirds of a metre.
        col, row = key
        dx = round((col + 1) * width, 9) - round(col * width, 9)
        dy = round((row + 1) * height, 9) - round(row * height, 9)
        yield Cell(key, tuple(p for _, p in parts), area, isclose(area, dx * dy, rel_tol=1e-12))


def joist_runs(outline, every, *, holes=(), origin=(0.0, 0.0), turn=0.0):
    """Return parallel runs. Row zero passes through origin, even outside the outline."""
    edges, world = _prepare(outline, holes, origin, turn)
    return _runs(_bands(edges, every), "row", world)


def cut_grid(outline, module, *, holes=(), origin=(0.0, 0.0), turn=0.0):
    """Return (cells, bars) for a (width, height) module and grid crossing origin."""
    width, height = module
    edges, world = _prepare(outline, holes, origin, turn)
    flipped = [((y, x), (v, u)) for (x, y), (u, v) in edges]
    rows = list(_bands(edges, height))
    columns = list(_bands(flipped, width))
    if len(rows) * len(columns) > 100000:
        raise ValueError("grid exceeds 100000 band intersections")
    bars = _runs(rows, "row", world)
    bars.extend(_runs(columns, "column", lambda y, x: world(x, y)))
    return list(_cells(rows, width, height, world)), bars
