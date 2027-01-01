# Local slopifc playground

Edit a `.slopifc` model in the browser and see it change. Everything runs on this machine and works offline.

### Start a portable copy

With a packaged playground, you only need Node.js 22 or later and a browser. Unpack the whole folder. On Windows, double-click **Start playground.cmd**. On any platform, you can run `node server.mjs` in that folder. Open the address it prints. To save to an existing project folder outside the package, run `node server.mjs "C:/work/My Models"` instead. See the included [README.txt](portable.txt).

### Run from source

```powershell
zig build playground -Dsdk=out/zig-sdk
npm ci --prefix editors/vscode
npm ci --prefix editors/web
npm start --prefix editors/web -- C:/work/models
```

The first three commands are needed once. Open the address that the last one prints. The folder is optional. Without one, **Ctrl+S** downloads your source files in a ZIP. The `examples` folder of this repository is always read-only, also when you open it or a folder around it.

### Follow a worked example

Press **Ctrl+K** and search for **Worked examples**. Open a project and use a preset or **Edit brief**. The changes go into the same editable files as the number controls. Press **Ctrl+Z** to undo a change.

| Project | Try this | Check in Drawings & exports |
| --- | --- | --- |
| Reed Bank data centre | Compare Opening day, Both halls and Expansion (80, 160 and 192 cabinets) | Ground plan, building section, chilled water and roof framing. Turning the roof off removes the framing sheet. |
| Alder Lane | Choose Wider house or No garage | Compare the plan extents and section before and after the change. |
| Outpatient entrance | Increase the gap to 750 mm | The reception window moves. The sheet reports the gap between the modelled jambs. |

Open **Drawings & exports** and select a sheet to inspect it. Pick the paper and orientation for the draft set. The web app chooses a plotted scale for each cut and shows it on the sheet. Print at 100%. Download the PDF, the IFC and schedules ZIP, or the editable project source.

Draft sheets intersect the current preview triangles at fixed planes. They show cut outlines and overall extents in mm. Garden or site objects are omitted, and room names are shown where space permits. A cut that misses the geometry is skipped. These are review drafts. They do not include the manually drafted design details or engineering checks in an issued set.

The optional Reed Bank P03 reference is a fixed 160-cabinet study. To include it in a source or portable build, place the four original P03 PDFs and `register.csv` from the study's Drawings folder in `output/pdf/Reed-Bank-P03/` before starting or packaging. Only a complete match to the bundled checksums is served. All three live examples work offline without the reference files.

### Make a portable copy

After the three setup commands above, run this from the repository root. Choose a new destination folder.

```sh
node editors/web/package.mjs out/playground
```

Copy or zip the entire folder for the recipient. It includes both WebAssembly modules, the local server, editor, examples, standard libraries, fonts and licenses. It needs no npm install, Zig, SDK or internet connection. Run `node --test editors/web/package.test.mjs` to package and test a temporary copy outside the checkout.

Rebuild the WebAssembly modules after compiler changes. Packaging uses the binaries already in `zig-out/bin`. Keep `BUILD.txt` with the copy you distribute. Its first line identifies the package by content and the following checksums identify the individual files.

### Hand off a revision

1. Choose **New model** or open a project. New models get an editable project identity. Keep that key through revisions. When starting a different building from a copy, give it a different key. Older files and examples can use the filename for IFC IDs. Before renaming one, preserve its original key as shown in [Identity](../../examples/fundamentals/identity.slopifc).
2. Review **Rooms** for overlaps and save your changes to the project folder. Downloads from examples, new models and unsaved edits have `.draft` in their name. Their package manifest also records `"draft": true`. Each download uses the text in the editor when you requested it.
3. Use **Export IFC** for just the model. For a single package, open the arrow beside it and choose **IFC, plan & schedules**. The ZIP includes the verified IFC4 model, resolved plan, manifest with product IDs and SHA-256 hashes of the model and plan, and the three [CSV reports](../../docs/schedules.md). All six files come from one build.
4. Choose **Project source** separately to back up the editable `.slopifc` files, even while the model has errors. This includes all files loaded in this project, including any you stopped importing. Unzip them together and open their folder with the playground. Standard libraries come with the compiler. Download saved design options separately from **Options**.

