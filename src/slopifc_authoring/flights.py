"""Straight travel along a local axis, in metres. Slope is rise over horizontal run."""

from dataclasses import dataclass
from math import ceil, isfinite


@dataclass(frozen=True)
class Flight:
    start: float
    end: float
    bottom: float
    top: float
    risers: int | None = None


@dataclass(frozen=True)
class Layout:
    flights: tuple[Flight, ...]
    length: float
    rise: float
    riser: float | None = None
    pace: float | None = None


def _positive(**values):
    for name, value in values.items():
        if type(value) not in (float, int) or not isfinite(value) or value <= 0:
            raise ValueError(f"{name} must be a finite positive number")


def _count(total, limit):
    # Avoid an extra flight from rounding at an exact multiple.
    ratio = total / limit
    if not isfinite(ratio) or ratio > 10000:
        raise ValueError("layout exceeds 10000 divisions")
    nearest = round(ratio)
    return max(1, nearest if abs(ratio - nearest) <= 1e-12 else ceil(ratio))


def _layout(rise, landing, parts, **metrics):
    x = 0.0
    bottom = 0.0
    flights = []
    for length, top, risers in parts:
        end = x + length
        if not isfinite(end) or end <= x:
            raise ValueError("invalid horizontal extent")
        flights.append(Flight(x, end, bottom, top, risers))
        x, bottom = end + landing, top
    return Layout(tuple(flights), flights[-1].end, rise, **metrics)


def stair(rise, max_riser, going, *, max_risers_per_flight=None, landing=1.2):
    """Balance equal-height risers across flights, with level landings between.

    Each flight ends on the landing or upper floor, so n risers have n-1 goings.
    """
    _positive(rise=rise, max_riser=max_riser, going=going, landing=landing)
    count = _count(rise, max_riser)
    limit = count if max_risers_per_flight is None else max_risers_per_flight
    if type(limit) is not int or limit < 2:
        raise ValueError("each flight needs at least two risers")
    flights = _count(count, limit)
    per_flight, extra = divmod(count, flights)
    if per_flight < 2:
        raise ValueError("cannot balance flights with at least two risers each")
    riser = rise / count
    cumulative = 0
    parts = []
    for index in range(flights):
        n = per_flight + (index < extra)
        cumulative += n
        top = rise if cumulative == count else cumulative * riser
        parts.append(((n - 1) * going, top, n))
    return _layout(rise, landing, parts, riser=riser, pace=2 * riser + going)


def ramp(rise, slope, max_run, *, landing=1.5, max_rise=None):
    """Split horizontal travel into equal runs under length and optional rise limits."""
    _positive(rise=rise, slope=slope, max_run=max_run, landing=landing)
    length = rise / slope
    flights = _count(length, max_run)
    if max_rise is not None:
        _positive(max_rise=max_rise)
        flights = max(flights, _count(rise, max_rise))
    return _layout(
        rise,
        landing,
        ((length / flights, rise * (i / flights), None) for i in range(1, flights + 1)),
    )
