# Component examples

Open an entry, change one value and rebuild.

| Entry | Try this edit |
|---|---|
| [Quarter bend](bend.slopifc) | Double `radius`. The section stays upright around the arc. |
| [Braces](brace.slopifc) | Raise `height`. Both sloping members still meet the return. |
| [Bracket](bracket.slopifc) | Change `pitch`. The bracket's back stays on both sloping beams. |
| [Bolts](bolts.slopifc) | Add a point to place another bolt, washer and nut. |
| [Stock sections](stock.slopifc) | Change the length of one beam. Both cut lengths keep the same WF500 section. |
| [Window order](orders.slopifc) | Raise the second sill by 50 mm. Check W02 in the schedule and both W18s in the order. Select **Rooms** to see the two 12 m² spaces. |
| [Quantity takeoff](quantities.slopifc) | Widen the opening. The net volume decreases while the gross volume and the concrete allowance stay the same. |
| [Window schedule](windows.slopifc) | Change the number of panes in the local size. The stock window stays the same. |
| [Survey grid](survey.slopifc) | Change the bay spacing. Changing the bearing alone fails the A2 check. |
| [Layered studio](studio.slopifc) | Increase insulation from 90 to 140 mm in [materials](materials.slopifc). Both faces move 25 mm and the openings still cut all four layers. |

To change a bundled function, copy its [library](../../lib/std) beside your entry, import it by relative path and edit the copy. For example, copy `roofs.slopifc` to `cover.slopifc` and use `import "./cover.slopifc" as roofs`. Local libraries reload on each compile. Names starting with `_` stay private.