For large models, the playground can omit indentation from `plan.json` to fit the browser's memory limit. The plan then has a different byte count and SHA-256 hash from the indented CLI file. Check each file against the manifest in its own package.

Open **Linked windows** and set `door_centre` to `2m`. One window stays above the door and another stays 300 mm beside it. Try `2.5m` to see which two windows are too close and by how much. The last working model stays visible. After a single number changes, **Try … · tested** offers a nearby value if the whole model builds with it. The change is yours to accept. **Go back to it** restores the last working text.

### Recover a draft

If a draft fails to build after a reload, the error offers **Restore from disk**, **Restore example** or **Restore starter** when the restored model builds. This replaces unsaved edits in existing files, including imports. New and missing files keep their text. Press **Ctrl+Z** to undo the whole restore.

If the entry file was deleted, reopen the same address. Even when you edited only an import, the browser keeps a copy of the entry for this case. Saving recreates the file. If an older draft has no entry copy, you can download each unsaved file or put the entry back on disk and reload.

When another tab changes the same draft, a warning stays visible. This tab keeps its own edits across reloads until you close it. **Keep this draft** replaces the shared draft after confirmation. **Open other draft** reloads the page with the shared version. Save any work you want to keep before closing the tab.

### Lock a measured gap

Open [Pick two edges](../../examples/components/pick.slopifc), click the window glass and hover over **1900** between the door and window. Click the number and type **1100**. The calculation updates as you type.

| From the wall start | Distance |
| --- | ---: |
| Door centre | 1.5 m |
| Half the door width | + 0.5 m |
| Measured gap | + 1.1 m |
| Half the window width | + 0.6 m |
| **Window centre** | **3.7 m** |

Press **Enter** to set `window_centre`. Hover over **1100** or focus it with the keyboard to reveal a small open padlock just below the number. Click it to keep that gap when the door moves. The closed padlock stays visible. In **Code** you'll see the new line at the end of the assembly.

```slopifc
  |> constrain(ref("front/entry").end_jamb, ref("front/view").start_jamb, distance: 1100mm)
```

Change `door_centre` to `2m`. In **Numbers**, the window card shows **Base 3.7 m** and **Solved 4.2 m**. Click the solved value to see the calculation in **Code**. The hint beside `window_centre` adds the door centre, half the door width, the gap and half the window width. Click the hint to expand the steps or jump to the rule. The calculation updates from the model and stays out of the saved text.

The pink **1.1** in `4.2 m = 2 + 0.5 + 1.1 + 0.6` is the gap. Click it to select **1100** in the rule. Typing **1250** keeps the unit and moves the window to 4.35 m. If a rule uses a named length, the same click takes you to its declaration. A calculated gap with several inputs has no single number to select.

Click the closed padlock to release the window **where it is**. When needed, the editor writes its current centre back to a plain parameter. It checks the other references before applying the edit. If a shared or calculated number would move something else, the editor explains why it left the lock in place. To remove the rule and let the base positions take effect instead, use **Remove** in **Constraints**. A padlock appears only between supported references on different elements. A window's own width has no padlock.

### Edit a dimension in place

- A locked opening gap with a direct source can be edited as soon as the dimensions appear. On large models you can start using a number while **Finding inputs** is still running. **Check more** looks for additional choices. Click another element and come back to pick up where you left off.
- Start typing on a focused number or click to select it. Try `1250`, `1.25m`, `+100` or `8m/3`. Add `mm` or `m` to make the unit explicit.
- Use **↑** or **↓** for one snap step, or hold **Shift** for ten. The input stays level where you clicked while the model and the other measurements update. Watch for **Preview** beside any centre that follows the change.
- If several numbers could make the change, use the name at the top of the calculation or **Alt+↑** and **Alt+↓** to try another. Your typed value stays in the box.
- If the value exceeds a stated limit, click **Try** or press **Alt+Enter** to preview the suggested measurement. The source stays unchanged until you accept the preview. For a minimum clearance this checks the geometry against the original minimum.
- **Enter** applies one checked edit. **Tab** applies it and moves to the next dimension, even if the input lives in another file. Use **Shift+Tab** to go back. **Esc** restores the original model.
- Undo works from the model. If unlocking changes the rule and the centre in different files, you can undo both changes together from either file. Lock the same gap again before making other edits to reuse its named distance. Saving in between is fine.
- Choose **View** for a top or side view, **Zoom to selection** for a closer look, or **Hide selection** to reach something behind it. **Show hidden** restores the hidden elements. These controls leave the source and IFC export alone.

