// Run after zig build. Exercise disk, VS Code buffer and comparison paths.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../", import.meta.url));
const compiler = process.env.SLOPIFC_WORKER ?? join(root, "zig-out/bin/slopifc-authoring" +
  (process.platform === "win32" ? ".exe" : ""));
const source = readFileSync(join(root, "examples/fundamentals/identity.slopifc"), "utf8");
const key = "quay-structure";
const as = (identity) => source.replace(`"${key}"`, identity);
function cli(args, { input, warning, failure } = {}) {
  const run = spawnSync(compiler, args, { input, windowsHide: true });
  if (run.error) throw run.error;
  const err = String(run.stderr);
  assert.equal(run.status, failure ? 1 : 0, err);
  if (failure || warning) assert.match(err, failure ?? warning);
  else assert.equal(err, "");
  if (args[0] !== "preview") assert.doesNotMatch(String(run.stdout), /warning:/);
  return run.stdout;
}
const disjoint = /warning: no shared product GlobalIds.*manifest\.json.*rebuild.*--identity/;
mkdirSync(join(root, ".build"), { recursive: true });
const dir = mkdtempSync(join(root, ".build/identity-"));
const entry = join(dir, "main.slopifc"), renamed = join(dir, "issued.slopifc");
const column = (manifest) => manifest.identities.find((p) => p.name === "corner").GlobalId;
function build(label, path, args = [], overlay) {
  const target = join(dir, label);
  const input = overlay && JSON.stringify([{ path, source: overlay }]);
  cli([input ? "build-buffers" : "build", path, ...args, "-o", target], { input });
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
  const bytes = cli(["preview", renamed], { input });
  const { products } = JSON.parse(bytes.subarray(4, 4 + bytes.readUInt32LE()));
  const architect = build("buffers", renamed, [], as('"architect"'));
  assert.equal(architect.identity, "architect");
  assert.equal(products.find((p) => p.name === "corner").guid, column(architect));
  assert.notEqual(column(architect), column(original));
  assert.equal(column(build("override", entry, ["--identity", "architect"])), column(architect));

  const compare = ["compare", entry, renamed];
  assert.match(String(cli(compare)), /0 added, 0 removed, 0 changed/);
  writeFileSync(renamed, as('"architect"'));
  assert.match(String(cli(compare, { warning: disjoint })), /[1-9]\d* added, [1-9]\d* removed/);
  assert.match(String(cli([...compare, "--identity", key])), /0 added, 0 removed, 0 changed/);
  for (const invalid of ['"   "', "1", JSON.stringify("x".repeat(256))]) {
    writeFileSync(renamed, as(invalid));
    cli(["check", renamed], { failure: /project identity/ });
  }

  // Adopt the identity from a previous export without replacing any products.
  const plain = source.slice(0, source.indexOf(" |> project("));
  writeFileSync(entry, plain);
  const prior = join(dir, "prior");
  cli(["build", entry, "-o", prior], { warning: /warning: .*filename stem "main".*GlobalIds.*project\(identity:.*--identity/ });
  const manifest = JSON.parse(readFileSync(join(prior, "manifest.json")));
  assert.equal(manifest.identity, "main");
  writeFileSync(renamed, as(JSON.stringify(manifest.identity)));
  assert.equal(column(build("migrated", renamed)), column(manifest));
  for (const other of [renamed, join(prior, "model.ifc")]) {
    for (const [left, right] of [[entry, other], [other, entry]]) {
      assert.match(String(cli(["compare", left, right])), /0 added, 0 removed, 0 changed/);
    }
  }
  // Identical files compare under one key, but independent builds use two.
  writeFileSync(renamed, plain);
  const projected = /warning: .*shared identity "issued".*builds.*"main" and "issued".*GlobalIds.*--identity/;
  const unchanged = String(cli(compare, { warning: projected }));
  assert.equal(unchanged, String(cli([...compare, "--identity", "issued"])));
  assert.match(unchanged, /0 added, 0 removed, 0 changed, 3 unchanged/);
  const json = JSON.parse(cli([...compare, "--json"], { warning: projected }));
  assert.equal(json.incomplete, null);
  assert.equal(json.evidence.unchanged, 3);
  assert.deepEqual(json, JSON.parse(cli([...compare, "--json", "--identity", "issued"])));
  const sameStem = join(prior, "main.slopifc");
  writeFileSync(sameStem, plain);
  assert.equal(String(cli(["compare", entry, sameStem])), unchanged);

  const next = join(dir, "next");
  cli(["build", renamed, "-o", next], { warning: /warning: .*"issued".*--identity/ });
  const files = ["compare", join(prior, "model.ifc"), join(next, "model.ifc")];
  assert.match(String(cli(files, { warning: disjoint })), /3 added, 3 removed, 0 changed, 0 unchanged/);
  const issuedJson = JSON.parse(cli([...files, "--identity", "main", "--json"], { warning: disjoint }));
  assert.equal(issuedJson.incomplete, null);
  assert.equal(issuedJson.evidence.unchanged, 0);
  assert.equal(issuedJson.evidence.products.length, 6);
  cli(["build", renamed, "--project", "New title", "-o", join(dir, "title")],
    { warning: /warning: .*--project title "New title".*GlobalIds/ });
  const stable = join(dir, "stable");
  cli(["build", renamed, "--identity", "main", "-o", stable]);
  assert.match(String(cli(["compare", files[1], join(stable, "model.ifc")])), /0 added, 0 removed/);

  writeFileSync(entry, plain + ' |> revision("A")');
  writeFileSync(renamed, plain + ' |> revision("B")');
  assert.match(String(cli(compare, { warning: projected })), /^revision A -> B\n/);
  assert.deepEqual(JSON.parse(cli([...compare, "--json"], { warning: projected })).revisions, ["A", "B"]);
  cli(["build-buffers", renamed, "-o", join(dir, "untitled")], {
    input: JSON.stringify([{ path: renamed, source: plain }]),
    warning: /warning: .*filename stem "issued"/,
  });
  writeFileSync(entry, '{identity: part(kind: :column, body: box(1m,1m,3m))}');
  assert.equal(JSON.parse(cli(["compile", entry])).identity, undefined);
} finally {
  rmSync(dir, { recursive: true, force: true });
}
