// Run after zig build. Exercise disk, VS Code buffer and comparison paths.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../", import.meta.url));
const compiler = process.env.SLOPIFC_WORKER ?? join(root, "zig-out/bin/slopifc-authoring" +
  (process.platform === "win32" ? ".exe" : ""));
const source = readFileSync(join(root, "examples/fundamentals/identity.slopifc"), "utf8");
const key = "quay-structure";
const as = (identity) => source.replace(`"${key}"`, identity);
const cli = (args, input) => execFileSync(compiler, args, { input, windowsHide: true, stdio: "pipe" });
mkdirSync(join(root, ".build"), { recursive: true });
const dir = mkdtempSync(join(root, ".build/identity-"));
const entry = join(dir, "main.slopifc"), renamed = join(dir, "issued.slopifc");
const column = (manifest) => manifest.identities.find((p) => p.name === "corner").GlobalId;
function build(label, path, args = [], overlay) {
  const target = join(dir, label);
  const input = overlay && JSON.stringify([{ path, source: overlay }]);
  cli([input ? "build-buffers" : "build", path, ...args, "-o", target], input);
  const manifest = JSON.parse(readFileSync(join(target, "manifest.json")));
  const plan = JSON.parse(readFileSync(join(target, "plan.json")));
  assert.equal(plan.identity, manifest.identity);
  return manifest;
}

try {
  writeFileSync(entry, source);
  writeFileSync(renamed, source);
  const original = build("original", entry);
  const issued = join(dir, "original", "model.ifc");
  for (const [left, right] of [[entry, issued], [issued, entry]]) {
    assert.match(String(cli(["compare", left, right])), /0 added, 0 removed, 0 changed/);
  }
  const other = build("new-title", renamed, ["--project", "Changed title"]);
  assert.equal(original.identity, key);
  assert.equal(other.identity, key);
  assert.deepEqual(other.identities.map((p) => p.GlobalId), original.identities.map((p) => p.GlobalId));
  const input = JSON.stringify([{ path: renamed, source: as('"architect"') }]);
  const bytes = cli(["preview", renamed], input);
  const { products } = JSON.parse(bytes.subarray(4, 4 + bytes.readUInt32LE()));
  const architect = build("buffers", renamed, [], as('"architect"'));
  assert.equal(architect.identity, "architect");
  assert.equal(products.find((p) => p.name === "corner").guid, column(architect));
  assert.notEqual(column(architect), column(original));
  assert.equal(column(build("override", entry, ["--identity", "architect"])), column(architect));

  const compare = (...args) => String(cli(["compare", entry, renamed, ...args]));
  assert.match(compare(), /0 added, 0 removed, 0 changed/);
  writeFileSync(renamed, as('"architect"'));
  assert.match(compare(), /[1-9]\d* added, [1-9]\d* removed/);
  assert.match(compare("--identity", key), /0 added, 0 removed, 0 changed/);
  for (const invalid of ['"   "', "1", JSON.stringify("x".repeat(256))]) {
    writeFileSync(renamed, as(invalid));
    assert.throws(() => cli(["check", renamed]), (e) => /project identity/.test(e.stderr));
  }

  // Adopt the identity from a previous export without replacing any products.
  const plain = source.slice(0, source.indexOf(" |> project("));
  writeFileSync(entry, plain);
  const prior = join(dir, "prior");
  cli(["build", entry, "-o", prior]);
  const manifest = JSON.parse(readFileSync(join(prior, "manifest.json")));
  assert.equal(manifest.identity, "main");
  writeFileSync(renamed, as(JSON.stringify(manifest.identity)));
  assert.equal(column(build("migrated", renamed)), column(manifest));
  for (const other of [renamed, join(prior, "model.ifc")]) {
    for (const [left, right] of [[entry, other], [other, entry]]) {
      assert.match(String(cli(["compare", left, right])), /0 added, 0 removed, 0 changed/);
    }
  }
  writeFileSync(renamed, plain);
  assert.match(compare(), /0 added, 0 removed, 0 changed/);
  writeFileSync(entry, '{identity: part(kind: :column, body: box(1m,1m,3m))}');
  assert.equal(JSON.parse(cli(["compile", entry])).identity, undefined);
} finally {
  rmSync(dir, { recursive: true, force: true });
}
