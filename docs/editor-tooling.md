# Editor tooling for .slopifc

**Native Zig tools · 0.6.0 · December 2026**

## Try the tools

Run `zig build tools` with Zig 0.17.1 to build `slopifc-tools` and `slopifc-lsp` in `zig-out/bin`. The tools have no IFC SDK or Python dependency. The [VS Code extension](../editors/vscode/README.md) bundles the Windows x64 server. Install the VSIX locally and open a trusted project. Other clients can launch `slopifc-lsp` over standard input and output with no arguments.

```powershell
.\zig-out\bin\slopifc-tools.exe fmt examples/components/studio.slopifc
.\zig-out\bin\slopifc-tools.exe fmt --check examples/components
.\zig-out\bin\slopifc-tools.exe lint --json examples/components lib/std
.\zig-out\bin\slopifc-tools.exe reference --json
```

`fmt` prints one file. Pass `--write` to replace files after an equivalence check, or `--check` to detect drift. Both flags and `lint` accept directories recursively. Use `-` for stdin with read-only commands. Lint checks syntax, names, duplicate bindings and unused private bindings or imports. Diagnostics use one-based display coordinates and zero-based UTF-8 byte offsets. Exit 1 indicates findings or formatting drift. Usage and I/O failures return 2. The SDK-linked compiler exposes the same three commands.

## Editing a project

