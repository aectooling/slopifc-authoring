import { readFile, readdir } from "node:fs/promises";
import { join } from "node:path";

// Include the license texts of the code in the bundles, not the build tools.
export async function notices(workingDir, ...bundles) {
  const packages = new Set();
  for (const { metafile } of bundles)
    for (const name of Object.keys(metafile.inputs)) {
      const root = name.match(/^.*node_modules\/(?:@[^/]+\/)?[^/]+/);
      if (root) packages.add(root[0]);
    }
  const local = (name) => readFile(new URL(name, import.meta.url), "utf8");
  const texts = [
    "slopifc native SDK",
    await local("slopifc-LICENSE"),
    await local("slopifc-THIRD_PARTY_NOTICES.md"),
  ];
  for (const root of [...packages].sort()) {
    const name = root.split("node_modules/").pop();
    const folder = join(workingDir, root);
    const license = (await readdir(folder)).find((file) =>
      /^licen[cs]e(\..*)?$/i.test(file),
    );
    if (license)
      texts.push(name, await readFile(join(folder, license), "utf8"));
    else if (name === "@react-three/fiber")
      // The npm archive omits https://github.com/pmndrs/react-three-fiber/blob/master/LICENSE
      texts.push(name, await local("react-three-fiber.LICENSE.txt"));
    else throw new Error("Missing license for " + root);
  }
  return texts.join("\n\n");
}
