import { build } from "esbuild";
import { cp, writeFile } from "node:fs/promises";
import { notices } from "./notices.mjs";

const result = await build({
  entryPoints: ["src/extension.js"],
  outfile: "dist/extension.js",
  bundle: true,
  minify: true,
  platform: "node",
  target: "node20",
  external: ["vscode"],
  metafile: true,
});

const viewer = await build({
  entryPoints: ["src/viewer.tsx"],
  outfile: "dist/viewer.js",
  bundle: true,
  minify: true,
  platform: "browser",
  target: "chrome120",
  metafile: true,
  jsx: "automatic",
  define: { "process.env.NODE_ENV": '"production"' },
});
await cp("../../lib/std", "dist/std", { recursive: true });
await writeFile(
  "dist/ThirdPartyNotices.txt",
  await notices(process.cwd(), result, viewer),
);
