# slopifc authoring 0.6.0 · Windows x64

Extract this folder. In VS Code, use **Extensions: Install from VSIX…** and choose the file under `editors/vscode/dist`. Open this extracted folder as a trusted workspace. Open [Alder Lane](examples/scratch/alder/house.slopifc) and run **slopifc: Open Live IFC Preview**. Try changing the storey height in [datums](examples/scratch/alder/lib/datums.slopifc) while keeping the preview open. Unsaved edits appear after a short pause.

The [slanted section](examples/components/slanted.slopifc) and [quarter bend](examples/components/bend.slopifc) show two reusable construction methods. The [editor guide](docs/editor-tooling.md) explains project selection, inspection and exporting. See [geometry support](docs/language-reference.md#native-member-geometry) for the native subset.

Open [Survey frame](examples/components/survey-frame.slopifc) to try the grid, level and survey controls. Its example coordinates are fictional. Change the bay spacing to 3 m or the head level to 4 m. Changing the bearing alone invalidates the A2 control mark.

Eight checked sample exports under `models` each include IFC, a plan and a manifest. Keep the DLL beside the compiler. The LSP and formatting tools also run independently. No Python, Node or Zig installation is needed to use the packaged tools.

~~~powershell
.\bin\slopifc-authoring.exe check examples/scratch/alder/house.slopifc
.\bin\slopifc-authoring.exe build examples/scratch/alder/house.slopifc --project "Alder Lane, plot 1" -o rebuilt
.\bin\slopifc-authoring.exe build examples/components/slanted.slopifc -o my-braces
.\bin\slopifc.exe lint examples/components lib/std examples/scratch/alder/lib
~~~

Choose a fresh output folder for every export. The CLI accepts an explicit project name and identity. The preview and editor export use the CLI defaults. For the residential kit the identity comes from the plot.

Source and headers are included. With Zig 0.17.1, run `zig build -Dsdk=bin` and `zig build test -Dsdk=bin` here. With Node 22+, run `node tests/lsp.mjs bin/slopifc-lsp.exe`. After building, run `npm ci`, `npm test` and `npm run package` in `editors/vscode` to rebuild the VSIX.
