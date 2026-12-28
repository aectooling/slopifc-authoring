import { createVSIX } from "@vscode/vsce";
import { copyFile, readFile } from "node:fs/promises";

const manifest = JSON.parse(await readFile("package.json", "utf8"));
for (const binary of [
  "slopifc-lsp.exe",
  "slopifc-authoring.exe",
  "slopifc_native.dll",
]) {
  await copyFile("../../zig-out/bin/" + binary, "dist/" + binary);
}
const packagePath =
  "dist/" + manifest.name + "-" + manifest.version + "-win32-x64.vsix";
await createVSIX({ packagePath, target: "win32-x64", dependencies: false });
console.log("Created " + packagePath);