### Try the building examples

- [Garden office](../../examples/models/garden_office.slopifc) opens with the **1100 mm** gap already locked. Move the door to **2 m**, then try widening it to **1.2 m**. The canopy and step stay centred over the entrance and the window moves another 100 mm to keep the gap.
- In [Corner bakery](../../examples/models/bakery.slopifc), select either shop window and edit either **600** dimension to **750**. Both gaps use `pier`. The display window moves 150 mm and the counter window moves 300 mm. Both calculations preview the change before you press **Enter**. The upstairs windows stay put.
- In [Garden reading room](../../examples/models/reading_room.slopifc), the entrance is measured back from the right corner. Change `frontage` from **8 m** to **9 m**. The door and window both move a metre, keeping 750 mm to the corner and 900 mm between openings. Click the pink **0.75** to change the corner distance without losing the minus sign.
- In [Mirrored terraces](../../examples/components/terrace.slopifc), change a **600** gap to **835**. Each pair of windows moves away from its doors in opposite directions. Expand a solved centre in **Code** to see which houses share that position.
- In [Outpatient entrance](../../examples/outpatient/entrance.slopifc), select the glass beside the green cross. Changing **600** to **750** updates `entrance_gap` in [dimensions.slopifc](../../examples/outpatient/dimensions.slopifc). The window centre moves to **6.9 m**. Release the padlock to keep it there. Relock immediately to reuse the named gap, or undo the release to restore both files.
- To test the clinic canopy, choose **View → Top**, select the glass above the entrance and choose **View → Hide selection**. Select a timber batten and change **209** to **234**. The deeper canopy would add an eighth batten and reduce the spacing to **200.571 mm**. Try **210** in the same field. The seven battens stay evenly spaced and the depth becomes **1.305 m**.
- In [Portal frame hall](../../examples/models/market_hall.slopifc), select a column on the third bay and change **7500** to **8000**. The entrance widens and the later frames follow the grid.
- In [Galley kitchen](../../examples/models/galley.slopifc), choose **View → Top** and select a worktop. Try changing the **1260** aisle to **1350**. Widen the room or switch to the depth of the units. Try **1000** to see the minimum clearance and its source.
- In [Plant room](../../examples/plant/plant_void.slopifc), select the slab above the services and choose **View → Hide selection**. Select the horizontal supply duct near its end. Change the **160** clearance to **120**. The duct rises 40 mm and gains that much room above the ceiling.

### Pick a pair of edges

1. Open [Pick two edges](../../examples/components/pick.slopifc) and choose **Constraints** → **Set distance**.
2. Hover near the middle of the door's right edge. Click **End jamb**, then click **Start jamb** on the window's left edge. The labels A and B show the selections. You can also choose the elements and features from the lists.
3. Enter **300** in millimetres and choose **Add constraint**. The window moves next to the door. Change `door_centre` to see it follow.
4. To drive the door from the window, switch the relationship to **Pin in place**. Click **Pick first**, select the window's start jamb and press **Pin in place**. Pinning holds its authored position, so the window returns to its original position and the door moves to keep the gap. Select **Unpin** to release it.

The app tests each change against the model before writing it to the entry file. Click a rule to open it in Code. **Remove** and **Unpin** work on simple rules even when Format wraps them across lines. Edit calculations, commented rules and ambiguous references directly in Code.

Press **Esc** while picking to stop and return to **Pick first** or **Pick second**. Press it again to close **Constraints**. In **Options**, **Esc** closes that panel. Closing either panel with **Esc** returns focus to its button. When the model sits above the editor, scroll inside **Constraints** to reach the rest of the form.

