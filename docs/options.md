# Design options and change impact

Use one building program for several design choices. Each option holds parameter values. Both sides use the same current source, including any changes to formulas, materials and imported libraries. For a record of a design at a specific time, keep the source revision and the issued files together.

## Try Alder Lane

Open Alder Lane in the playground and choose **Options**. Select **Wider house** and click **Try option**. The editor changes the width from 11 m to 13 m and compares **Previous edits → Current**. The drawn room area increases by 49.82 m². The door and window order stays at 28 units. Try **Previous edits** to go back. Starting from the original model, **No garage** removes two units from that order.

- **Save current** names the editable numbers and switches in the entry and its imported project files. These snapshots live in this browser, per project. **Download** saves the selected option as a portable JSON file. **Import** checks a file against the current model before adding it.
- Selecting a baseline leaves the model alone. **Try option** updates the draft and keeps one return point for the whole project. Save important alternatives by name before switching. Normal project save and export use the current draft.
- The report always reads from the selected baseline to the current edits. Amber marks changes, green marks additions. Removed objects appear in the lists. Choose an available product to locate it in the current model. Collapse the heading to see more of the model or close **Options** to restore its colours.
- In VS Code, open the project and run **slopifc: Compare Design Option with Current Edits**. Pick a saved JSON option. The comparison follows unsaved source edits. **slopifc: Open Live IFC Preview** returns to normal viewing. VS Code uses saved option files and leaves the model text alone.

## Try Reed Bank

Open [Reed Bank](../examples/reedbank/README.md) and use **Options** to compare the 160-cabinet design with **Opening day · Hall A** or **Both halls · 24 per row**. The rack tags and locations persist when you add the four end bays. Fit-out options change only the fitted halls and row count. **Coordination · roof off** lifts the roof over your current fit-out. Select **On disk** and **Try option** to restore all the original settings before exporting.

## Portable options

[Wider house](../examples/alder/wider.option.json) changes just one parameter.

```json
{
  "name": "Wider house",
  "parameters": [
    { "file": "lib/datums.slopifc", "name": "width", "value": "13m" }
  ]
}
```

Use forward slashes and paths relative to the entry's folder. Only the entry and files the program imports can supply settings. Omitted values come from the current source. Use one setting for each file and name. Values are strings containing a plain literal like `"13m"`, `"-50mm"`, `"2"`, `"0.75"` or `"false"`. Match the original unit and keep counts distinct from decimal scalars. The compiler rechecks declared limits, types and the assembled design. Formulas, nested bindings and standard libraries stay in the program.

Option files have a 1 MiB limit, a nonblank name of at most 160 UTF-8 bytes and at most 4096 settings. Renaming a parameter or moving a module can require updating an option. An unknown setting fails the comparison.

## Command line

Run these examples at the repository root with the authoring tools on PATH.

```sh
slopifc-authoring impact examples/alder/house.slopifc --option examples/alder/wider.option.json
slopifc-authoring impact examples/alder/house.slopifc --from examples/alder/wider.option.json --option examples/alder/compact.option.json --json
slopifc-authoring build examples/alder/house.slopifc --option examples/alder/compact.option.json -o no-garage
```

Use `--from` for the baseline and `--option` for the proposal. Omitting either side uses the current source. To compare whole source revisions including formula edits, run `slopifc-authoring impact OLD.slopifc NEW.slopifc`. Use `compare` for issued IFCs. Set a stable project identity before issuing revisions. Only override mismatched identities with `--identity KEY` when both revisions belong to the same project.

The commands `check`, `compile`, `preview`, `schedule`, `orders`, `takeoff` and `build` also take `--option`. The compiler substitutes values in memory. An option build saves `design.option.json` alongside the usual verified IFC, plan, manifest and [CSV reports](schedules.md).

## Reading the result

The JSON result contains IFC evidence, changes to individual report fields, selected totals and takeoff coverage. A partial IFC comparison has an `incomplete` message and the CLI exits unsuccessfully. A complete IFC comparison can still have gaps in the takeoff.

| Result | What to look for |
| --- | --- |
| IFC products | Stable GlobalIds tie changes in placement, geometry, components, material or work stages to the model. Changing a product's identity can appear as removal and addition. |
| Schedule | One row per scheduled product. A sill edit can move several IFC parts and affect a single installation. |
| Orders | Rows match by class and type. In staged projects, only doors and windows built and kept count toward the order. Existing units appear separately when present on either side. |
| Takeoff | Rows match by GlobalId, quantity set and quantity name. Check the basis even when the value stays the same. |
| Totals | Totals and coverage counts exclude scheduled removals. Individual rows retain their stages. Drawn room area includes overlaps. |

Net volumes use `NetVolume` in m³ from the product class’s own quantity set, such as `Qto_WallBaseQuantities` for a wall or `Qto_BuildingElementProxyQuantities` for a proxy. Custom allowances stay in the takeoff. In JSON, look up a volume in `totals` by both `label` (material or layer assembly and class) and `basis` (`measured` or `declared`). For example, if one of two 3 m³ walls switches to a declaration, the proposal shows 3 m³ measured and 3 m³ declared.

A subtotal is `partial` if either side has products in that group without a value on that basis. The viewer hides the change for partial rows. **Unknown** (`null`) means the group exists but has no value on that basis. Zero means the group is absent or the reported values sum to zero. A basis with no values on either side has no row.

The JSON report gives two coverage counts as `[before, after]`.

- `without_net_volume` counts scheduled products with a material that have neither a recognized net volume nor an explicit measurement warning. A concrete column with only a test-cube count still appears here.
- `unavailable` counts explicit measurement warnings. Check the takeoff notes to see which measurements are missing. A warning about area or depth can coexist with a valid net volume.
