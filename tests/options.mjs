// Run after zig build. Also runs against the unpacked Windows distribution.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, writeFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../", import.meta.url));
const exe =
  process.env.SLOPIFC_WORKER ??
  join(
    root,
    "zig-out/bin/slopifc-authoring" +
      (process.platform === "win32" ? ".exe" : ""),
  );
const folder = mkdtempSync(join(tmpdir(), "slopifc-options-"));
function write(name, text) {
  const f = join(folder, name);
  writeFileSync(f, text);
  return f;
}
const read = (file) => readFileSync(file, "utf8");
const sample = (file) => join(root, "examples", file);
function run(args, { input, failure } = {}) {
  const result = spawnSync(exe, args, {
    input,
    encoding: "utf8",
    windowsHide: true,
    maxBuffer: 8 << 20,
  });
  if (result.error) throw result.error;
  if (failure) {
    assert.notEqual(result.status, 0, args.join(" "));
    assert.match(result.stderr, failure);
  } else assert.equal(result.status, 0, result.stderr);
  return result.stdout;
}
const impact = (...args) => JSON.parse(run(["impact", ...args, "--json"]));
const metric = (result, label) => result.totals.find((t) => t.label === label);
const option = (name, ...parameters) =>
  write("test.option.json", JSON.stringify({ name, parameters }));
try {
  const entry = sample("alder/house.slopifc"),
    wider = sample("alder/wider.option.json"),
    compact = sample("alder/compact.option.json");
  const file = "lib/datums.slopifc",
    old = read(sample("alder/" + file));
  const wide = impact(entry, "--option", wider);
  assert.equal(wide.incomplete, null);
  assert.equal(wide.to, "Wider house");
  assert.equal(wide.schedule.length, 9);
  assert.equal(wide.orders.length, 0);
  assert.equal(metric(wide, "Doors and windows to order").after, 28);
  assert.equal(metric(wide, "Drawn room area").after, 317.66565);
  assert.equal(metric(wide, "Cavity · IfcWall net").partial, true);
  assert.ok(wide.unavailable[0] > 0);
  const small = impact(entry, "--option", compact);
  assert.equal(small.schedule.length, 10);
  assert.equal(small.orders.length, 2);
  assert.equal(metric(small, "Doors and windows to order").after, 26);
  assert.ok(small.evidence.products.some((p) => p.status === "removed"));
  assert.ok(
    impact(entry, "--from", compact).evidence.products.some(
      (p) => p.status === "added",
    ),
  );
  const both = impact(entry, "--from", wider, "--option", compact);
  assert.equal(
    metric(both, "Drawn room area").before,
    metric(wide, "Drawn room area").after,
  );
  assert.equal(
    metric(both, "Drawn room area").after,
    metric(small, "Drawn room area").after,
  );
  const same = impact(entry, "--from", wider, "--option", wider);
  for (const rows of [
    same.evidence.products,
    same.orders,
    same.schedule,
    same.takeoff,
  ])
    assert.deepEqual(rows, []);
  const target = join(folder, "issued");
  run(["build", entry, "--option", compact, "-o", target]);
  assert.deepEqual(
    JSON.parse(read(join(target, "design.option.json"))),
    JSON.parse(read(compact)),
  );
  for (const report of ["orders", "schedule", "takeoff"])
    assert.equal(
      read(join(target, report + ".csv")),
      run([report, entry, "--option", compact]),
    );
  assert.equal(read(sample("alder/" + file)), old);

  const orders = sample("components/orders.slopifc");
  const sill = option("Raised sill", {
    file: "orders.slopifc",
    name: "sill",
    value: "950mm",
  });
  const raised = impact(orders, "--option", sill);
  assert.equal(raised.evidence.products.length, 5);
  assert.equal(raised.schedule.length, 1);
  assert.deepEqual(raised.schedule[0].fields, [
    { name: "Sill_mm", before: "900", after: "950" },
  ]);
  assert.deepEqual(raised.orders, []);
  assert.deepEqual(raised.takeoff, []);
  const newer = read(orders).replace("sill = 900mm", "sill = 950mm");
  assert.deepEqual(
    impact(orders, write("new.slopifc", newer)).schedule,
    raised.schedule,
  );
  const overlay = JSON.parse(
    run(["impact-buffers", orders, "--from", sill], {
      input: JSON.stringify([{ path: orders, source: newer }]),
    }),
  );
  assert.deepEqual(overlay.schedule, []);
  run(
    [
      "impact",
      orders,
      write("different.slopifc", newer.replace("studio-architecture", "other")),
    ],
    { failure: /different project identities/ },
  );
  const quantities = sample("components/quantities.slopifc");
  const thicker = option("Thicker", {
    file: "quantities.slopifc",
    name: "thickness",
    value: "350mm",
  });
  const walls = impact(quantities, "--option", thicker);
  assert.deepEqual(metric(walls, "Concrete · IfcWall net"), {
    label: "Concrete · IfcWall net",
    unit: "m3",
    before: 4.8,
    after: 5.6,
    partial: false,
  });
  assert.ok(
    walls.takeoff.some(
      (row) =>
        row.label.includes("ConcreteAllowance") &&
        row.fields.some((f) => f.before === "0.27" && f.after === "0.315"),
    ),
  );
  assert.match(
    run(["impact", quantities, "--option", thicker]),
    /4\.8 -> 5\.6 m3/,
  );
  const phases = sample("fundamentals/stages.slopifc");
  const swap = write(
    "swap.slopifc",
    read(phases).replace(
      /built: "(posts|roof)"/g,
      (_, n) => 'built: "' + (n === "posts" ? "roof" : "posts") + '"',
    ),
  );
  const staged = impact(phases, swap);
  assert.ok(staged.evidence.products.some((p) => p.reasons.includes("stage")));
  assert.ok(
    staged.schedule.some((r) => r.fields.some((f) => f.name === "Built")),
  );

  const bounded = write(
    "bounded.slopifc",
    read(orders).replace(
      "sill = 900mm",
      "offset = -1m in -3m .. 0m # can be negative\nsill = 900mm in 800mm .. 1100mm",
    ),
  );
  const change = { file: "bounded.slopifc", name: "sill", value: "1000mm" };
  run([
    "check",
    bounded,
    "--option",
    option("ok", change, { ...change, name: "offset", value: "-2m" }),
  ]);
  for (const [update, failure] of [
    [{ value: "1200mm" }, /outside its limits/],
    [{ value: "1m" }, /same unit/],
    [{ value: "1mm + 1mm" }, /number with its unit/],
    [{ value: "true" }, /same unit/],
    [{ name: "head" }, /top-level number/],
    [{ name: "missing" }, /no such parameter/],
    [{ file: "../orders.slopifc" }, /invalid project path/],
    [{ file: "other.slopifc" }, /not part/],
  ])
    run(
      ["check", bounded, "--option", option("bad", { ...change, ...update })],
      { failure },
    );
  run(["check", bounded, "--option", option("duplicate", change, change)], {
    failure: /duplicate setting/,
  });
  run(["check", bounded, "--option", write("bad.json", "{}")], {
    failure: /invalid design option/,
  });
  console.log(
    "Option validation, revision impact, overlays, reports and issued files passed",
  );
} finally {
  rmSync(folder, { recursive: true, force: true });
}