Try [Jambs on a rotated wall](../../examples/components/jambs.slopifc) to switch which jamb stays fixed. [Wall returns](../../examples/components/returns.slopifc) uses perpendicular and parallel axes, coincident endpoints and equal openings. [Element constraints](../../docs/language-reference.md#element-constraints) explains the available features, directions, pins and movement limits.

Choose **Options** beside **Export IFC**. Save the current numbers and switches by name, select a baseline and compare against the current edits. **Try option** switches the draft and keeps the previous values available. Try **Wider house** and **No garage** on Alder Lane. [Design options](../../docs/options.md) explains the report and the portable JSON files.

- **Navigation** on the left lists New model, the models in your folder, the examples by what they are, the standard library and, at its foot, the files of the open model. A dot marks unsaved text. The button beside the title or Ctrl+B hides it, and it stays as you left it. On a narrow page it opens over the text.
- **Search** with Ctrl+K, also while the navigation is hidden. It looks in titles, descriptions, groups and file names. Enter in the search box opens the best match and focuses the first card in **Numbers** or the text in **Code**. The arrow keys go through the list, and right and left open and close a group. After Enter in the pinned list the keyboard stays there, so you can go from one model to the next. Esc leads back to the editor.
- **Disciplines**, at the top right of the list, narrows the examples to architecture, structure, services, civil, landscape or interior.
- **Fundamentals** are the language in small steps, one idea in each. Go through them from top to bottom.
- **Rooms** shows drawn room areas. Click a label or a room in the overlap list to follow it to the source. Room-only models open in this view.
- The arrow beside **Export IFC** downloads a product schedule, door and window order or quantity takeoff as CSV using the current edits. Try the [order example](../../examples/components/orders.slopifc) and [report guide](../../docs/schedules.md).
- Each model and file has its own address, so the browser's Back leads to where you were. A model opens at its entry, or if that has no line such as `width = 11m`, at the file with the most of them. The playground opens with the model you had last.
- **Numbers in the text** are underlined. Drag one left or right to change it, with Shift for ten times as fast, or double-click to type. Alt+Up and Alt+Down do the same at the cursor. The model follows when you let go or hold still.
- **Numbers view** shows the lines at the left margin that are only a number, such as `width = 11m`, each on a card to type in, and `true` and `false` as switches. Drag a card left or right, or click it and type. Try `12`, `11500mm`, `+100mm`, `*0.9` or `8/3`. On a metre card below 50 m, a whole number with three or more digits uses millimetres. On a 1.5 m door card, `+100` therefore adds 100 mm. Use explicit units when in doubt. Compatible units convert automatically, so `500MPa` on a GPa card gives `0.5`. You can enter `6m * 3m` on an area card or `18m2 * 300mm` on a volume card. Enter or Tab applies it. The up and down keys move the last decimal that is written, so `2.70` goes by centimetres, and Shift makes ten steps. The numbers you had before stand at the top right of the card, one click away. A card changes the number in the text, so undo, save and errors work as in **Code**. A comment after the number is shown beside its name.
- **Snap**, at the foot of the text, is how far a dragged number goes at a time: 5 mm, 0.05 m and 1 degree unless you change it. It holds for the cards, the text and the model, and for every project. A number lands on multiples of it, so 312 mm goes to 315 mm. A number without one of these units goes by its last decimal. Esc during a drag puts the number back.
- **Limits** stand at the right of the number and can be typed too. The line at the foot of the card shows where the number is between them, and stays grey without limits. _+min_ and _+max_ appear on a card without limits while the mouse is on it, to add them. In the text they are written after the number: `storeys = 20 in 4 .. 40`. If a number falls outside the limits, press Tab through both limits to reach _Allow it_. Choosing it moves the limit to include the number. Empty one to remove both.
- **Code** is checked as you type, by the same language server as in VS Code. It completes names and units, explains the name under the mouse and shows the arguments of a call below the text. A wavy line marks what is wrong. A name that nothing uses is faded. The [colours](../../docs/editor-tooling.md#what-the-colours-mean) of names say what they are: a level, a material, a shape. The text is always on a dark ground, whatever the system prefers, and the model on a light one. Drag the line between them to give either more room.
- **Names**: F12 or Ctrl+click leads to where one is made, also in a library. There, or with Shift+F12, you get a list of the places that use it. F2 renames it in every file of the project. If another project in your folder uses it too, you are told first.
- **Format** with Shift+Alt+F. Saving formats the files you edited, in a step of its own that Ctrl+Z takes back. It gives every line [the same layout](../../docs/editor-tooling.md#how-the-formatter-lays-out-code), changes only spaces and line breaks, and leaves text that does not parse as it is. Ctrl+/ makes a line a comment.
- **Errors** appear under the line you edited, with links to your line that failed and to the library line behind it. The last model that worked stays in grey, and _Go back to it_ undoes the edit.
- **Levels** cut the model at that height. In **Code**, click an object to go to its line. For one made by a library that is your call, and the library line is a link beside _Fit_. The object that the cursor's line makes is highlighted.
- **Dimensions** appear around the object you click, in millimetres: along the whole wall over each door and window, up from the floor over sill and head, and from centre to centre for columns and beams. Click a length and type another, such as `4200`, `4.2`, or `+100`, then Enter. The number in the text that sets it changes by as much as it takes, also when the text measures from somewhere else. Or drag the object. A paler length follows from other numbers. A click also shows a small **grip** at each end of the length. Drag it to measure from another edge, centre or grid line, or click one for the centre. A length under the mouse marks its number on the card or in the text and shows what else changes with it, and a card or number you use marks its lengths. Tab goes through them, Esc deselects. [How it works](../../docs/editor-tooling.md#dimensions-on-the-model).
- **Stages**, shown when a model has them, opens a slider over what stands after each construction stage, from before the works to the end. An opening in a wall shows from the start, since each product has one shape.
- **Flow** appears when you click something that is connected with `feed`. It darkens everything that feeds it and everything it feeds, with arrows for the direction, and names its neighbours.
- **Libraries** such as `std:roofs` can be read. Ctrl+click their name in an import line, or pick one in the navigation. _Save copy_ puts the library in your project, where you can change it.
- **Ctrl+S** or **Cmd+S** saves to your folder. In **Numbers**, it applies the number or limit you are typing first. Invalid edits block both saving and exporting until you correct the value or press Esc. Examples are read-only, so saving one makes a copy. Files keep their line endings. Save checks the entry and its imports before writing anything. If a shared file changed elsewhere, choose **Use the one on disk**, review the model and save again. **Overwrite it** is available only for a file you edited.
- The browser keeps unsaved text. After a reload, **Ctrl+Z** and **Options → On disk** use the latest disk version. Saving a conflicting draft still asks which version to keep. A deleted file with a draft is listed as _not on disk_, and saving makes it again.
- **Export IFC** and the CSV reports include unsaved edits. If a folder file changed, reload to review it or use **Save** to resolve conflicting edits, then export again. Restore a missing import or correct its path first.

## Add an example

Write it in [examples](../../examples) and give it a line in [library.json](../../examples/library.json), which holds the order of the navigation: sections, their groups, and for each example its disciplines. The tests fail for an example that has no line. For one in `fundamentals` or `models`, add an edit to a table in [tests/models](../../tests/models) as well.

A project is any `.slopifc` file that ends in an expression, such as `assemble(...)`. Its title and description are the first comment of the file: `# Garden frame. Two posts and a beam.`

The server listens on 127.0.0.1 only, answers only its own page, and reads and writes `.slopifc` files only inside the opened folder. Set `SLOPIFC_PORT` for a port other than 42741. It uses the compiler in `zig-out/bin`. The language server runs in the page itself, as `slopifc-lsp.wasm` from the same folder. See [the editor guide](../../docs/editor-tooling.md#the-language-server-in-the-browser). The viewer is the one of the VS Code extension. Host Grotesk and Fragment Mono are included under the [SIL Open Font License](fonts/).

Run the tests with `npm test --prefix editors/web`. Run `node editors/web/bundles.mjs` to check the IFC, schedules and manifest hashes for every example. To fit large assemblies in browser memory, the playground writes compact JSON above 16 MiB. Whitespace and the corresponding hash can differ from a native build.

To check the split panes and keyboard controls in headless Chromium, run these commands from `editors/web` after the setup above.

```powershell
npm install --no-save playwright
npx playwright install chromium
node --test layout.browser.mjs
```
