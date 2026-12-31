// A release check for the playground, including very large repeated assemblies.
// Use one WASM instance, as when working through the catalogue in one tab.
import { strict as assert } from "node:assert";
import { createHash } from "node:crypto";
import { readFile, realpath } from "node:fs/promises";
import { unzipSync } from "fflate";
import { list, open } from "./projects.js";
import { compiler } from "./wasm.js";

const root = await realpath(new URL("../../examples", import.meta.url));
const make = compiler(
  await WebAssembly.compile(
    await readFile(
      new URL("../../zig-out/bin/slopifc-compiler.wasm", import.meta.url),
    ),
  ),
);
const hash = (bytes) => createHash("sha256").update(bytes).digest("hex");
const examples = await list(root);
examples.sort(
  (a, b) =>
    Number(b.entry.endsWith("/freezer.slopifc")) -
    Number(a.entry.endsWith("/freezer.slopifc")),
);
for (const model of examples) {
  const { entry, files: sources } = await open(root, model.entry);
  const { data } = make.download({ entry, sources, format: "bundle" });
  const files = unzipSync(new Uint8Array(data));
  const manifest = JSON.parse(new TextDecoder().decode(files["manifest.json"]));
  assert.equal(hash(files["plan.json"]), manifest.plan_sha256, model.entry);
  assert.equal(hash(files["model.ifc"]), manifest.ifc_sha256, model.entry);
  for (const format of ["ifc", "orders", "schedule", "takeoff"]) {
    const name = format === "ifc" ? "model.ifc" : format + ".csv";
    assert.equal(
      hash(files[name]),
      hash(new Uint8Array(make[format]({ entry, sources }))),
      model.entry + " " + name,
    );
  }
  console.log(model.entry, files["plan.json"].length, data.byteLength);
}
console.log(examples.length, "bundles checked");
