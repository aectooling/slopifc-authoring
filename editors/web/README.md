# Local slopifc playground

Edit a `.slopifc` model in the browser and see it change. Everything runs on this machine and works offline.

```powershell
zig build playground -Dsdk=out/zig-sdk
npm ci --prefix editors/vscode
npm ci --prefix editors/web
npm start --prefix editors/web -- C:/work/models
```

The first three commands are needed once. Open the address that the last one prints. The folder is optional. Without one you can edit examples and save options in this browser. The `examples` folder of this repository is always read-only, also when you open it or a folder around it.

Choose **Options** beside **Export IFC**. Save the current numbers and switches by name, select a baseline and compare against the current edits. **Try option** switches the draft and keeps the previous values available. Try **Wider house** and **No garage** on Alder Lane. [Design options](../../docs/options.md) explains the report and the portable JSON files.

- **Navigation** on the left lists New model, the models in your folder, the examples by what they are, the standard library and, at its foot, the files of the open model. A dot marks unsaved text. The button beside the title or Ctrl+B hides it, and it stays as you left it. On a narrow page it opens over the text.
- **Search** with Ctrl+K, also while the navigation is hidden. It looks in titles, descriptions, groups and file names. Enter opens the best match. The arrow keys go through the list, and right and left open and close a group. After Enter in the list the keyboard stays there, so you can go from one model to the next. Esc leads back to the text.
- **Disciplines**, at the top right of the list, narrows the examples to architecture, structure, services, civil, landscape or interior.
- **Fundamentals** are the language in small steps, one idea in each. Go through them from top to bottom.
- **Rooms** shows drawn room areas. Click a label or a room in the overlap list to follow it to the source. Room-only models open in this view.
- The arrow beside **Export IFC** downloads a product schedule, door and window order or quantity takeoff as CSV using the current edits. Try the [order example](../../examples/components/orders.slopifc) and [report guide](../../docs/schedules.md).
- Each model and file has its own address, so the browser's Back leads to where you were. A model opens at its entry, or if that has no line such as `width = 11m`, at the file with the most of them. The playground opens with the model you had last.
- **Numbers in the text** are underlined. Drag one left or right to change it, with Shift for ten times as fast, or double-click to type. Alt+Up and Alt+Down do the same at the cursor. The model follows when you let go or hold still.
- **Numbers view** shows the lines at the left margin that are only a number, such as `width = 11m`, each on a card to type in, and `true` and `false` as switches. Drag a card left or right, or click it and type. Type `12`, millimetres such as `11500`, another unit such as `11500mm`, or a sum: `+100mm`, `*0.9` or `8/3`. A sum keeps up to three decimal places for lengths, six for areas and nine for volumes. You can enter `6m * 3m` on an area card or `18m2 * 300mm` on a volume card. Enter or Tab applies it. The up and down keys move the last decimal that is written, so `2.70` goes by centimetres, and Shift makes ten steps. The numbers you had before stand at the top right of the card, one click away. A card changes the number in the text, so undo, save and errors work as in **Code**. A comment after the number is shown beside its name.
- **Snap**, at the foot of the text, is how far a dragged number goes at a time: 5 mm, 0.05 m and 1 degree unless you change it. It holds for the cards, the text and the model, and for every project. A number lands on multiples of it, so 312 mm goes to 315 mm. A number without one of these units goes by its last decimal. Esc during a drag puts the number back.
- **Limits** stand at the right of the number and can be typed too. The line at the foot of the card shows where the number is between them, and stays grey without limits. _+min_ and _+max_ appear on a card without limits while the mouse is on it, to add them. In the text they are written after the number: `storeys = 20 in 4 .. 40`. A number outside them is not taken, unless you choose _Allow it_, which moves the limit. Empty one to remove both.
- **Code** is checked as you type, by the same language server as in VS Code. It completes names and units, explains the name under the mouse and shows the arguments of a call below the text. A wavy line marks what is wrong. A name that nothing uses is faded. The [colours](../../docs/editor-tooling.md#what-the-colours-mean) of names say what they are: a level, a material, a shape. The text is always on a dark ground, whatever the system prefers, and the model on a light one. Drag the line between them to give either more room.
- **Names**: F12 or Ctrl+click leads to where one is made, also in a library. There, or with Shift+F12, you get a list of the places that use it. F2 renames it in every file of the project. If another project in your folder uses it too, you are told first.
- **Format** with Shift+Alt+F. Saving formats the files you edited, in a step of its own that Ctrl+Z takes back. It gives every line [the same layout](../../docs/editor-tooling.md#how-the-formatter-lays-out-code), changes only spaces and line breaks, and leaves text that does not parse as it is. Ctrl+/ makes a line a comment.
- **Errors** appear under the line you edited, with links to your line that failed and to the library line behind it. The last model that worked stays in grey, and _Go back to it_ undoes the edit.
- **Levels** cut the model at that height. In **Code**, click an object to go to its line. For one made by a library that is your call, and the library line is a link beside _Fit_. The object that the cursor's line makes is highlighted.
- **Dimensions** appear around the object you click, in millimetres: along the whole wall over each door and window, up from the floor over sill and head, and from centre to centre for columns and beams. Click a length and type another, such as `4200`, `4.2`, or `+100`, then Enter. The number in the text that sets it changes by as much as it takes, also when the text measures from somewhere else. Or drag the object. A paler length follows from other numbers. A click also shows a small **grip** at each end of the length. Drag it to measure from another edge, centre or grid line, or click one for the centre. A length under the mouse marks its number on the card or in the text and shows what else changes with it, and a card or number you use marks its lengths. Tab goes through them, Esc deselects. [How it works](../../docs/editor-tooling.md#dimensions-on-the-model).
- **Stages**, shown when a model has them, opens a slider over what stands after each construction stage, from before the works to the end. An opening in a wall shows from the start, since each product has one shape.
- **Flow** appears when you click something that is connected with `feed`. It darkens everything that feeds it and everything it feeds, with arrows for the direction, and names its neighbours.
- **Libraries** such as `std:roofs` can be read. Ctrl+click their name in an import line, or pick one in the navigation. _Save copy_ puts the library in your project, where you can change it.
- **Ctrl+S** saves to your folder. Examples are read-only, so saving one makes a copy. A file that changed on disk since you opened it is not overwritten unless you say so. Files keep their line endings. If one file of a project cannot be saved, none is.
- Unsaved text is kept in the browser. Ctrl+Z leads back to the text on disk, also after a reload. A file that was deleted meanwhile is listed as _not on disk_, and saving makes it again.

## Add an example

Write it in [examples](../../examples) and give it a line in [library.json](../../examples/library.json), which holds the order of the navigation: sections, their groups, and for each example its disciplines. The tests fail for an example that has no line. For one in `fundamentals` or `models`, add an edit to a table in [tests/models](../../tests/models) as well.

A project is any `.slopifc` file that ends in an expression, such as `assemble(...)`. Its title and description are the first comment of the file: `# Garden frame. Two posts and a beam.`

The server listens on 127.0.0.1 only, answers only its own page, and reads and writes `.slopifc` files only inside the opened folder. Set `SLOPIFC_PORT` for a port other than 42741. It uses the compiler in `zig-out/bin`. The language server runs in the page itself, as `slopifc-lsp.wasm` from the same folder. See [the editor guide](../../docs/editor-tooling.md#the-language-server-in-the-browser). The viewer is the one of the VS Code extension. Host Grotesk and Fragment Mono are included under the [SIL Open Font License](fonts/).

Run the tests with `npm test --prefix editors/web`.
