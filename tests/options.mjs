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
const metric = (result, label, basis = null) =>
  result.totals.find((t) => t.label === label && t.basis === basis);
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
  assert.equal(metric(wide, "Cavity · IfcWall net", "measured").partial, true);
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
  assert.equal(metric(raised, "Existing doors and windows"), undefined);
  const retained = write(
    "retained.slopifc",
    read(orders).replace(
      "front: front,",
      "front: front, old: front |> move(0m, 6m),",
    ),
  );
  const extended = impact(orders, retained);
  assert.deepEqual(metric(extended, "Existing doors and windows"), {
    label: "Existing doors and windows",
    basis: null,
    unit: "units",
    before: 0,
    after: 3,
    partial: false,
  });
  assert.equal(metric(extended, "Doors and windows to order").after, 3);
  assert.match(
    run(["impact", retained, orders]),
    /Existing doors and windows\t3 -> 0 units/,
  );
  const cleared = write(
    "cleared.slopifc",
    read(retained).replace('built: "front"', 'built: "front", removed: "old"'),
  );
  const demolished = impact(retained, cleared);
  assert.equal(metric(demolished, "Existing doors and windows").after, 0);
  assert.equal(metric(demolished, "Doors and windows to order").after, 3);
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
  const wall = "Concrete · IfcWall net";
  assert.deepEqual(metric(walls, wall, "measured"), {
    label: wall,
    basis: "measured",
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
  assert.equal(metric(walls, wall, "declared"), undefined);

  const model = (name, members, stages = "") =>
    write(
      name + ".slopifc",
      `g = level("Ground", 0m)
w = y -> wall((0m,y), (5m,y), 200mm, from:g, to:g+3m, material:"Concrete")
c = part(kind: :column, material:"Concrete", body:box(0.2m,0.2m,3m))
s = slab(rect(6m,4m), 200mm, top:g, material:"Concrete")
assemble(${members}) ${stages} |> project(identity:"takeoff")`,
    );
  const declare = ' |> quantities("Qto_WallBaseQuantities", {NetVolume:3m3})';
  const pair = model("pair", "a:w(0m), b:w(5m)");
  const mixed = model("mixed", `a:w(0m)${declare}, b:w(5m)`);
  const split = impact(pair, mixed);
  assert.deepEqual(split.takeoff[0].fields, [
    { name: "Basis", before: "measured", after: "declared" },
  ]);
  assert.deepEqual(metric(split, wall, "measured"), {
    label: wall,
    basis: "measured",
    unit: "m3",
    before: 6,
    after: 3,
    partial: true,
  });
  assert.deepEqual(metric(split, wall, "declared"), {
    label: wall,
    basis: "declared",
    unit: "m3",
    before: null,
    after: 3,
    partial: true,
  });
  const splitText = run(["impact", pair, mixed]);
  assert.match(splitText, /IfcWall net \(measured\)\t6 -> 3 m3 \(partial\)/);
  assert.match(
    splitText,
    /IfcWall net \(declared\)\tunknown -> 3 m3 \(partial\)/,
  );
  const zero = model("zero", `a:w(0m)${declare.replace("3m3", "0m3")}`);
  const allDeclared = impact(pair, zero);
  assert.equal(metric(allDeclared, wall, "measured").after, null);
  assert.equal(metric(allDeclared, wall, "declared").after, 0);
  const allowances = model(
    "allowances",
    'a:w(0m) |> quantities("Order", {NetVolume:90m3}) |> quantities("Qto_SlabBaseQuantities", {NetVolume:20m3}), b:w(5m)',
  );
  assert.deepEqual(impact(pair, allowances).totals, impact(pair, pair).totals);

  const post = model("post", "a:w(0m), post:c");
  const bigger = write("bigger.slopifc", read(post).replaceAll("0.2m", "0.4m"));
  const uncovered = impact(post, bigger);
  assert.deepEqual(uncovered.without_net_volume, [1, 1]);
  assert.deepEqual(uncovered.unavailable, [0, 0]);
  assert.equal(metric(uncovered, wall, "measured").partial, false);
  assert.match(
    run(["impact", post, bigger]),
    /scheduled products with material but no recognized net volume\t1 -> 1 items/,
  );
  const cubes = model(
    "cubes",
    'a:w(0m), post:c |> quantities("Order", {TestCubes:3})',
  );
  const resized = write(
    "resized.slopifc",
    read(cubes).replaceAll("0.2m", "0.4m"),
  );
  const counted = impact(cubes, resized);
  assert.deepEqual(counted.without_net_volume, [1, 1]);
  assert.deepEqual(counted.unavailable, [0, 0]);
  assert.deepEqual(counted.totals, uncovered.totals);
  assert.match(
    run(["impact", cubes, resized]),
    /no recognized net volume\t1 -> 1 items/,
  );
  const custom = model(
    "custom",
    'post:c |> quantities("Order", {NetVolume:9m3})',
  );
  assert.deepEqual(impact(post, custom).without_net_volume, [1, 1]);

  const proxy = (height) =>
    model(
      "proxy" + height,
      `p:part(kind: :building_element_proxy, material:"Concrete", body:box(1m,1m,${height}m))
        |> quantities("Qto_BuildingElementProxyQuantities", {NetVolume:${height}m3})`,
    );
  const proxies = impact(proxy(1), proxy(5));
  assert.deepEqual(proxies.without_net_volume, [0, 0]);
  const proxyLabel = "Concrete · IfcBuildingElementProxy net";
  assert.deepEqual(metric(proxies, proxyLabel, "declared"), {
    label: proxyLabel,
    basis: "declared",
    unit: "m3",
    before: 1,
    after: 5,
    partial: false,
  });
  const supplied = model(
    "supplied",
    'post:c |> quantities("Qto_ColumnBaseQuantities", {NetVolume:0.12m3})',
  );
  const column = impact(post, supplied);
  assert.deepEqual(column.without_net_volume, [1, 0]);
  assert.deepEqual(metric(column, "Concrete · IfcColumn net", "declared"), {
    label: "Concrete · IfcColumn net",
    basis: "declared",
    unit: "m3",
    before: null,
    after: 0.12,
    partial: true,
  });

  const cut = model("cut", "deck:s |> cut({notch:rect(1m,1m)}), post:c");
  const uncut = model("uncut", "deck:s");
  const missing = impact(uncut, cut);
  assert.deepEqual(missing.without_net_volume, [0, 1]);
  assert.deepEqual(missing.unavailable, [0, 1]);
  const slab = "Concrete · IfcSlab net";
  assert.equal(metric(missing, slab, "measured").after, null);
  assert.equal(metric(missing, slab, "measured").partial, true);
  const known = model(
    "known",
    'deck:s |> cut({notch:rect(1m,1m)}) |> quantities("Qto_SlabBaseQuantities", {NetVolume:4.6m3})',
  );
  const warned = impact(uncut, known);
  assert.deepEqual(warned.unavailable, [0, 1]);
  assert.deepEqual(warned.without_net_volume, [0, 0]);
  assert.equal(metric(warned, slab, "declared").after, 4.6);
  const removed = model(
    "removed",
    `a:w(0m)${declare}, deck:s |> cut({notch:rect(1m,1m)}), post:c, b:w(5m)`,
    '|> stages([stage("Clear", removed:["a","deck","post"])])',
  );
  const final = impact(uncut, removed);
  assert.deepEqual(final.without_net_volume, [0, 0]);
  assert.deepEqual(final.unavailable, [0, 0]);
  assert.equal(metric(final, slab, "measured").after, 0);
  assert.equal(metric(final, slab, "measured").partial, false);
  assert.equal(metric(final, wall, "declared"), undefined);
  assert.equal(metric(final, wall, "measured").partial, false);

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
