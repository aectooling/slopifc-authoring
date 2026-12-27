// Run after zig build. Each build overlays exactly one line of setting-out.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../", import.meta.url));
const compiler = process.env.SLOPIFC_WORKER ?? join(root, "zig-out/bin/slopifc-authoring" +
  (process.platform === "win32" ? ".exe" : ""));
const entry = join(root, "examples/alder/house.slopifc");
const path = join(root, "examples/alder/lib/datums.slopifc");
const original = readFileSync(path, "utf8");
const edits = {
  pitch: ["25deg", "35deg", "50deg"],
  depth: ["8m", "10m"],
  width: ["10m", "13m"],
  storey_height: ["2.5m", "3.0m", "3.4m"],
  outer: ["250mm", "400mm"],
  risers: ["14", "16"],
  study: ["2.6m", "3.6m"],
  garage_width: ["4m"],
  dormer: ["false"],
  garage: ["false"],
  brick_colour: ["rgb(218, 177, 105)"],
};

mkdirSync(join(root, ".build"), { recursive: true });
const dir = mkdtempSync(join(root, ".build/alder-"));
function build(source) {
  const input = JSON.stringify([{ path, source }]);
  const out = join(dir, "model");
  execFileSync(compiler, ["build-buffers", entry, "-o", out], { input, windowsHide: true });
  const manifest = JSON.parse(readFileSync(join(out, "manifest.json")));
  rmSync(out, { recursive: true });
  return manifest;
}

try {
  const base = build(original);
  const ids = new Map(base.identities.map(p => [p.name, p.GlobalId]));
  for (const [key, values] of Object.entries(edits)) {
    for (const value of values) {
      const source = original.replace(new RegExp("^" + key + " = .*", "m"), key + " = " + value);
      assert.notEqual(source, original, key);
      const model = build(source);
      assert.notEqual(model.ifc_sha256, base.ifc_sha256, key);
      const names = new Set(model.identities.map(p => p.name));
      for (const p of model.identities) assert.equal(p.GlobalId, ids.get(p.name), p.name);
      assert(names.has("floors/first/stair") && names.has("ground/study"));
      for (const name of ["roof/main/south/dormer", "roof/dormer/front/W13/fill"])
        assert.equal(names.has(name), key !== "dormer", name);
      for (const name of ["garage/roof", "garden/drive", "ground/outside/east/D09"])
        assert.equal(names.has(name), key !== "garage", name);
      console.log(key, value, "OK");
    }
  }
} finally {
  rmSync(dir, { recursive: true, force: true });
}
