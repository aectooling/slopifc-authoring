# Headless Alder Lane demo

## Grids and levels

The separate 0.6.0 demo uses the native preview worker, the extension's scene decoder and a standalone Three.js viewer. With the 0.6.0 extension built and the demo dependencies below available, run `node editors/vscode/demo/alder.cjs --film` from the repository root. It generates a copy of the house with nine reference axes, an offline HTML viewer, screenshots and a 20-second video in `out/alder-datums`. Save edits outside that generated directory. Omit `--film` to skip FFmpeg. Use `--verify` alone to compare the generated entry and HTML with the existing files and test the viewer without rewriting them.

The generator compares product IDs, geometry buffers and levels with the original house. The plan views cut at 1.2 m above each occupied floor. The viewer hides landscaping, paving and boundary fencing. To export the complete IFC with the grid and four storeys, run the following command with a fresh destination.

```powershell
./editors/vscode/dist/slopifc-authoring.exe build out/alder-datums/project/house.slopifc --project "Alder Lane, plot 1" -o out/alder-datums/export
```

## Original live editing demo

These Windows x64 scripts produce two silent videos and an offline WebGL 2 replay. The demo runs in an isolated headless Chromium process. It starts no HTTP server and uses no browser profile from the desktop.

## Reproduce

Build the local 0.5.0 VSIX as described in the [extension instructions](../README.md). This supplies the matching native worker, SDK DLL, viewer bundle and notices in the extension's dist directory. Use Node 22+, PowerShell 7, FFmpeg with libx264 on PATH, and the Chromium headless shell and FFmpeg builds that match the pinned Playwright Core. The demo dependencies are separate from the extension. From the repository root run these commands.

```powershell
npm ci --prefix editors/vscode/demo
npm run build --prefix editors/vscode/demo
npm test --prefix editors/vscode/demo
npm run samples --prefix editors/vscode/demo
npm run film --prefix editors/vscode/demo
npm run record --prefix editors/vscode/demo
./editors/vscode/demo/package.ps1
```

If the Playwright browser binaries are missing, the local CLI can install them with `node editors/vscode/demo/node_modules/playwright-core/cli.js install --only-shell chromium`. An existing compatible executable may be selected with the CHROMIUM environment variable. The real-time recorder also uses Playwright's FFmpeg binary.

## Outputs and checks

All outputs are local under `out/demo-050`. The package step includes only the deliverables listed in the script. It extracts the ZIP to a fresh directory, decodes both videos and checks that all three IFC exports rebuild byte-for-byte from the included source with the same compiler.

- **slopifc-live.mp4** records the extension's refresh scheduler, native worker and webview bundle running in a small editor harness. Playwright types into editable fields. Each input schedules a new worker revision. The viewer reports the time from the final keystroke to its render callback or diagnostic. This includes the 200 ms debounce, local transport and headless rendering. The recorded timings in **live-run.json** are specific to one run. The script checks the bounds, camera, product IDs and unmodified on-disk files.
- **slopifc-demo.mp4** captures a 39-second scripted tour at 1080 × 1920 and 24 fps. The edit timing is choreographed. The compiler supplies five actual scenes and a dimension error. The camera hook and layout changes exist only in the demo bundle. The tour picks W01 through the viewer and checks that the source action resolves to line 30.
- **slopifc-replay.html** embeds those same scenes with local controls and source excerpts. It works offline without the compiler. The automated checks cover scaled mobile and desktop layouts, a one-metre change to the building height, identical canvas pixels on error, recovery, real pointer picking, source lookup, orbit and playback.
- The source and IFC copies use a sand finish with updated material labels, a 3.2 m storey height and a teal finish on the bend for contrast. The original example files remain unchanged. The native bend export contains an IfcRevolvedAreaSolid. The SDK tessellates it for display.

Both captures use custom layouts. For a test of the actual VS Code host, use the separate [extension integration test](../integration/preview.cjs).

## Four-example tour

After the same setup, run these from the repository root. This tour writes to a separate `out/demo-examples` directory.

```powershell
node editors/vscode/demo/build.cjs --examples
node editors/vscode/demo/render.cjs --examples
node editors/vscode/demo/render.cjs --examples --film
./editors/vscode/demo/package-examples.ps1
```

The build reads Ground and Eaves from the studio’s IFC storeys, checks the width of W02 and projects the six post locations from the decoded scene. The labels and dashed lines are demo overlays. The steel frame uses named coordinate maps for placement. The packaging script checks that all seven IFC snapshots rebuild byte-for-byte. The optional [survey sketch](coordinates.html) illustrates a proposed mapping with fictional coordinates and does not affect any export.
