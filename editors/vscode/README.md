# slopifc for Visual Studio Code

Open a local `.slopifc` file in a trusted workspace. The extension provides syntax highlighting, line comments, bracket pairs and indentation. It starts the Zig language server over stdio for live editing. The Windows x64 VSIX includes the server and needs no external runtime.

## Live IFC preview

Open a trusted local folder and a .slopifc entry. Choose **slopifc: Open Live IFC Preview** from the Command Palette or use the preview icon in the editor title. Opening a library also works. If two entries import it, choose **slopifc: Select Project Entry**. A selection lasts until the server restarts.

1. Open `examples/alder/house.slopifc` and start preview. In `lib/datums.slopifc`, change `storey_height` from `2.7m` to `2.9m` without saving.
2. Drag to orbit, right-drag to pan, scroll to zoom and choose **Fit** to reframe. Click an object to see its name and IFC class. The rest fades. Windows and doors show overall dimensions when supplied.
3. Clicking a product with a source in the project jumps to the constructor that made it. A shared constructor can make several products. An object made by a library, such as a roof of `std:roofs`, leads to your call. The library line is a second link beside **Fit**. With the cursor on a line, the objects it makes are highlighted.
4. Click a level to cut the model there. **Whole model** restores it.
5. Where a model states its construction [stages](../../docs/language-reference.md#what-is-built-when), **Stages** opens a slider that shows what stands after each one, from before the works to the end. Openings in a wall show from the start, since each product has one shape.
6. **Flow** appears when you click something that is connected with `feed`. It darkens everything that feeds it and everything it feeds, with arrows for the direction, and names its neighbours.
7. Try `2.9deg` for the storey height. The panel shows the error and keeps the last valid model in grey. Fix the input to resume. Selection follows a surviving GlobalId. Source jumps pause when the scene is stale.
8. Select **Rooms** for labelled spaces and plan areas. Open the overlap count and choose a room to locate its source. A model with only rooms opens in this view.
9. Use **slopifc: Export IFC to New Folder** to write `model.ifc`, `plan.json`, `manifest.json`, `schedule.csv`, `orders.csv` and `takeoff.csv` from current buffers. Choose a folder name that does not exist. Preview itself creates no files. If the export succeeds with warnings, choose **Show Warnings** to review project identity or room overlap details in **Output → slopifc Export**. For the full overlap list, open **Rooms** in the preview.
10. Run **slopifc: Compare Design Option with Current Edits** and select [No garage](../../examples/alder/compact.option.json) for Alder Lane. The preview highlights current products and lists [differences in schedules, quantities and orders](../../docs/options.md). Run **slopifc: Open Live IFC Preview** again to end the comparison.

Try `examples/components/brace.slopifc` and `examples/components/bend.slopifc` for directed profiles. The bundled Windows x64 compiler and SDK run in a local worker process. The webview requires WebGL 2. All scripts and styles ship with the extension.

## Libraries

Ctrl+click an import such as `"std:roofs"` to read that library. It is read-only. Use **File: Save As** to put a copy in your project, and import that copy instead to change it.

## Grids, levels and survey coordinates

Open `examples/components/survey.slopifc` and start preview. **Grid** draws the named axes. **Survey** shows levels as survey heights and gives the easting, northing and height in metres of the point you click. The camera and model stay fixed when the readout changes. The example uses fictional survey data.

## Formatting

Use **Format Document** for the current file. For automatic formatting, add this to your user settings.

```json
"[slopifc]": {
  "editor.defaultFormatter": "aectooling.slopifc",
  "editor.formatOnSave": true
}
```

### Choose a different server

Set **slopifc: Server Path** in user settings to an absolute path on the extension host, for example `C:\\tools\\slopifc-lsp.exe` in a JSON string. Choose only a binary you trust. The client runs it directly with no arguments. Clear the setting to use the bundled executable. The language server restarts when the setting changes. Run **slopifc: Restart Language Server** to restart it manually. Check **Output → slopifc** if startup fails.

### Build locally on Windows x64

Run `zig build` from the repository root with Zig 0.17.1 and the native SDK in `out/zig-sdk`. Then, with Node.js 22+ and npm, run the following in `editors/vscode`.

```sh
npm ci
npm test
npm run package
```

In Visual Studio Code choose **Extensions: Install from VSIX…** and select `dist/slopifc-0.6.0-win32-x64.vsix`. Packaging is local. Packaging copies the compiler, matching DLL and language server from `zig-out/bin` into `dist`.
