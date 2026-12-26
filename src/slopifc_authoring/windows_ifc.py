"""Bridge W1 sidecars (mm) to an owned IFC4 fixture (m) on a private copy."""

import json
from hashlib import sha256
from math import isclose

import slopifc

from .recipes import edit, preview, recipe, render

if not hasattr(slopifc.EditableFile, "execute_bim_command"):
    raise ImportError(
        "Window authoring requires a slopifc source build with BIM commands. See README.md."
    )


def _pair(data, ids, state):
    return data, json.dumps(
        {"source": sha256(data).hexdigest(), "ids": ids, "state": state}, sort_keys=True
    )


def seed(count=20):
    """One straight wall, one fixed set of windows. Record actual IFC identities."""
    if type(count) is not int or count < 1:
        raise ValueError("count must be a positive integer")
    ids = {}
    state = recipe(f"ward/W1/{i:02}" for i in range(count))
    params = state["parameters"]
    with slopifc.create("IFC4") as model:
        root = model.bootstrap("Ward", spatial={"site": "Site", "building": "Ward", "storey": "L1"})
        wall = model.execute_bim_command(
            "create_straight_wall",
            {
                "storey_id": root.created_ids.bootstrap.storey,
                "name": "East",
                "start": (0, 0),
                "end": (count * 3, 0),
                "base_z": 0,
                "height": 3,
                "thickness": 0.2,
            },
        ).output["wall_id"]
        for i, key in enumerate(state["keys"]):
            result = model.execute_bim_command(
                "place_hosted_window",
                {
                    "wall_id": wall,
                    "name": key,
                    "offset_along_wall": 3 * i + 0.7,
                    "width": params["width"] / 1000,
                    "height": params["height"] / 1000,
                    "sill_height": params["sill"] / 1000,
                    "frame_width": params["frame"] / 1000,
                    "frame_depth": 0.08,
                },
            ).output
            ids[key] = [
                model.by_id(result[field]).GlobalId for field in ("window_id", "opening_id")
            ]
        return _pair(model.save_buffered().bytes, ids, state)


def check(model, ids, state):
    """Recognition reads the opening bounds. Check the filling width separately."""
    rows = render(state)
    if set(ids) != set(state["keys"]):
        raise ValueError("placement keys changed")
    for index, kind in enumerate(("IfcWindow", "IfcOpeningElement")):
        actual = [obj.GlobalId for obj in model.by_type(kind)]
        expected = [pair[index] for pair in ids.values()]
        if len(set(actual)) != len(actual) or sorted(actual) != sorted(expected):
            raise ValueError(f"{kind}: window or opening identity inventory changed")
    defaults = recipe([])["parameters"]
    if any(state["parameters"][f] != defaults[f] for f in defaults if f != "width"):
        raise ValueError("only the default width may change")
    if any(set(fields) - {"sill"} for fields in state["edits"].values()):
        raise ValueError("only manual sill overrides are supported")
    windows = {}
    for key, (guid, opening_guid) in ids.items():
        window = model.by_guid(guid)
        if window is None or not window.is_a("IfcWindow") or window.Name != key:
            raise ValueError(f"{key}: wrong window")
        info = model.execute_bim_query("recognize_hosted_window", window.id)
        opening = model.by_id(info["opening_id"])
        if opening.GlobalId != opening_guid:
            raise ValueError(f"{key}: opening identity changed")
        placement = window.ObjectPlacement
        if placement.PlacementRelTo.id != opening.ObjectPlacement.id or any(
            placement.RelativePlacement.Location.Coordinates
        ):
            raise ValueError(f"{key}: filling moved relative to opening")
        row = rows["window/" + key]
        if not (
            isclose(info["width"], row["width"] / 1000)
            and isclose(window.OverallWidth, row["width"] / 1000)
            and isclose(info["sill_height"], row["sill"] / 1000)
        ):
            raise ValueError(f"{key}: dimensions differ")
        windows[key] = window.id
    return windows


def regenerate(source, manifest, *, width, manual_sills=None):
    """Only width and occurrence sill can change. Return new bytes and sidecar."""
    saved = json.loads(manifest)
    if sha256(source).hexdigest() != saved["source"]:
        raise ValueError("source changed since last generation")
    ids, state = saved["ids"], saved["state"]
    for key, sill in (manual_sills or {}).items():
        state = edit(state, key, sill=sill)
    plan = preview(state, width=width)
    if plan["conflicts"]:
        raise ValueError(plan["conflicts"])
    target = plan["next"]
    before, after = render(saved["state"]), render(target)
    with slopifc.open_for_edit_bytes(source) as model:
        windows = check(model, ids, saved["state"])
        if before == after:
            return source, manifest
        for key, window_id in windows.items():
            row = after["window/" + key]
            if row != before["window/" + key]:
                model.execute_bim_command(
                    "update_hosted_window",
                    {
                        "window_id": window_id,
                        "width": row["width"] / 1000,
                        "sill_height": row["sill"] / 1000,
                    },
                )
        candidate = model.save_buffered().bytes
    with slopifc.open_for_edit_bytes(candidate) as reopened:
        check(reopened, ids, target)
    return _pair(candidate, ids, target)


def replay_on_seed(initial, edited_manifest, *, width):
    """Apply the saved sill edits to the original, unedited IFC pair."""
    baseline = json.loads(initial[1])
    edited = json.loads(edited_manifest)
    if edited["ids"] != baseline["ids"]:
        raise ValueError("replay targets differ")
    state = edited["state"]
    render(state)  # Validate the recipe version, values and override baselines.
    if state["keys"] != baseline["state"]["keys"] or baseline["state"]["edits"]:
        raise ValueError("expected the original unedited placement set")
    sills = {}
    for key, fields in state["edits"].items():
        if (
            set(fields) != {"sill"}
            or fields["sill"]["base"] != baseline["state"]["parameters"]["sill"]
        ):
            raise ValueError(f"{key}: incompatible override")
        sills[key] = fields["sill"]["value"]
    return regenerate(*initial, width=width, manual_sills=sills)
