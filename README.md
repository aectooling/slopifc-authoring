# slopifc-authoring

Write a building in `.slopifc`, compile it to a deterministic JSON plan and inspect the result before creating IFC. You can also use the Python and JSON tools for keyed changes, dependency reports and layouts.

## Live IFC preview

Try the [local web playground](editors/web/README.md) in a browser or T3 Code Preview. Drag a number in an example and watch the model follow, click an object to find its line, save to your own folder and export IFC. The playground uses the same Zig language server and native geometry worker as the VS Code extension.

Install the local Windows x64 VSIX from [the extension build](editors/vscode/README.md). Open [Alder Lane](examples/alder/house.slopifc) in a trusted folder and run **slopifc: Open Live IFC Preview**. Edit the [storey height](examples/alder/lib/datums.slopifc) without saving. The panel keeps its camera while the model stays in view and shows the last valid scene during an error. Use **slopifc: Export IFC to New Folder** to write a model, plan and manifest.

For grid intersections, level-based placement and survey alignment, open the [survey frame](examples/components/survey.slopifc). The [coordinate guide](docs/language-reference.md#project-coordinates) covers checking a survey against known marks and exporting IFC4.

Each example has its parameters at the top: the [Farnsworth House](examples/farnsworth.slopifc), an [office](examples/office.slopifc), a [warehouse](examples/warehouse.slopifc), a [diagrid tower](examples/diagrid.slopifc), a [ribbed dome](examples/dome.slopifc), a [timber lattice](examples/lattice.slopifc), [four stairs](examples/stairs.slopifc) and [seven roofs](examples/roofs.slopifc). For smaller examples, try the [sloped L section](examples/components/brace.slopifc) and [quarter bend](examples/components/bend.slopifc). See [native geometry support](docs/language-reference.md#native-member-geometry) and [project discovery](docs/editor-tooling.md#editing-a-project).

## Native Zig compiler

Start with [Alder Lane](examples/alder/house.slopifc), the [small gable-roof house](examples/house.slopifc) or the [component examples](examples/components). Their native path uses Zig from source parsing through geometry and IFC4 export. It links against the slopifc native SDK. Running a built executable requires only the executable and matching shared library. The standard modules are embedded at build time.

Build with Zig 0.17.1. Put the SDK headers `slopifc_native.h` and `slopifc_geometry.h` and the matching native library in `out/zig-sdk`, or pass `-Dsdk=/path/to/sdk` to both build commands. Use an SDK with BIM commands, including wall connections and roof clipping. The Windows build was tested with the SDK from the December M01 sample collection.

~~~powershell
zig build
zig build test
node tests/alder.mjs
.\zig-out\bin\slopifc-authoring.exe check examples/alder/house.slopifc
.\zig-out\bin\slopifc-authoring.exe build examples/alder/house.slopifc --project "Alder Lane, plot 1" -o out/alder
.\zig-out\bin\slopifc-authoring.exe build examples/components/bolts.slopifc --identity detail-01 -o out/joint
~~~

Use a new directory for each build. `compile FILE` writes the resolved native plan to stdout. `build` stages the plan, IFC and manifest, reopens the IFC, verifies unique product IDs, then publishes the directory. The native manifest records the namespace, hashes, and product IDs.

- [Native compiler](zig/main.zig) and [language reference](docs/language-reference.md)
- [Bundled component libraries](lib/std) for profiles, casements, fasteners, materials, stairs and roofs
- [Editor setup](docs/editor-tooling.md), [VS Code extension](editors/vscode) and [generated API reference](docs/api-reference.md)
- [Local libraries](examples/components/README.md) and the [layered studio](examples/components/studio.slopifc) with a [material catalogue](examples/components/materials.slopifc) and [material reference](docs/language-reference.md#materials-and-layers)

The native build covers keyed assemblies, joined walls, layered floors, panel roofs, spaces, hosted openings and typed parts in composed 3D frames. It uses floating-point measurements and checks inferred dimensions across functions, records, modules and branches. Invoke the executable by path to select the native build.

## Editing without the IFC SDK

Build the standalone Zig tools with `zig build tools` and run their tests with `zig build test-tools`. The language server uses stdio. The [VS Code extension](editors/vscode/README.md) starts it automatically. Open an entry or an imported library. The server discovers importing entries inside the workspace. Use **slopifc: Select Project Entry** if several entries share a library.

~~~powershell
.\zig-out\bin\slopifc.exe fmt examples/components/studio.slopifc
.\zig-out\bin\slopifc.exe lint examples/components lib/std
.\zig-out\bin\slopifc.exe reference --json
node tests/lsp.mjs
~~~

Only `fmt --write` edits source files. Node is used for the protocol test and VS Code packaging. The compiler, language server and CLI use Zig.

## Python and JSON planners

Python tools for previewing building changes before writing IFC. Start with a window recipe, a graph of explicitly connected elements, or a room outline. Inspect the resulting changes in Python or as JSON.

This is an early alpha. Planning uses the Python standard library. The optional [slopifc](https://github.com/aectooling/slopifc) integration can audit property memberships and, with a compatible source build, regenerate an example IFC4 window assembly.

## Try it

Use Python 3.10 or later in a virtual environment.

```sh
git clone https://github.com/aectooling/slopifc-authoring.git
cd slopifc-authoring
python -m pip install .
slopifc-authoring stair examples/stair.json
slopifc-authoring preview examples/preview.json
```

The stair rises 2.8 m in two flights of eight risers. Each riser is 175 mm high. With a 1 m landing, the stair takes up 4.92 m in plan.

### Preserve a manual edit

```python
import json
from slopifc_authoring import edit, preview, recipe, render

state = recipe(["east-01", "east-02"], width=1200)
state = edit(state, "east-02", sill=750)
saved = json.dumps(state)

plan = preview(json.loads(saved), width=1600)
assert not plan["conflicts"]
assert len(plan["changed"]) == 4  # two windows and two openings
rows = render(plan["next"])
assert rows["opening/east-02"]["sill"] == 750

blocked = preview(state, keys=["east-01"])
assert blocked["next"] is None  # deleting east-02 would lose its edit
```

W1/1 stores width, height, pane count, frame width and sill height in a JSON document beside the model. Lengths in this recipe are **integer millimetres**. An override records its original default. Changing that default or removing the target blocks the batch. Supplying `live=` with rows in the same format also checks for unexpected edits and conflicting identifiers. Save `next` only after accepting the changes.

Preview identifiers are deterministic within the W1 example namespace. Choose unique placement keys across the project. The IFC adapter records actual window and opening GlobalIds separately.

### Find affected objects

```python
from slopifc_authoring import impact

ties = {"wall": [], "room": ["wall"], "ceiling": ["room"], "grid": ["ceiling"]}
changed, blocked = impact(ties, ["wall"], failures={"room": "open boundary"})
assert changed == {"wall": ["wall"]}
assert blocked["grid"] == (["wall", "room", "ceiling", "grid"], "open boundary")
```

Each key lists the objects it depends on. Supply all nodes, including roots. `impact` returns one deterministic cause path per affected node, rejects missing keys and cycles, and propagates failed prerequisites. The caller supplies the ties and preflight failures. Coincident geometry creates no implicit dependency.

### Clip a layout

```python
from slopifc_authoring import cut_grid, joist_runs

room = [(0, 0), (8, 0), (8, 4), (0, 4)]
shaft = [(3, 1), (4, 1), (4, 2), (3, 2)]
cells, bars = cut_grid(room, (0.6, 0.6), holes=[shaft], turn=15)
runs = joist_runs(room, every=0.5, holes=[shaft], origin=(0, 0.25))
assert abs(sum(c.area for c in cells) - 31) < 1e-6
```

Layouts use **metres**, local XY coordinates and counterclockwise degrees. Supply simple rings without redundant collinear vertices and disjoint holes strictly inside the outline. A cell may have several convex patches. Run fragments share their source line key. Point tangencies do not split a run. Boundary intervals are excluded. Joists are centrelines, so expand holes for clearance beforehand.

## Command line

Use `slopifc-authoring COMMAND [FILE]` or `python -m slopifc_authoring COMMAND [FILE]`. Omit the file or use `-` to read standard input. Each command accepts one JSON object, prints JSON and leaves files untouched.

| Command | Sample input | Result |
| --- | --- | --- |
| `preview` | [Window change](examples/preview.json) | Keyed before/after rows, conflicts and candidate state |
| `impact` | [Broken room boundary](examples/impact.json) | Affected paths and blocked branches |
| `grid` | [Ceiling](examples/grid.json) | Clipped panel patches, areas and bars |
| `joists` | [Shaft](examples/joists.json) | Parallel runs clipped around a hole |
| `stair` | [Two flights](examples/stair.json) | Balanced risers, pace, landings and horizontal length |
| `ramp` | [Two runs](examples/ramp.json) | Equal straight runs, level landings and heights |

Exit codes are 0 for success, 1 for conflicts or blocked branches and 2 for invalid input. The impact example deliberately exits 1. Flight plans measure distances along a straight axis. Slope means rise divided by horizontal run. These functions provide dimensions only. They do not check building codes or structural capacity.

## IFC integration

For direct property-set membership audits, install `python -m pip install ".[ifc]"` on a platform with a supported slopifc wheel.

```python
import slopifc
from slopifc_authoring.audit import membership

with slopifc.open("project.ifc") as model:
    report = membership(model)
    print(report["skipped"])
```

The audit retains valid siblings and reports missing or unsupported endpoints. It covers direct property sets only and leaves strict semantic queries unchanged.

The hosted-window example requires `EditableFile.execute_bim_command`. The published Windows slopifc 0.3.0 wheel lacks this method. To reproduce the tested source configuration, use Zig 0.17.1 and a separate checkout of the engine. From this repository in PowerShell, after installing the planning package, run the following.

```powershell
git clone https://github.com/aectooling/slopifc.git ../slopifc-engine
git -C ../slopifc-engine checkout 2281a38ed4f1e3d7d79b36baa34c22d76bd1c178
Push-Location ../slopifc-engine
zig build python -Doptimize=fast -Dtarget=x86_64-windows-gnu -j1
Pop-Location
$env:PYTHONPATH = (Resolve-Path ../slopifc-engine/packages/python/src).Path
python examples/window_replay.py out/ward
```

[The example](examples/window_replay.py) writes initial, edited and rebuilt IFC/JSON pairs to a new directory. It checks all 20 windows and openings after reopening. It supports overall width and individual sill changes on its own straight-wall fixture. Replay on the original seed avoids accumulating old geometry through repeated incremental updates. Keep the original pair. The adapter rejects mismatched input bytes and never purges the model.

## Development

```sh
python -m pip install -e .
python -m unittest discover -s tests -v
```

The tests skip integrations whose bindings are unavailable. See the [roadmap](ROADMAP.md) for remaining work. Contributions should include a small example, an invariant to test and the behavior on unsupported inputs.

MIT licensed. The first recipes, dependency walk, clipped layouts and IFC probes grew out of the slopifc authoring experiments.
