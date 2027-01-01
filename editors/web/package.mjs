import { buildSync } from "esbuild";
import { createHash } from "node:crypto";
import {
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  writeFileSync,
} from "node:fs";
import { basename, dirname, join, resolve } from "node:path";
import { notices } from "../vscode/scripts/notices.mjs";
import { buildClient } from "./build.mjs";
import { issuedFiles } from "./issued.mjs";

if (process.argv.length !== 3 || !process.argv[2])
  throw new Error("Usage: node editors/web/package.mjs NEW_FOLDER");
const destination = resolve(process.argv[2]);
if (existsSync(destination))
  throw new Error("Choose a new folder. Already exists: " + destination);
const web = import.meta.dirname;
const root = resolve(web, "../..");
const files = issuedFiles(root);
const include = (name, path) => files.set(name, readFileSync(path));

for (const name of ["slopifc-compiler.wasm", "slopifc-lsp.wasm"])
  include("wasm/" + name, join(root, "zig-out/bin", name));
include("LICENSE", join(root, "LICENSE"));
include("examples/library.json", join(root, "examples/library.json"));
function sources(dir) {
  for (const file of readdirSync(join(root, dir), { withFileTypes: true })) {
    if (file.name.startsWith(".") || file.name === "node_modules") continue;
    const name = join(dir, file.name);
    if (file.isDirectory()) sources(name);
    else if (file.isFile() && /\.(slopifc|option\.json)$/.test(name))
      include(name, join(root, name));
  }
}
sources("examples");
sources("lib/std");
for (const name of ["index.html", "style.css"]) include(name, join(web, name));
for (const name of readdirSync(join(web, "fonts")))
  if (name.endsWith(".woff2") || name.endsWith("-OFL.txt"))
    include("fonts/" + name, join(web, "fonts", name));

const client = buildClient(true);
const server = buildSync({
  absWorkingDir: web,
  entryPoints: ["server.mjs"],
  bundle: true,
  platform: "node",
  target: "node22",
  format: "esm",
  define: { "import.meta.portable": "true" },
  minifySyntax: true,
  write: false,
  metafile: true,
});
for (const { path, contents } of client.outputFiles)
  files.set(basename(path), contents);
files.set("server.mjs", server.outputFiles[0].contents);
files.set("ThirdPartyNotices.txt", await notices(web, client, server));
include("README.txt", join(web, "portable.txt"));
files.set(
  "Start playground.cmd",
  readFileSync(join(web, "start.cmd"), "utf8").replace(/\r?\n/g, "\r\n"),
);

// Identify the files actually sent, including the two locally built modules.
// Packaging also works from a source archive without a Git checkout.
const sha256 = (bytes) => createHash("sha256").update(bytes).digest("hex");
const checksums = [...files]
  .map(([name, bytes]) => sha256(bytes) + "  " + name.replaceAll("\\", "/") + "\n")
  .sort()
  .join("");
const build = "Playground build " + sha256(checksums).slice(0, 16);
files.set("BUILD.txt", build + "\n\nSHA-256\n" + checksums);

// Collect everything first. Never merge with or replace an existing folder.
mkdirSync(dirname(destination), { recursive: true });
mkdirSync(destination);
for (const [name, contents] of files) {
  const path = join(destination, name);
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, contents, { flag: "wx" });
}
console.log(
  build + " ready in " + destination + ". See README.txt to start.",
);
