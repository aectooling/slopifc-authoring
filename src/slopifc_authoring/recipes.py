"""Preview keyed W1 windows and openings as data.

W1/1 is a data-only sidecar. Keys identify placements within one recipe,
independent of order. All lengths are integer millimetres. Keep the old
sidecar until preview returns a successor and the changes have been accepted.
"""

from copy import deepcopy
from uuid import NAMESPACE_URL, uuid5

# Minimum, default, maximum. Sill is the default for each placement.
LIMITS = {
    "width": (600, 1200, 3000),
    "height": (400, 1400, 2400),
    "panes": (1, 2, 4),
    "frame": (40, 60, 120),
    "sill": (0, 900, 1200),
}


def _check(field, value):
    if field not in LIMITS:
        raise ValueError(f"Unknown parameter {field}")
    low, _, high = LIMITS[field]
    if type(value) is not int or not low <= value <= high:
        raise ValueError(f"{field} must be an integer in [{low}, {high}]")


def recipe(keys, **parameters):
    """Describe the generated baseline. Never infer identity from a row number."""
    if isinstance(keys, str):
        raise TypeError("Expected a collection of placement keys")
    keys = list(keys)
    if any(not isinstance(k, str) or not k.strip() for k in keys) or len(set(keys)) != len(keys):
        raise ValueError("Placement keys must be unique nonempty strings")
    values = {field: default for field, (_, default, _) in LIMITS.items()} | parameters
    for field, value in values.items():
        _check(field, value)
    return {"recipe": "W1/1", "keys": sorted(keys), "parameters": values, "edits": {}}


def edit(state, key, **changes):
    """Record overrides against the generated values. Setting one back clears it."""
    _validate(state)
    if key not in state["keys"]:
        raise ValueError(f"Unknown placement {key}")
    result = deepcopy(state)
    edits = result["edits"].get(key, {})
    for field, value in changes.items():
        _check(field, value)
        base = state["parameters"][field]
        if value == base:
            edits.pop(field, None)
        else:
            edits[field] = {"base": base, "value": value}
    if edits:
        result["edits"][key] = edits
    else:
        result["edits"].pop(key, None)
    return result


def _row_keys(key):
    return "window/" + key, "opening/" + key


def _guid(key):
    # Illustrative namespace for this one recipe. Encode 128 bits in IFC base 64.
    number = uuid5(NAMESPACE_URL, "slopifc/authoring_lab/W1/" + key).int
    alphabet = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_$"
    return "".join(alphabet[(number >> shift) & 63] for shift in range(126, -1, -6))


def _conflicts(state):
    keys = set(state["keys"])
    for key, fields in sorted(state["edits"].items()):
        for field, change in sorted(fields.items()):
            _check(field, change["base"])
            _check(field, change["value"])
            current = state["parameters"][field] if key in keys else None
            if current != change["base"]:
                yield {
                    "key": key,
                    "field": field,
                    "base": change["base"],
                    "value": change["value"],
                    "current": current,
                    "reason": "removed" if current is None else "parameter drift",
                }


def _validate(state):
    if not isinstance(state, dict) or set(state) != {"recipe", "keys", "parameters", "edits"}:
        raise ValueError("Expected recipe, keys, parameters and edits")
    if not isinstance(state["keys"], list) or not isinstance(state["parameters"], dict):
        raise TypeError("Expected a list of keys and a parameter object")
    if not isinstance(state["edits"], dict):
        raise TypeError("Expected edits keyed by placement")
    for key, fields in state["edits"].items():
        if not isinstance(fields, dict) or not fields:
            raise ValueError(f"Invalid edits for {key}")
        for field, change in fields.items():
            if not isinstance(change, dict) or set(change) != {"base", "value"}:
                raise ValueError(f"Expected base and value for {key}.{field}")
    if state["recipe"] != "W1/1":
        raise ValueError("Unsupported recipe")
    baseline = recipe(state["keys"], **state["parameters"])
    if baseline["parameters"] != state["parameters"] or list(_conflicts(state)):
        raise ValueError("Inconsistent recipe baseline or manual edits")
    return baseline


def render(state):
    """Replay a saved sidecar into keyed descriptions of windows and their cuts."""
    baseline = _validate(state)
    rows = {}
    for key in baseline["keys"]:
        overrides = state["edits"].get(key, {})
        values = baseline["parameters"] | {f: change["value"] for f, change in overrides.items()}
        window, opening = _row_keys(key)
        cut = {f: values[f] for f in ("width", "height", "sill")}
        rows[opening] = {"GlobalId": _guid(opening), **cut}
        rows[window] = {"GlobalId": _guid(window), "opening": opening, **values}
    return rows


def diff(before, after):
    """A stable, reversible description of changed rows only."""
    changes = []
    for key in sorted(before.keys() | after.keys()):
        old, new = before.get(key), after.get(key)
        if old != new:
            op = "create" if old is None else "remove" if new is None else "update"
            changes.append({"key": key, "op": op, "before": old, "after": new})
    return deepcopy(changes)


def preview(state, *, keys=None, live=None, **parameters):
    """Regenerate without writes. Optionally guard against unrecorded model edits.

    A changed baseline under an override requires a decision even if the new
    default matches the override. Refuse the entire batch on any conflict.
    """
    if live is not None and not isinstance(live, dict):
        raise ValueError("Expected a mapping of live rows")
    before = render(state)
    proposed = recipe(state["keys"] if keys is None else keys, **(state["parameters"] | parameters))
    proposed["edits"] = deepcopy(state["edits"])
    conflicts = list(_conflicts(proposed))
    # Reserve existing identifiers even for rows about to be retired.
    owners = {}
    for key, row in (before if live is None else live).items():
        if row and "GlobalId" in row:
            owners.setdefault(row["GlobalId"], set()).add(key)
    managed = {row for k in proposed["keys"] for row in _row_keys(k)}
    for key in sorted(managed | before.keys()):
        guid = _guid(key)
        others = owners.setdefault(guid, set()) - {key}
        if others:
            conflicts.append({"key": key, "reason": "GlobalId collision", "owners": sorted(others)})
        owners[guid].add(key)
    if live is not None:
        for key in sorted(before.keys() | (managed & live.keys())):
            if key not in before:
                conflicts.append({"key": key, "reason": "occupied"})
            elif key not in live:
                conflicts.append({"key": key, "reason": "missing"})
            elif live[key] != before[key]:
                conflicts.append({"key": key, "reason": "model drift"})
    if conflicts:
        return {"changed": [], "conflicts": conflicts, "next": None}
    return {"changed": diff(before, render(proposed)), "conflicts": [], "next": proposed}
