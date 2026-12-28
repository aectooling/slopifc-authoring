# Local slopifc playground

Open [the playground](http://127.0.0.1:42741/) in T3 Code Preview or a browser on the same Windows machine. It uses CodeMirror for source editing, the Zig language server for hover and completion, and the VS Code extension's native worker and Three.js viewer for live IFC geometry. T3 hosts the web app in a browser tab. Its own file editor stays separate.

## Try it

- In Alder Lane, edit `storey_height` in `lib/datums.slopifc`. At 3.1 m the loft reaches 6.2 m. Try `3.1deg` to see a diagnostic. Reset file restores that document.
- Hover over `level` or press Ctrl+Space to ask the local language server for help. Each request opens a short-lived server with the current document overlays.
- Orbit and inspect a product. Follow its source link to the corresponding file or assembly. Try the survey frame, sloped profiles and curved sweep in the example menu.
- Changes stay in the tab while switching examples. Reloading clears them. Export IFC downloads the current model using the same unsaved source. The page cannot write to the project. To save source and use the full LSP features, use VS Code.

## Run from the repository root

Use Node 22+ on Windows x64. Install the local VSIX for 0.6.0 or build the extension in `editors/vscode`. The playground checks the installed 0.6.0 extension first and otherwise uses the development build. Dependencies are local to this directory.

```powershell
npm ci --prefix editors/web
npm test --prefix editors/web
npm start --prefix editors/web
```

After the first setup only the final command is needed. Keep the terminal open while using it. Ctrl+C stops the foreground server. Set `SLOPIFC_PORT` to choose a different port. It listens on IPv4 loopback only. No cloud or external site is needed at runtime. The server takes a temporary copy of the sample sources at startup. Restart it to pick up changes to those files. The Alder Lane grid is generated from the same helper as the standalone demo.

The web editor is limited to these examples. It does not load arbitrary workspace paths, sync VS Code buffers, or install a T3 editor extension.
