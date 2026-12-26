"""Read one JSON request and write one JSON result. No model or sidecar writes."""

import argparse
import json
import sys
from dataclasses import asdict
from pathlib import Path

from . import cut_grid, impact, joist_runs, preview, ramp, stair


def run(command, request):
    """Return the result and a status code. Status 1 indicates blocked work."""
    if not isinstance(request, dict):
        raise TypeError("expected a JSON object")
    if command == "preview":
        result = preview(**request)
        return result, int(bool(result["conflicts"]))
    if command == "impact":
        changed, blocked = impact(**request)
        return {"changed": changed, "blocked": blocked}, int(bool(blocked))
    if command == "grid":
        cells, bars = cut_grid(**request)
        return {"cells": [asdict(c) for c in cells], "bars": [asdict(b) for b in bars]}, 0
    if command == "joists":
        return {"runs": [asdict(r) for r in joist_runs(**request)]}, 0
    if command in ("stair", "ramp"):
        return asdict({"stair": stair, "ramp": ramp}[command](**request)), 0
    raise ValueError(f"unknown command {command}")


def _unique(pairs):
    obj = {}
    for key, value in pairs:
        if key in obj:
            raise ValueError(f"duplicate key {key!r}")
        obj[key] = value
    return obj


def _invalid_number(value):
    raise ValueError(f"invalid number {value}")


def main(argv=None):
    parser = argparse.ArgumentParser(prog="slopifc-authoring", description=__doc__)
    parser.add_argument("command", choices=["preview", "impact", "grid", "joists", "stair", "ramp"])
    parser.add_argument("file", nargs="?", default="-", help="request path, or - for stdin")
    args = parser.parse_args(argv)
    try:
        text = (
            sys.stdin.read()
            if args.file == "-"
            else Path(args.file).read_text(encoding="utf-8-sig")
        )
        request = json.loads(text, object_pairs_hook=_unique, parse_constant=_invalid_number)
        result, status = run(args.command, request)
        print(json.dumps(result, indent=2, allow_nan=False))
        return status
    except (OSError, ValueError, TypeError, KeyError, OverflowError, AttributeError) as exc:
        parser.error(str(exc))
