import json
import unittest

try:
    import slopifc
except ModuleNotFoundError as exc:
    if exc.name != "slopifc":
        raise
    raise unittest.SkipTest("Install slopifc with BIM commands") from exc
if not hasattr(slopifc.EditableFile, "execute_bim_command"):
    raise unittest.SkipTest("slopifc lacks BIM commands")

from slopifc_authoring.windows_ifc import regenerate, replay_on_seed, seed


class WindowTests(unittest.TestCase):
    def test_reopen_twice_preserves_real_ids_and_replays_sill(self):
        initial = seed()
        edited = regenerate(*initial, width=1400, manual_sills={"ward/W1/07": 1000})
        rebuilt = replay_on_seed(initial, edited[1], width=1600)
        incremental = regenerate(*edited, width=1600)
        self.assertEqual(json.loads(incremental[1])["state"], json.loads(rebuilt[1])["state"])
        ids = json.loads(initial[1])["ids"]
        self.assertEqual(len({guid for pair in ids.values() for guid in pair}), 40)
        self.assertEqual(json.loads(rebuilt[1])["ids"], ids)
        with slopifc.open_for_edit_bytes(rebuilt[0]) as model:
            self.assertEqual(len(model.by_type("IfcWindow")), 20)
            self.assertEqual(len(model.by_type("IfcOpeningElement")), 20)
            for key, (window, opening) in ids.items():
                entity = model.by_guid(window)
                info = model.execute_bim_query("recognize_hosted_window", entity.id)
                self.assertEqual(model.by_id(info["opening_id"]).GlobalId, opening)
                self.assertEqual(
                    entity.ObjectPlacement.PlacementRelTo.id,
                    model.by_guid(opening).ObjectPlacement.id,
                )
                self.assertEqual(
                    list(entity.ObjectPlacement.RelativePlacement.Location.Coordinates), [0, 0, 0]
                )
                self.assertAlmostEqual(info["width"], 1.6)
                self.assertAlmostEqual(entity.OverallWidth, 1.6)
                self.assertAlmostEqual(info["sill_height"], 1 if key.endswith("/07") else 0.9)
        self.assertEqual(regenerate(*rebuilt, width=1600), rebuilt)

    def test_reject_stale_pair_and_wrong_opening(self):
        source, manifest = seed(2)
        with self.assertRaisesRegex(ValueError, "source changed"):
            regenerate(source + b" ", manifest, width=1500)
        saved = json.loads(manifest)
        saved["ids"]["ward/W1/01"][1] = saved["ids"]["ward/W1/00"][1]
        with self.assertRaisesRegex(ValueError, "opening identity"):
            regenerate(source, json.dumps(saved), width=1500)

    def test_truncated_inventory_or_unsupported_parameter_is_rejected(self):
        source, manifest = seed(2)
        partial = json.loads(manifest)
        del partial["ids"][partial["state"]["keys"].pop()]
        with self.assertRaisesRegex(ValueError, "inventory"):
            regenerate(source, json.dumps(partial), width=1500)
        altered = json.loads(manifest)
        altered["state"]["parameters"]["panes"] = 3
        with self.assertRaisesRegex(ValueError, "default width"):
            regenerate(source, json.dumps(altered), width=1500)

    def test_late_native_failure_leaves_original_pair_reusable(self):
        initial = seed(2)
        # First window fits, the second would extend past the end of the wall.
        with self.assertRaises(slopifc.IfcEditError):
            regenerate(*initial, width=2500)
        self.assertEqual(regenerate(*initial, width=1200), initial)
        regenerate(*initial, width=1400)
