# slopifc-authoring

Write a building in `.slopifc`, compile it to a deterministic JSON plan and inspect the result before creating IFC. Lengths, angles and materials are ordinary values, so one changed number carries through the whole building.

## Live IFC preview

**Trying a portable playground?** Unzip the whole folder and run `node server.mjs` there with Node.js 22 or later. Open the local address it prints. You can [package a copy from source](editors/web/README.md#make-a-portable-copy) for a colleague who has no compiler or SDK installed.

Compare [design options](docs/options.md) without copying the project. In the playground, open Alder Lane and select **Options → Wider house → Try option**. Inspect the coloured model and the before-and-after room areas, materials and orders. Try **No garage** to see removals.

Open the [local web playground](editors/web/README.md) in a browser or T3 Code Preview. Type or drag a number and watch the model change. Click an object to find its line. Without a project folder, **Ctrl+S** downloads the editable source. To [hand off a revision](editors/web/README.md#hand-off-a-revision), save to a project folder and choose **IFC, plan & schedules** beside **Export IFC**. The language server, compiler and geometry engine all run in the page as WebAssembly.

Install the local Windows x64 VSIX from [the extension build](editors/vscode/README.md). Open [Alder Lane](examples/alder/house.slopifc) in a trusted folder and run **slopifc: Open Live IFC Preview**. Edit the [storey height](examples/alder/lib/datums.slopifc) without saving. The panel keeps its camera while the model stays in view and shows the last valid scene during an error. Use **slopifc: Export IFC to New Folder** to write a verified IFC, plan, manifest and [three CSV reports](docs/schedules.md). Select **Rooms** in the preview to inspect named spaces, areas and overlaps.

For grid intersections, level-based placement and survey alignment, open the [survey frame](examples/components/survey.slopifc). The [coordinate guide](docs/language-reference.md#project-coordinates) covers checking a survey against known marks and exporting IFC4.

In the playground, open [Pick two edges](examples/components/pick.slopifc) and use **Constraints** to set a distance between the door and window jambs. Try [switching the pinned jamb](examples/components/jambs.slopifc) or [turning two return walls](examples/components/returns.slopifc). The [constraint guide](docs/language-reference.md#element-constraints) covers geometric references and the rules that use them.

New to the language? The [fundamentals](examples/fundamentals) show it in 36 small steps, from [a first part](examples/fundamentals/part.slopifc) to [building stages](examples/fundamentals/stages.slopifc). The [playground](editors/web/README.md) lists them in order.

Each example has its parameters at the top: the [Farnsworth House](examples/farnsworth.slopifc), an [office](examples/office.slopifc), a [warehouse](examples/warehouse.slopifc), a [diagrid tower](examples/diagrid.slopifc), a [ribbed dome](examples/dome.slopifc), a [timber lattice](examples/lattice.slopifc), [four stairs](examples/stairs.slopifc), [seven roofs](examples/roofs.slopifc), the [pipes and ducts of a washroom](examples/pipes.slopifc), a [studio drawn from one line](examples/outline.slopifc), a [farmhouse roofed from its outline](examples/farmhouse.slopifc), a [honeycomb of rooms](examples/honeycomb.slopifc), a [showroom with a bowed glass front](examples/showroom.slopifc), a [room with joists, boards and tiles](examples/fill.slopifc) and a [street of houses up a hill](examples/street.slopifc). [83 sample models](examples/models) cover everything from a door to a cathedral, a harbour and a roller coaster. For smaller examples, try the [sloped L section](examples/components/brace.slopifc) and [quarter bend](examples/components/bend.slopifc). See [native geometry support](docs/language-reference.md#native-member-geometry) and [project discovery](docs/editor-tooling.md#editing-a-project).

## Native Zig compiler

Start with [Alder Lane](examples/alder/house.slopifc), the [small gable-roof house](examples/house.slopifc) or the [component examples](examples/components). Their native path uses Zig from source parsing through geometry and IFC4 export. It links against the slopifc native SDK. Running a built executable requires only the executable and matching shared library. The standard modules are embedded at build time.

Build with Zig 0.17.1. Put the SDK headers `slopifc_native.h` and `slopifc_geometry.h` and the matching native library in `out/zig-sdk`, or pass `-Dsdk=/path/to/sdk` to both build commands. Use an SDK with BIM commands, including wall connections and roof clipping. The Windows build was tested with the SDK from the December M01 sample collection.

For the playground, add `slopifc_native.wasm.a` to the SDK (`zig build native-wasm` in slopifc) and run `zig build playground`. This installs both WebAssembly modules.

~~~powershell
zig build
zig build test
node tests/identity.mjs
node tests/compare.mjs
node tests/options.mjs
node tests/alder.mjs
.\zig-out\bin\slopifc-authoring.exe check examples/alder/house.slopifc
.\zig-out\bin\slopifc-authoring.exe build examples/alder/house.slopifc --project "Alder Lane, plot 1" -o out/alder
.\zig-out\bin\slopifc-authoring.exe build examples/components/bolts.slopifc --identity detail-01 -o out/joint
.\zig-out\bin\slopifc-authoring.exe orders examples/components/orders.slopifc
.\zig-out\bin\slopifc-authoring.exe takeoff examples/components/quantities.slopifc
~~~

[`compare OLD NEW`](docs/language-reference.md#which-issue-this-is) compares two programs or issued IFC files by GlobalId. It reports product changes, task assignments and survey changes. Add `--json` for machine-readable output. A partial result or schema mismatch returns a nonzero exit code. Identity warnings go to stderr.

Give each model a stable key with `project(identity: "quay-structure")` before issuing revisions. Otherwise a rename can change every exported ID even when the two programs compare as unchanged.

`compile FILE` writes the resolved plan to stdout. `build` reopens the IFC, verifies product IDs, then publishes the model, plan, manifest and CSVs in a new directory. Use `schedule`, `orders` or `takeoff` to get one report on stdout. Try the [window order](examples/components/orders.slopifc) and [quantity takeoff](examples/components/quantities.slopifc).

- [Native compiler](zig/main.zig) and [language reference](docs/language-reference.md)
- [Reed Bank data centre](examples/reedbank/README.md) with three equipment scenarios and a roof-off coordination view
- [Drawing tools](docs/drawings.md) for IFC sections, mixed-size PDF sets, monochrome title blocks, linked registers and label checks
- [Bundled component libraries](lib/std) for profiles, casements, fasteners, materials, stairs and roofs
- [Editor setup](docs/editor-tooling.md), [VS Code extension](editors/vscode) and [generated API reference](docs/api-reference.md)
- [Local libraries](examples/components/README.md) and the [layered studio](examples/components/studio.slopifc) with a [material catalogue](examples/components/materials.slopifc) and [material reference](docs/language-reference.md#materials-and-layers)

The native build covers keyed assemblies, joined walls, layered floors, panel roofs, spaces, hosted openings and typed parts in composed 3D frames. It uses floating-point measurements and checks inferred dimensions across functions, records, modules and branches. Invoke the executable by path to select the native build.

## Editing without the IFC SDK

The IFC engine owns the `slopifc` command. Use `slopifc-authoring` for authoring and `slopifc-tools` for SDK-free formatting, linting and reference help. When upgrading, use a fresh install directory so an old authoring copy of `slopifc.exe` cannot shadow the engine on PATH.

Build the standalone Zig tools with `zig build tools` and run their tests with `zig build test-tools`. The language server uses stdio. The [VS Code extension](editors/vscode/README.md) starts it automatically. Open an entry or an imported library. The server discovers importing entries inside the workspace. Use **slopifc: Select Project Entry** if several entries share a library.

~~~powershell
.\zig-out\bin\slopifc-tools.exe fmt examples/components/studio.slopifc
.\zig-out\bin\slopifc-tools.exe lint examples/components lib/std
.\zig-out\bin\slopifc-tools.exe reference --json
node tests/lsp.mjs
~~~

Only `fmt --write` edits source files. Node is used for the protocol test and VS Code packaging. The compiler, language server and CLI use Zig.

## Limitations

- **IFC4 only.** IFC4 has no types for roads, railways, bridges, tunnels, harbours or earthworks. Models of these are written with the right shapes, but as general elements such as slabs, beams, civil elements and proxies. Software that looks for a road or a bridge will not find one. IFC4X3 has these types and is not written yet.
- **Design, not calculation.** Connections, construction stages and revisions are recorded as stated. Flow, structure, cost and dates are not calculated.
- **Far from the origin.** A shape with a hole can be missing from the live preview when it stands kilometres from the origin. The exported IFC is complete.

See the [roadmap](ROADMAP.md) for remaining work. Contributions should include a small example, a test and the behaviour on input that is not supported.

MIT licensed.
