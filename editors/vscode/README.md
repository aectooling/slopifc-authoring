# slopifc for Visual Studio Code

Open a local `.slopifc` file in a trusted workspace. The extension provides syntax highlighting, line comments, bracket pairs and indentation. It starts the Zig language server over stdio for live editing. The Windows x64 VSIX includes the server and needs no external runtime.

## Live IFC preview

Open a trusted local folder and a .slopifc entry. Choose **slopifc: Open Live IFC Preview** from the Command Palette or use the preview icon in the editor title. Opening a library also works. If two entries import it, choose **slopifc: Select Project Entry**. A selection lasts until the server restarts.

1. Open `examples/scratch/alder/house.slopifc` and start preview. In `lib/datums.slopifc`, change `storey_height` from `2.7m` to `2.9m` without saving.
2. Drag to orbit, right-drag to pan, scroll to zoom and choose **Fit model** to reframe. Click a product to see its IFC class, name, GlobalId and colour. Windows and doors show overall dimensions when supplied.
3. **Go to source** opens a matching occurrence key, schedule row or partition title. **Go to assembly** opens the entry call for generated products without a unique source match.
4. Try `2.9deg` for the storey height. The panel warns you and retains the last valid model. Fix the input to resume. Selection follows a surviving GlobalId. Source jumps pause when the scene is stale.
5. Use **slopifc: Export IFC to New Folder** from the source editor to write `model.ifc`, `plan.json` and `manifest.json` from current buffers. Choose a folder name that does not exist. Preview itself creates no files.

Try `examples/components/slanted.slopifc` and `examples/components/bend.slopifc` for directed profiles. The bundled Windows x64 compiler and SDK run in a local worker process. The webview requires WebGL 2. All scripts and styles ship with the extension.

## Grids, levels and survey coordinates

Open `examples/components/survey-frame.slopifc` and start preview. **Grids** draws named axes, **Levels** shows storey elevations and **Survey** changes the readout from local XYZ to easting, northing and height in metres. Click a surface for its coordinates. The camera and model stay fixed when the readout changes. The example uses fictional survey data.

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
