import json
import unittest

from slopifc_authoring.recipes import diff, edit, preview, recipe, render


class RecipeTests(unittest.TestCase):
    def test_twenty_windows_and_openings_survive_reload_and_resize(self):
        keys = [f"bay-{i}" for i in range(20)]
        initial = recipe(keys, frame=55, panes=3)
        saved = edit(initial, "bay-7", sill=750)
        reopened = json.loads(json.dumps(saved, sort_keys=True))
        plan = preview(reopened, keys=reversed(keys), width=1600)
        self.assertEqual(json.dumps(plan), json.dumps(preview(saved, width=1600)))
        self.assertEqual(plan["conflicts"], [])
        self.assertEqual(len(plan["changed"]), 40)
        before = render(initial)
        after = render(json.loads(json.dumps(plan["next"])))
        self.assertEqual(before.keys(), after.keys())
        self.assertEqual(len({r["GlobalId"] for r in after.values()}), 40)
        for key, row in after.items():
            self.assertEqual(row["GlobalId"], before[key]["GlobalId"])
            self.assertEqual(row["width"], 1600)
            self.assertEqual(row["sill"], 750 if key.endswith("/bay-7") else 900)
            if key.startswith("window/"):
                self.assertEqual((row["frame"], row["panes"]), (55, 3))
                self.assertEqual(after[row["opening"]]["sill"], row["sill"])
        self.assertEqual(preview(plan["next"])["changed"], [])
        self.assertEqual(saved, reopened)

    def test_keyed_diff_ignores_order_and_retains_untouched_identity(self):
        state = recipe(["b", "a"])
        self.assertEqual(state, recipe(["a", "b"]))
        self.assertEqual(preview(state, keys=["b", "a"])["changed"], [])
        plan = preview(state, keys=["c", "b"])
        self.assertEqual(
            [(c["key"], c["op"]) for c in plan["changed"]],
            [
                ("opening/a", "remove"),
                ("opening/c", "create"),
                ("window/a", "remove"),
                ("window/c", "create"),
            ],
        )
        rows = render(state)
        for change in plan["changed"]:
            self.assertEqual(rows.get(change["key"]), change["before"])
            if change["op"] == "remove":
                del rows[change["key"]]
            else:
                rows[change["key"]] = change["after"]
        self.assertEqual(rows, render(plan["next"]))

    def test_repeated_edits_use_original_base_and_can_be_cleared(self):
        initial = recipe(["a"])
        first = edit(initial, "a", width=1300)
        second = edit(first, "a", width=1400)
        self.assertEqual(render(first)["window/a"]["width"], 1300)
        self.assertEqual(render(second)["opening/a"]["width"], 1400)
        self.assertEqual(edit(second, "a", width=1200), initial)
        self.assertEqual(len(diff(render(initial), render(second))), 2)

    def test_drift_and_removal_refuse_every_change_without_losing_edits(self):
        state = edit(edit(recipe(["a", "b"]), "b", panes=4), "a", sill=700)
        saved = json.dumps(state)
        plan = preview(state, keys=["b", "c"], panes=3, width=1600)
        self.assertEqual(
            plan,
            {
                "changed": [],
                "next": None,
                "conflicts": [
                    {
                        "key": "a",
                        "field": "sill",
                        "base": 900,
                        "value": 700,
                        "current": None,
                        "reason": "removed",
                    },
                    {
                        "key": "b",
                        "field": "panes",
                        "base": 2,
                        "value": 4,
                        "current": 3,
                        "reason": "parameter drift",
                    },
                ],
            },
        )
        self.assertEqual(json.dumps(state), saved)
        self.assertIsNone(preview(state, panes=4)["next"])
        self.assertEqual(render(preview(state, width=1600)["next"])["window/b"]["panes"], 4)

    def test_live_drift_missing_and_occupied_targets_are_guarded(self):
        state = recipe(["a"])
        live = render(state)
        live["unrelated"] = {}
        self.assertFalse(preview(state, live=live)["conflicts"])
        live["window/a"]["width"] = 1000
        del live["opening/a"]
        live["window/b"] = {}
        snapshot = json.dumps(live)
        plan = preview(state, keys=["a", "b"], live=live, height=1500)
        self.assertEqual(
            plan["conflicts"],
            [
                {"key": "opening/a", "reason": "missing"},
                {"key": "window/a", "reason": "model drift"},
                {"key": "window/b", "reason": "occupied"},
            ],
        )
        self.assertIsNone(plan["next"])
        self.assertEqual(plan["changed"], [])
        self.assertEqual(json.dumps(live), snapshot)

    def test_unrelated_live_row_owns_a_proposed_or_existing_id(self):
        state = recipe(["a"])
        for key in ("window/b", "opening/a"):
            live = render(state)
            live["unmanaged"] = render(recipe(["a", "b"]))[key]
            plan = preview(state, keys=["a", "b"], live=live)
            self.assertIsNone(plan["next"])
            self.assertEqual(
                plan["conflicts"],
                [
                    {"key": key, "reason": "GlobalId collision", "owners": ["unmanaged"]},
                ],
            )

    def test_reports_live_and_recipe_conflicts_together(self):
        state = edit(recipe(["a"]), "a", width=1500)
        live = render(state)
        live["window/b"] = None
        plan = preview(state, keys=["b"], live=live)
        self.assertEqual([c["reason"] for c in plan["conflicts"]], ["removed", "occupied"])
        self.assertIsNone(plan["next"])

    def test_corrupt_sidecars_do_not_silently_drop_data(self):
        state = recipe(["a"])
        for invalid in (
            {"extension": 42},
            {"edits": []},
            {"keys": {"a": {}}},
            {"edits": {"a": {"sill": {"value": 880}}}},
        ):
            with self.assertRaises((TypeError, ValueError)):
                preview(state | invalid, width=1500)

    def test_validation_on_creation_manual_edit_and_reload(self):
        for keys in (["a", "a"], [""], ["a", 1], "ab"):
            with self.assertRaises((TypeError, ValueError)):
                recipe(keys)
        state = recipe(["a"])
        for invalid in ({"width": 599}, {"panes": True}, {"frame": 121}, {"code": "pass"}):
            with self.assertRaises(ValueError):
                preview(state, **invalid)
            with self.assertRaises(ValueError):
                edit(state, "a", **invalid)
        with self.assertRaises(ValueError):
            render(state | {"recipe": "W1/2"})
        broken = edit(state, "a", sill=400)
        broken["edits"]["a"]["sill"]["value"] = -1
        with self.assertRaises(ValueError):
            render(broken)
