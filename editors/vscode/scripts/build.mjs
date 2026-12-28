import { build } from "esbuild";
import { cp, readFile, readdir, writeFile } from "node:fs/promises";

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
// Include the license texts of the code in the bundle, not the build tools.
const packages = new Set();
for (const name of Object.keys({
  ...result.metafile.inputs,
  ...viewer.metafile.inputs,
})) {
  const root = name.match(/^.*node_modules\/(?:@[^/]+\/)?[^/]+/);
  if (root) packages.add(root[0]);
}
const notices = [
  "slopifc native SDK",
  await readFile("scripts/slopifc-LICENSE", "utf8"),
  await readFile("scripts/slopifc-THIRD_PARTY_NOTICES.md", "utf8"),
];
for (const root of [...packages].sort()) {
  const license = (await readdir(root)).find((file) =>
    /^licen[cs]e(\..*)?$/i.test(file),
  );
  if (!license && root === "node_modules/@react-three/fiber") {
    // The npm archive omits https://github.com/pmndrs/react-three-fiber/blob/master/LICENSE
    notices.push(
      "@react-three/fiber",
      await readFile("scripts/react-three-fiber.LICENSE.txt", "utf8"),
    );
    continue;
  }
  if (!license) throw new Error("Missing license for " + root);
  notices.push(
    root.split("node_modules/").pop(),
    await readFile(root + "/" + license, "utf8"),
  );
}
await cp("../../lib/std", "dist/std", { recursive: true });
await writeFile("dist/ThirdPartyNotices.txt", notices.join("\n\n"));