Open the [steel example](../examples/components/materials/steel.slopifc). Hover over `210GPa` to see its value in pascals. Replace it with `210G` and request completion with Ctrl+Space. Accepting `210GPa` replaces the whole literal. Try `7.85g/cm3` in the modulus field to see a diagnostic on the incompatible value. See [material units](language-reference.md#material-units) for all supported spellings.

Set `SLOPIFC_BENCH=1` when running `node tests/lsp.mjs` to measure 40 warm completions and unsaved catalogue edits. The edit timing includes a document symbol request after the diagnostic refresh. These local timings include stdio and exclude UI rendering.

Start with a single edit to [Alder Lane](../examples/alder/house.slopifc). Open [walls.slopifc](../examples/alder/lib/walls.slopifc), type `d.st`, select `study`, then jump to its definition in [datums.slopifc](../examples/alder/lib/datums.slopifc). Change `3.1m` to `3.3m` without saving. Find every use across partitions, rooms and furniture. See which checks fail and where. Formatting and completing this edit should never generate an IFC file.

Open [datums.slopifc](../examples/alder/lib/datums.slopifc) alone to discover its importing house. A single open importing entry is preferred unless you select another. Discovery tests actual transitive imports in the nearest matching directory, looking at the containing directory and up to five ancestors inside the LSP root. Without a workspace root it checks only the containing directory. Discovery stops at 64 .slopifc candidates or 4096 directory items. Open an entry directly for larger or unconventional layouts.

The entry directory is the import boundary. The editor and compiler resolve canonical paths, reject escapes and prefer unsaved text, including new files with existing parents. F12 follows declarations and imports. Public rename refreshes disk text first and checks sibling consumers discovered for the target. Review workspace edits for external consumers beyond this search. Unresolved entry choices, incomplete documents, collisions, parameters, bundled symbols and occurrence keys restrict rename.

The server uses full-document synchronization, versioned edits and UTF-16 positions. It drops old versions. VS Code sends file watcher events for external changes. Other clients should send `workspace/didChangeWatchedFiles`. Query `slopifc/project` with `{textDocument:{uri}}` and use `slopifc/selectEntry` with the same parameters plus an absolute `entry` from the returned `entries`. Counters report parsed documents, inferred modules and evaluated entries in the last refresh.

Syntax trees and lexical indexes are cached by canonical path and exact text. An ordered vector of dependency revisions invalidates each affected module's inferred exports and its importers. Independent entry diagnostics are reused. A dirty entry still runs full bounded evaluation and validation synchronously, with a 64-module compiler budget, 128-document editor graph and 1 MiB per source. The editor tolerates unfinished tokens and tries up to eight preceding line breaks for a complete prefix to supply hints. Only strict trees drive compilation.

The compiler and editor infer the six measurement dimensions, scalar arithmetic, level offsets, record fields and function results at known call sites, including pipes and imported definitions. Both arms of a conditional are checked where types are known. Only the selected arm runs. Higher-order collections, unknown values and general constraints can still require evaluation. Some assembly errors point to the final call. See the [native geometry limits](language-reference.md#native-member-geometry).

Try `glazing.` and `glazing.Station(code: "W18", ` in [casements](../examples/components/windows.slopifc). Completion and signature help work on incomplete calls. A typed record slot can suggest a matching unit, and a misspelled member can suggest a unique nearby name. See the [generated API reference](api-reference.md).

F12 on a name from a bundled library answers with a `slopifc-std:/roofs.slopifc` address, which the VS Code extension and the playground show read-only. The result of `textDocument/prepareRename` has an extra field `shared`: the file of a public name, or null.

## How the formatter lays out code

The formatter has one layout for a program, as Prettier has. It depends on the width of a line, 80 characters, and not on where the author broke the lines. So a list that shrinks goes back to one line by itself, and two people get the same text. What it keeps is what means something: the ends of statements, comments, and one empty line where there were some. It only changes the space between tokens and checks that the syntax tree stays the same. Text that does not parse is left as it is.

1. **What fits on a line is one line.** `door |> at(1m)` stays as it is.
2. **What does not fit breaks from the outside in**, with two more spaces for each level.
3. **A chain** puts every step on its own line. All `|>` of one chain stand below each other, one level under the value that the chain starts from. A chain of three steps or more does this from 60 characters on. If there is only one step, it stays behind the closing bracket of a value that is broken, as in `) |> join()`.
4. **A call, list or record** breaks after its opening bracket, with one item on each line, and closes on a line of its own. The condition of an `if` stays behind the bracket.
5. **A labelled record of plain values** inside a broken call, such as the lines of a grid, puts one entry on each line, below the first one, and its bracket below them.
6. **Plain values fill the lines** instead: numbers, names, sums and points, such as the corners of an outline. Parameters with plain defaults do too.
7. **The last item can open on the line of the call** if it is a function or a list or record in brackets, as in `repeat(3, i -> do` or `host({`.
8. **A function** has its body on the next line if it fits there. Otherwise the body begins after the arrow.
9. **A sum** that is too long moves below its name, or else goes on after an operator.

Before:

```
assemble(
  walls: plan |> walls(thick, from: ground, to: cover, material: "Brick")
    |> host(south: {door: win.door(1m, 2.1m) |> at(4m), kitchen: win.window(1.6m, 1.3m, sill: 900mm) |> at(1.8m)}),
  roof: cover)
```

After:

```
assemble(
  walls: plan
    |> walls(thick, from: ground, to: cover, material: "Brick")
    |> host(south: {
      door: win.door(1m, 2.1m) |> at(4m),
      kitchen: win.window(1.6m, 1.3m, sill: 900mm) |> at(1.8m)
    }),
  roof: cover
)
```

Comments and texts are never broken, so a line can be longer than 80 characters. A file takes the line endings of its first line.

## Order of grid lines and levels

`W_ORDER` marks the first line of a `grid`, or level of a `project`, that turns back: `{A: 0m, B: 4m, C: 8m, D: 7m}` goes east and then west again at `D`. The program still builds, since the order does not change the model. Any one direction is fine, also from high to low. The check uses the computed values, so it sees through names and sums.

## What the colours mean

Two things colour the code. The words themselves give the first colours at once: comments, texts, symbols, keywords, labels, calls, numbers and their units. In VS Code that is the grammar, in the playground `colors`. Then the server says what each name is, as standard semantic tokens (`textDocument/semanticTokens/full`), from the same analysis that finds errors. Any client that knows semantic tokens can use them.

| Part of the token | Values                                                               | Says                                  |
| ----------------- | -------------------------------------------------------------------- | ------------------------------------- |
| type              | `namespace`, `function`, `type`, `parameter`, `variable`, `property` | what the name is to the language      |
| modifier          | `declaration`, `defaultLibrary`, `library`                           | where it is made, or where it is from |
| modifier          | `quantity`, `shape`, `product`, `level`, `material`, `text`          | what its value is, if that is known   |

A name has the same colour wherever it is written in a file. If its value is unknown, or a parameter gets different things in different calls, it has no value modifier.

In the playground, what is written out has the clear colours: numbers amber with a dimmer unit, texts and symbols green, functions blue, and those built into the language a quieter blue. A name has only a tint of its value: sand for a quantity, teal for a shape, rose for a product, lilac for a level, olive for a material. Parameters are italic.

VS Code takes the colours of the types from your theme. To see the values too, add a rule to your settings:

```json
"editor.semanticTokenColorCustomizations": {
  "rules": { "*.level:slopifc": "#cdc3e4", "*.material:slopifc": "#d3d6ad" }
}
```

## The language server in the browser

`zig build tools` also makes `slopifc-lsp.wasm`, about 1.3 MB, for the [playground](../editors/web/README.md). It is the same server from the same sources. [web.zig](../zig/web.zig) replaces stdio with three functions and the file system with nothing at all: the page opens every file of the project as a document.

| Function | Runs        | Does                                                        |
| -------- | ----------- | ----------------------------------------------------------- |
| `serve`  | in a worker | takes one JSON-RPC message and returns a list of messages   |
| `format` | in the page | returns the formatted text, or nothing if it does not parse |
| `colors` | in the page | returns the syntax colours, from the tokens of the server   |

The module needs no imports. The page must allow `wasm-unsafe-eval` in its content security policy.

Run `zig build playground` with `slopifc_native.wasm.a` in the SDK to install both modules. The compiler is a second module, `zig-out/bin/slopifc-compiler.wasm` (12 MB, 3.7 MB compressed), with the slopifc engine linked in. Its functions `preview` and `ifc` take a JSON list of `{path, source}` with the entry first, and return the preview frame described below or the IFC file. After either of them `failed` says whether the answer is an error message instead. It runs in a worker of its own. The engine imports a few WASI functions: only the clock and random bytes do anything, all others answer that there is no such file. It has one thread, so large models take up to twice as long as in the native compiler. Both make the same model with the same GlobalIds.

## Coordinates in the viewer

Open [the survey frame](../examples/components/survey.slopifc) and start the preview. **Grid** draws axes on the model. The list of levels gives storey heights. **Survey** shows them as survey heights and gives the easting, northing and height of the point you click, without moving the camera. Letters and numbers are axis tags. Labels may hide on collision at low zoom. The point readout clears after a geometry refresh.

Change the bay spacing from 4 m to 3 m. The end posts should move by 2 m. Change the bearing from 25deg to 35deg to trigger an A2 control error. The preview keeps its last valid scene until the edit is corrected. See [project coordinates](language-reference.md#project-coordinates) for limits and conventions.

## Dimensions on the model

In the [playground](../editors/web/README.md), click an object to see its dimensions in millimetres. Click a number to edit it in place, or drag the object. A checked dimension edit changes a single number in the source. Use **View** to look from above or from a side, zoom to a selected part or hide an obstruction. **Show hidden** restores the hidden geometry. These view choices have no effect on exports.

Hover over the gap between openings to see how the two half-widths and the gap give the centre of the moving opening. The calculation follows the wall from its start, including on a rotated wall. A padlock under a dimension turns two supported marks on different elements into a `constrain` line. The playground compiles this line and checks that the references stay in place before writing it. See [Lock a measured gap](../editors/web/README.md#lock-a-measured-gap) for a worked example.

Releasing a padlock keeps the measured positions. The compiler identifies which opening would lose its driver, including in a chain with a pinned end. The editor can write its solved centre to an unambiguous length parameter within its limits. It tries the change against the project and checks that the remaining rules and measured references are preserved. One undo step covers the changed files. The **Remove** button in **Constraints** instead removes the rule with the original base values.

The solver reports which opening's centre a rule determines, including when a pin reverses the direction. For a named length passed directly to `at`, the compiler traces the argument back through function calls to its declaration. **Code** shows the solved position beside that declaration. **Numbers** keeps the base value editable and reports the solved value separately. An expression such as `at(offset + x)` has no single input that represents the centre, so neither input gets a solved label.

### What is measured

| Object                 | Strings                                                                                                                                                |
| ---------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| a door or a window     | along the wall from end to end over the edges of each opening of that storey, the wall as a whole, and up from the foot of the wall over sill and head |
| a wall                 | the same along it, its height, and across it to the face of the nearest wall on either side                                                            |
| a column or a post     | centre to centre through its row in both directions, and its height                                                                                    |
| a beam                 | from post to post below it, or else from end to end, and centre to centre to the beams beside it                                                       |
| furniture and the like | its sides and the distance to the walls around it, and its height                                                                                      |
| a slab, a roof         | its sides and its thickness                                                                                                                            |

A grid line between two members, or beyond the last one, is measured too if no member stands on it.

Click a length and a small **grip** appears on the line at each end of it. Drag one to another edge, centre or grid line, and its name shows where it goes. On another end of the string, the two become one. A click on a grip goes from an edge to the centre and to the other edge. **Reset dimensions** puts them back. The page remembers the ends of each object until it is closed. They are not part of the code.

A string lies in the space of the model, with its strokes and its numbers. It is beside the object in one of its planes: a height on a face, a length in plan on the ground or on a face. Of the edges and sides where it could be, it takes the one that is seen most from the front, so it can change sides while you orbit.

### How a length finds its number

What a string shows is rarely what the code says. A door is `at(4m)` with its middle, and the string shows 3650 from its edge to the end of the wall. The page does not know what `at` or any other function does with its arguments. It asks the compiler instead.

1. **Try.** For one length in your files, build the model once more with that length 10 mm longer, or by what its limits leave.
2. **Compare.** See how far each edge, centre and grid line of the strings went for it. That is the rate of the length there: 1 for the door's edges, 0 for the end of the wall.
3. **Decide.** A part of a string can be typed if some length has a different rate at its two ends. If there are several, first comes one that moves the object itself, one to one, that changes little else, and that is about as long as the part.
4. **Type.** The length in the code changes by what the part has to change, divided by the difference of the rates. For 3500 instead of 3650, `4m` becomes `4.15m`.

A part that no length of your files changes is shown in a paler colour and cannot be typed, such as one that a library or an angle sets. The lengths that change the object but no part of a string are named under **also set by**, as links.

The same build tells which other objects a length changes. They are shown while the mouse is on the part.

### Cost

When the solver identifies the literal or named distance of a locked opening, the editor matches its magnitude to the measured span. A match can be edited as soon as the dimensions appear. A zero gap needs a trial to establish the direction. Calculated distances also wait for measurement. The compiler checks every proposed change against both measured edges before it can be applied.

Up to three workers try the lengths that could set the dimensions. Lock distances come first, followed by previously used inputs, numbers the size of a measured span and the remaining numbers in order of proximity in the code. A matching value alone cannot make an input editable. A named spacing that moves the marks one to one without resizing an opening can be used as soon as a worker confirms it. Other gaps wait for the search to settle so a width found early doesn't take the place of a position. After four seconds the search pauses and offers **Check more**.

The compiler’s `measure` export evaluates the edited program and groups products that affect one another’s geometry. A wall, its openings and their fills stay together. A worker can reuse the geometry of unchanged groups across trials, with a 64 MiB target for retained shapes. It returns only the data needed to measure the products, cuts and grids. The usual preview is the fallback. Typing an edit still checks the full preview, and IFC export uses the full model.

From 250 products, the page calculates coordinates on demand. Each worker indexes the exact files behind the displayed scene with `measure_base`, without writing a second IFC. For each trial, `measure_delta` returns the changed groups, the old product IDs to remove and the current grids. The page combines those with the unchanged geometry on screen. Changing any source file replaces the index. The worker can use a full measurement when it cannot safely separate the groups.

Matching storeys can share local meshes within a trial. Each product keeps its own elevation, identity and opening references. A different cut height, a sloping placement or a roof clip prevents sharing. From 1,000 products, one worker starts indexing after a second of idle time. A click can start discovery immediately.

For each checked edit the playground evaluates the program and generates every IFC record. From 250 products, `redraw` compares the typed records with those of the last successful drawing. If the project, namespace, entity IDs and types still match, it opens a private copy of that IFC and commits only changed attributes. A change in record layout, an unsupported value or a rejected update takes the full creation path. Grids, survey data and extra levels are attached afresh. The worker keeps one assembly snapshot of up to 32 MiB. Exports always build the whole model from source.

The geometry engine can reuse triangles, normals and colours from the previous drawing. It meshes changed groups in the new IFC file and rebuilds product links, source positions, constraints and room analysis. The worker keeps at most one drawing’s geometry, with a separate 32 MiB retention limit. Incomplete geometry or uncertain placement triggers a full preview.

When the user types several distances during a slow check, only the latest pending value gets checked next. Accepting a checked value reuses its drawing, header and measurements only if every source file still matches. For large drawings with at least two search workers, one worker tests the same number in the proposed source while the drawing builds. That answer is available only to the accepted drawing and the exact trial text. If it fails, the normal search retries it.

When a literal directly sets a width or height on the picked element, the editor can keep the same number editable while it checks what else moves. Both drawings must agree with the literal, the change must be one-to-one, and the source position and both measured faces must still match. The next value goes through the same model check before it can be applied.

After building the playground, run `node editors/web/dimensions.bench.mjs` to time the first click on the library, office and tower. Each starts three fresh search workers. The output gives milliseconds from picking a product to seeing the dimensions (`shown`) and to being able to edit the specified number (`editable`). Add `--edit` to increase each target by 50 mm, time validation (`check`), report the difference from the requested value (`residualMm`) and time how long after acceptance the same number becomes editable again (`reedit`). This also tests changing the typical office storey height. Timings exclude scene loading and browser painting. Repeat the run on the same machine to compare changes.

Changing selection can reuse measurements from the same compiled model. The playground stores changes to the measured products within an estimated 16 MiB budget. Repeated translations and changes of shape share a record only when every coordinate can be restored exactly. The new selection uses its own axes and witness lines. For up to twelve recent selections the playground remembers which numbers have been tried and how the measured elements responded, with an estimated 8 MiB budget. Returning to an interrupted search resumes it. A paused search still offers **Check more**. An edit fades the measurements until the new model is ready. Each rebuild starts a fresh set of answers.

### Typing and dragging

Type millimetres such as `4200`, metres such as `4.2m`, or a sum such as `+100` or `8m/3`. The source keeps its own unit and limits. For lengths of at least 100 mm and for zero gaps, decimal values below 10 or up to twice the current length are shorthand for metres. For example, on a 9 m wall, `9.9` and `10.5` both mean metres. On a 1.1 m gap, `+0.5` adds half a metre and `+0.5mm` adds half a millimetre. On shorter nonzero parts, decimals mean millimetres. The preview shows how the input was read. Explicit units always take precedence. If the number is in another file, that file opens at it.

On a sloping member the marks follow the new axes, so changing its tilt cannot masquerade as a change of width. The editor can refine the same source number twice using the measured change. It tries to get within 0.05 mm even when the label already rounds to the requested length. Each attempt obeys the parameter limits. A reversed response or a large jump stops the correction. The preview and the applied edit use the same checked build.

A row of joists can change when a member meets a flue. If a test move removes a measured edge, the editor tries the other direction and then a smaller step. During preview it keeps the two selected marks together and measures the new neighbours. If a different member falls between the selected marks, it gets its own tick after the edit. When a spacing is unreachable because the number of members changed, the message shows the two counts and the resulting spacing.

The rate predicts the edit. After a pause the compiler builds a trial model and the editor measures the same two marks again. If the selected element or an edge disappears, the build fails or the result misses the target by more than 0.25 mm, the original source stays in place. Otherwise the model previews the edit, including linked centres in **Code** and **Numbers**. The field stays at the original click position. **Enter** applies the checked result and **Esc** discards it. **↑** and **↓** move by the snap step, or ten steps with **Shift**. When more than one parameter can set the dimension, **Alt+↑** and **Alt+↓** switch between them without changing the requested distance.

What the rest of the model covers is drawn faint. A string first looks for a place in the open, and stays put while something is dragged or typed. The faint numbers and grips work as the others do.

Dragging on the selected object moves it, and the cursor shows a cross of arrows there. Dragging anywhere else turns the view. The object goes along the number that fits the mouse best, one that moves only this object before a shared one. A drag stops at multiples of the **Snap** setting for the unit of the number, 5 mm or 0.05 m at first, and Shift makes it ten times coarser. The model is built when the drag pauses or ends. In between only the object itself is drawn moved, so a hole in a wall follows a little later. A drag or a typed length is one step for Ctrl+Z.

A click on the model gives it the keyboard. Tab goes through the dimensions and their grips, Enter opens a dimension or moves a grip on, Esc leaves it, and Esc once more deselects. During a drag Esc puts the number back.

Other ways were weighed. Reading the call that made the product needs a table of every function and its arguments, and breaks with each function a user writes. Carrying the source of every value through the evaluator tells where a number came from, but not what it does to the shape. Asking the compiler needs neither, and is right for user functions and libraries alike.

## Live IFC preview

Open a trusted local folder and a .slopifc entry. Choose **slopifc: Open Live IFC Preview** from the Command Palette or use the preview icon in the editor title. Opening a library also works. If two entries import it, choose **slopifc: Select Project Entry**. A selection lasts until the server restarts.

1. Open `examples/alder/house.slopifc` and start preview. In `lib/datums.slopifc`, change `storey_height` from `2.7m` to `2.9m` without saving.
2. Drag to orbit, right-drag to pan, scroll to zoom and choose **Fit** to reframe. Click an object to see its name and IFC class. The rest fades. Windows and doors show overall dimensions when supplied.
3. Clicking a product with a source in the project jumps to the constructor that made it. A shared constructor can make several products. An object made by a library, such as a roof of `std:roofs`, leads to your call. The library line is a second link beside **Fit**. With the cursor on a line, the objects it makes are highlighted.
4. Click a level to cut the model there. **Whole model** restores it.
5. Where a model states its construction [stages](language-reference.md#what-is-built-when), **Stages** opens a slider that shows what stands after each one, from before the works to the end. Openings in a wall show from the start, since each product has one shape.
6. **Flow** appears when you click something that is connected with `feed`. It darkens everything that feeds it and everything it feeds, with arrows for the direction, and names its neighbours.
7. Try `2.9deg` for the storey height. The panel shows the error and keeps the last valid model in grey. Fix the input to resume. Selection follows a surviving GlobalId. Source jumps pause when the scene is stale.
8. Select **Rooms** for labelled spaces and plan areas. Open the overlap count and choose a room to locate its source. A model with only rooms opens in this view.
9. Use **slopifc: Export IFC to New Folder** to write `model.ifc`, `plan.json`, `manifest.json`, `schedule.csv`, `orders.csv` and `takeoff.csv` from current buffers. Choose a folder name that does not exist. Preview itself creates no files.

Try `examples/components/brace.slopifc` and `examples/components/bend.slopifc` for directed profiles. The bundled Windows x64 compiler and SDK run in a local worker process. The webview requires WebGL 2. All scripts and styles ship with the extension.

### Local protocol and verification

The extension reuses esbuild to bundle TypeScript, React, React Three Fiber and Three.js. One panel previews one project. It debounces edits for 200 ms, cancels older processes and rejects late responses by revision. Each refresh starts the SDK-linked compiler in `preview FILE` mode. It reads a JSON array of `{path, source}` overlays on stdin, authors IFC in memory and reopens it through the SDK. A little-endian 32-bit byte count precedes padded UTF-8 JSON metadata and tightly packed vertex, index, instance, transform and colour arrays. Geometry ABI v2 is required. The host limits inputs to 16 MiB and frames to 128 MiB. A full scene replaces the previous one only after successful decoding. `build-buffers FILE -o NEW_DIRECTORY` takes the same input and uses the normal verified export path. Neither command communicates with the SDK-free LSP.

Each preview product has a `source` for its constructor. For a constructor in a bundled library, `caller` gives the innermost project call that led to it. Both use `{path, line, column}` with one-based positions. A product without a separate library call has `caller: null`.

Run `zig build`, `zig build test` and `node tests/lsp.mjs`. In [editors/vscode](../editors/vscode), run `npm ci`, `npm test` and `npm run package`. The tests exercise real worker output, ray picking, source matches, revisions, GlobalIds, explicit export and both sweep fixtures. The [extension-host test](../editors/vscode/integration/preview.cjs) takes the examples folder as its VS Code workspace. Run with a fresh user data directory, the extension folder as `--extensionDevelopmentPath` and the test file as `--extensionTestsPath`. It measures an edit through the animation frame following the Three.js draw call. It does not measure monitor presentation or GPU completion.

Regenerate the reference with `slopifc-tools reference > docs/api-reference.md` in a UTF-8 shell after changing signatures.

## Design notes and remaining goals

The following notes capture the original design and acceptance criteria. The release description above identifies the implemented subset.

### One analysis engine

Build a native Zig library for parsing, resolving names and answering queries. Use it in the compiler, CLI and language server. Keep the editor executable independent of the IFC SDK so an author can open a project without installing a geometry engine. The current [build](../build.zig) links the CLI with the SDK at startup. A second, small `slopifc-lsp` target can share the Zig modules and embedded standard library while omitting that link. Provide an editor-only build step that also works when the SDK directory is absent.

| Existing code                                                       | Reuse                                                                                      | Missing for editing                                                                                                                                                                             |
| ------------------------------------------------------------------- | ------------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [parser.zig](../zig/parser.zig)                                     | Token rules, operator precedence, significant line breaks, entry and library modes         | The lexer skips comments and whitespace, decodes strings and reduces some newlines. Nodes lack end positions and parenthesized expressions lose delimiters. Retain raw token ranges and trivia. |
| [eval.zig](../zig/eval.zig)                                         | Import boundaries, module cache, lexical captures, private exports and evaluation budgets  | Modules currently read from disk. Introduce a source provider for unsaved text, a dependency graph and an index that works before evaluation.                                                   |
| [value.zig](../zig/value.zig) and [standard libraries](../lib/std/) | Named fields, record schemas, unit types, kit signatures, library functions and stock rows | Expose declarations, parameter types, argument positions and docs through one registry. Keep validation and tooling on the same metadata.                                                       |
| [assembly.zig](../zig/assembly.zig)                                 | Geometry checks, including opening clearance                                               | Keep project and library source locations together.                                                                                                                                             |

**Source model.** Keep an immutable UTF-8 buffer per document version. Use half-open byte ranges internally, including individual identifiers in `d.study`, constructor argument labels and lambda parameters. Convert through a line index to the position encoding negotiated with the client. Test UTF-16 positions with non-BMP text before a diagnostic. Keep the compiler's one-based display coordinates separate.

**Incomplete input.** Add editor recovery to the existing parser. Represent a missing member after `d.` or a missing value after `sill:` with a zero-width placeholder. Resume at a comma, closing delimiter, or statement boundary at the same nesting level. Limit recovery work and diagnostics. Strict compilation must still reject malformed source. A recovered tree can answer completion but cannot drive an export or a rename.

**Workspace.** Use an explicit entry file per project, with an editor command to select one. Infer it when a library has a single known importing entry. For an isolated library, provide local diagnostics and ask for an entry only when a whole-model operation requires one. Keep the entry directory as the import boundary even when the editor opens a larger repository. Canonicalize paths and check containment, including symlinks. Read open buffers before disk. Cache by project, canonical module ID and version. Invalidate changed modules and their reverse dependents, including users of a shared datum. Cancel stale requests and discard results for superseded versions. Never crawl unrelated workspaces.

## Author-facing behavior

| Interaction                                                                  | Expected behavior                                                                                                                                               |
| ---------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Type `glazing.` in [windows.slopifc](../examples/components/windows.slopifc) | Offer public `W18`, `Casement`, `Station`, `schedule` and other exports. Hide private `_stock`.                                                                 |
| Type `glazing.Station(code: "W18", `                                         | Offer `centre:` and `sill:` with length placeholders. Hide the supplied field. Show the complete constructor signature and current argument.                    |
| Type `axes \|> walls(`                                                       | Count the piped value as argument one. Highlight `thickness`, then offer remaining parameters.                                                                  |
| Hover `d.study`                                                              | Show its declaration, file, type and the last valid constant value if available. Mark stale values explicitly.                                                  |
| Hover `W18`                                                                  | Show the stock casement's width, height and panes. For a quoted catalogue key, offer lookup only when the referenced catalogue is known.                        |
| Enter `sill: 30deg`                                                          | Underline the supplied angle. Explain that the field requires a length and link its declaration. Never guess the intended unit.                                 |
| Set an opening above its host                                                | Show the failed check at that row with the opening mark and a related location for the host. A failure in a shared function should also point to its call site. |

Index references using a declaration ID scoped to the module and lexical scope. Follow import aliases and declaration-before-use rules, including bindings captured by closures. Infer simple types from literals, declared records, function parameters at known call sites and pipe inputs. Unknown values remain unknown. The evaluator runs selected branches, so it cannot discover every reference or unused name on its own.

**Rename must protect IFC identities.** Renaming the binding `study` to `study_axis` edits its declaration and resolved uses such as `d.study`. It must leave unrelated parameters, comments, quoted strings, map keys and schedule marks unchanged. Renaming `armchair` in [fitout.slopifc](../examples/alder/lib/fitout.slopifc) could create a different IFC product. Refuse ordinary symbol rename on occurrence keys. Preview any future identity migration separately. Reject scope collisions and edits to bundled modules. For public symbols, require a complete index of affected modules, then return versioned workspace edits.

## Formatter and lint

```sh
slopifc-authoring fmt --check examples/alder
slopifc-authoring fmt --write examples/alder/lib/walls.slopifc
slopifc-authoring lint --json examples/alder/house.slopifc
slopifc-authoring reference --json
slopifc-lsp --stdio
```

Make changes explicit through `--write`. Preserve comments, strings and their escapes, numeric spelling, units, map order, grouping parentheses and line endings. The layout follows [the rules above](#how-the-formatter-lays-out-code). Preserve significant newlines in `do` blocks and before bindings. Skip malformed files. Reparse formatted output and compare syntax trees without locations before writing. Replace a file atomically only if its original bytes are still current. The language server returns text edits and never writes files directly.

Give CLI and editor diagnostics the same code, severity, range, message and related spans. Start with unused imports, unused private helpers and unused local bindings. Treat public library exports as a contract. Keep duplicate marks, invalid units, unresolved names and out-of-bounds openings as compiler errors. Suggest a correction for an unknown member only when the match is unambiguous. Never automatically delete an unused geometry result or reorder a schedule.

## Reference and integration

Generate a machine-readable catalogue from the native signature registry and parsed standard modules. Include parameter order, accepted names, field types, units, summaries, examples and native support status. Feed hover, signatures and completion from it. Generate the lookup tables in the [language reference](language-reference.md) between marked boundaries while keeping explanations and worked examples hand-written. Include a CI check for drift. Ship read-only copies of bundled modules matching the binary so definition jumps can open real files, with hover as a fallback.

Keep the VS Code extension small. Register `.slopifc`, basic syntax highlighting and comment handling, then launch the server over stdio. Send protocol messages only to stdout and logs to stderr. Support full-document sync first, document and workspace symbols, diagnostics, completion, signature help, hover, definitions, references, formatting and guarded rename. Other editors can launch the same server. Explicit build actions stay outside ordinary editor requests.

## Delivery and tests

1. **Source ranges and formatting.** Add lossless token and formatter fixtures for comments, CRLF, strings containing `#`, nested blocks, pipes and tuples. Require repeat formatting to produce identical bytes. Compare normalized compile results before and after formatting all supported entries.
2. **Project analysis and lint.** Cover diamond imports, cycles, project escapes, private names, nested lambdas and unsaved edits. Changing the shared datum must refresh both room and wall diagnostics. Changing furniture alone must leave the cached wall analysis reusable.
3. **First editor release.** Replay a stdio session from initialize to shutdown on the Alder and casement examples. Test completion on broken input, cancellation, closing a dirty file and clearing old diagnostics. Exercise hover and definition on library and project symbols. Run without the IFC SDK or Python.
4. **Safe refactoring and reference generation.** Rename a shared datum, recompile, and compare the resulting design, occurrence keys and IFC GlobalIds. Test collisions, read-only modules and incomplete reference sets. Verify that a generated signature matches the constructor accepted by the compiler.

Measure cold project load, warm completion and post-edit diagnostics separately. Proposed targets for Alder Lane are under 50 ms for warm completion and under 250 ms for local diagnostics at the 95th percentile. Establish a baseline before committing to either target. Run full geometry and IFC validation only on explicit build or in integration tests.
