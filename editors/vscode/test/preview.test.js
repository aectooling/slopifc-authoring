const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const { buildSync } = require("esbuild");
const { Raycaster, Vector3, Mesh, DoubleSide } = require("three");
const root = path.resolve(__dirname, "../../..");
const exe =
  process.env.SLOPIFC_WORKER ||
  path.resolve(
    root,
    "zig-out/bin/slopifc-authoring" +
      (process.platform === "win32" ? ".exe" : ""),
  );
const file = (name) => path.resolve(root, "examples", name + ".slopifc");
function load(name) {
  const code = buildSync({
    entryPoints: [path.join(__dirname, "../src/" + name + ".ts")],
    write: false,
    platform: "node",
    bundle: true,
    external: ["three"],
  }).outputFiles[0].text;
  const mod = { exports: {} };
  new Function("module", "require", code)(mod, require);
  return mod.exports;
}
const { decode } = load("scene"),
  { Refresh, run } = load("worker");
const worker = (entry, files = [], dest) =>
  run(exe, entry, files, new AbortController().signal, dest);
const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const close = (actual, expected) =>
  assert.ok(Math.abs(actual - expected) < 1e-5, actual + " != " + expected);

test("new edits supersede in-flight success and failure before the next debounce", async () => {
  const jobs = [],
    results = [];
  const refresh = new Refresh(
    (signal) =>
      new Promise((resolve, reject) => jobs.push({ resolve, reject, signal })),
    (rev, data) => results.push([rev, data]),
    () => results.push("error"),
    5,
  );
  refresh.schedule();
  refresh.schedule();
  await wait(20);
  assert.equal(jobs.length, 1);
  refresh.schedule();
  assert.equal(jobs[0].signal.aborted, true);
  jobs[0].resolve("old");
  await wait(20);
  refresh.schedule();
  jobs[1].reject(Error("stale"));
  await wait(20);
  jobs[2].resolve("current");
  await wait(1);
  assert.deepEqual(results, [[4, "current"]]);
  refresh.schedule();
  refresh.stop();
  await wait(20);
  assert.equal(jobs.length, 3);
});

test("Alder unsaved edit reaches real native geometry and matches explicit export", async (t) => {
  const main = file("scratch/alder/house"),
    datum = file("scratch/alder/lib/datums");
  const original = fs.readFileSync(datum, "utf8");
  const base = decode(await worker(main));
  const overlay = [
    {
      path: datum,
      source: original.replace("storey_height = 2.7m", "storey_height = 2.9m"),
    },
  ];
  const start = performance.now();
  const next = decode(await worker(main, overlay));
  t.diagnostic(
    "Alder spawn through Three.js decode " +
      (performance.now() - start).toFixed(1) +
      " ms",
  );
  close(next.bounds.max.z - base.bounds.max.z, 0.4);
  assert.equal(next.fallbacks, 0);
  assert.ok(next.parts.some((p) => p.opacity < 1));
  assert.deepEqual(
    new Set(base.products.map((p) => p.guid)),
    new Set(next.products.map((p) => p.guid)),
  );
  assert.ok(next.products.find((p) => p.name === "Window W01").width > 1);
  for (const [name, mark] of [
    ["Window W01", "W01:"],
    ["Partition, study", "Partition, study"],
    ["Armchair", "armchair1:"],
  ]) {
    const p = next.products.find((p) => p.name === name);
    assert.ok(p.exact, name);
    assert.ok(
      fs
        .readFileSync(p.source.path, "utf8")
        .split("\n")
        [p.source.line - 1].includes(mark),
      name,
    );
  }
  const dest = fs.mkdtempSync(path.join(os.tmpdir(), "slopifc-test-"));
  const exportDir = path.join(dest, "export");
  try {
    await worker(main, overlay, exportDir);
    const manifest = JSON.parse(
      fs.readFileSync(path.join(exportDir, "manifest.json")),
    );
    const byGuid = new Map(manifest.identities.map((p) => [p.GlobalId, p]));
    for (const p of next.products)
      assert.equal(byGuid.get(p.guid).name, p.name);
    const bytes = fs.readFileSync(path.join(exportDir, "model.ifc"));
    assert.equal(
      require("node:crypto").createHash("sha256").update(bytes).digest("hex"),
      manifest.ifc_sha256,
    );
    await assert.rejects(worker(main, [], exportDir), /DestinationExists/);
    await assert.rejects(
      worker(main, [{ path: datum, source: "@" }]),
      /datums.slopifc/,
    );
    assert.equal(fs.readFileSync(datum, "utf8"), original);
  } finally {
    for (const f of ["manifest.json", "model.ifc", "plan.json"])
      fs.rmSync(path.join(exportDir, f), { force: true });
    if (fs.existsSync(exportDir)) fs.rmdirSync(exportDir);
    fs.rmdirSync(dest);
    base.dispose();
    next.dispose();
  }
});

test("sloped custom profile keeps its axes, colour, reusable mesh and pick identity", async () => {
  const main = file("components/slanted");
  const scene = decode(await worker(main));
  assert.equal(scene.parts.length, 3);
  const [front, back, rail] = scene.parts;
  assert.equal(front.geometry, back.geometry);
  assert.notEqual(front.product.guid, back.product.guid);
  assert.equal(front.color.getHexString(), "ad442c");
  close(scene.bounds.min.x, -0.144);
  close(scene.bounds.max.y, 2.12);
  close(scene.bounds.max.z, 4.18);
  close(rail.matrix.elements[9], 1);
  const objects = scene.parts.map((p) => {
    const mesh = new Mesh(p.geometry);
    mesh.material.side = DoubleSide;
    mesh.matrixWorld.copy(p.matrix);
    mesh.userData = p.product;
    return mesh;
  });
  const hit = new Raycaster(
    new Vector3(1.49, -1, 2),
    new Vector3(0, 1, 0),
  ).intersectObjects(objects)[0];
  assert.equal(hit.object.userData.guid, front.product.guid);
  assert.ok(
    fs
      .readFileSync(main, "utf8")
      .split("\n")
      [front.product.source.line - 1].includes("brace = part("),
  );
  const input = fs.readFileSync(main, "utf8");
  const edited = decode(
    await worker(main, [{ path: main, source: input.replace("4m))", "5m))") }]),
  );
  assert.equal(edited.parts[0].product.guid, front.product.guid);
  assert.ok(edited.bounds.max.z > 5);
  scene.dispose();
  edited.dispose();
});

test("quarter arc reaches both caps and stays within its fixed-reference section", async () => {
  const scene = decode(await worker(file("components/bend")));
  close(scene.bounds.max.x, 1.01);
  close(scene.bounds.max.y, 1.01);
  close(scene.bounds.min.x, 0);
  close(scene.bounds.min.y, 0);
  const { geometry, matrix } = scene.parts[0];
  const attr = geometry.attributes.position;
  let interior = false;
  for (let i = 0; i < attr.count; i++) {
    const v = new Vector3().fromBufferAttribute(attr, i).applyMatrix4(matrix);
    close(Math.abs(v.z), 0.02);
    close(Math.abs(Math.hypot(v.x, v.y) - 1), 0.01);
    if (v.x > 0.4 && v.y > 0.4) interior = true;
  }
  assert.ok(interior);
  scene.dispose();
});

test("native survey alignment leaves local geometry, camera bounds and product keys unchanged", async () => {
  const path = file("components/survey-frame");
  const src = fs.readFileSync(path, "utf8");
  const mapped = decode(await worker(path));
  const local = decode(
    await worker(path, [{ path, source: src.replace(", survey: site", "") }]),
  );
  assert.deepEqual(mapped.bounds, local.bounds);
  assert.deepEqual(
    mapped.parts.map((p) => [p.product.guid, p.matrix.elements]),
    local.parts.map((p) => [p.product.guid, p.matrix.elements]),
  );
  assert.equal(mapped.parts.length, 11);
  assert.equal(mapped.coordinates.grids[0].x[2].offset, 8);
  assert.deepEqual(
    mapped.coordinates.levels.map((l) => l.elevation),
    [0, 3],
  );
  const { toSurvey } = load("datums");
  const [e, n, h] = toSurvey([8, 4, 3], mapped.coordinates.survey);
  close(e, 1008.940935);
  close(n, 2000.244285);
  close(h, 15.5);
  assert.equal(local.coordinates.survey, null);
  close(mapped.bounds.max.z, 3.3);
  await assert.rejects(
    worker(path, [{ path, source: src.replace("25deg", "35deg") }]),
    /A2.*tolerance/,
  );
  const edit = decode(
    await worker(path, [
      {
        path,
        source: src
          .replace("bay = 4m", "bay = 3m")
          .replace('"Head", 3m', '"Head", 4m'),
      },
    ]),
  );
  close(edit.bounds.max.x, 6.11);
  close(edit.bounds.max.z, 4.3);
  for (const s of [mapped, local, edit]) s.dispose();
});

test("storey offsets, grid-based walls and rotated plan frames resolve once", async () => {
  const path = file("components/survey-frame");
  const source =
    'g = grid("Wing", {A: 0m, B: 4m}, {r: 0m, s: 3m}, frame: frame((10m, 20m, 0m), z: (0,0,1), x: (0,1,0)))\nlo = level("L1", 3m)\nhi = level("L2", 6m)\nassemble(w: wall(g.at("A", "r"), g.at("B", "r"), 200mm, from: lo + 100mm, to: hi - 200mm)) |> project(grid: g)';
  const scene = decode(await worker(path, [{ path, source }]));
  close(scene.bounds.min.z, 3.1);
  close(scene.bounds.max.z, 5.8);
  close(scene.bounds.min.y, 20);
  close(scene.bounds.max.y, 24);
  close(scene.bounds.min.x, 9.9);
  assert.deepEqual(
    scene.coordinates.levels.map((l) => l.elevation),
    [3, 6],
  );
  assert.deepEqual(scene.coordinates.grids[0].x_axis, [0, 1]);
  await assert.rejects(
    worker(path, [
      {
        path,
        source: source.replace("grid: g", 'grid: g, levels: [level("L1", 5m)]'),
      },
    ]),
    /each level name needs one consistent elevation/,
  );
  scene.dispose();
});

test("a level is cut at plan height, or halfway where there is less room", () => {
  const { cutHeight } = load("datums");
  const levels = [
    { name: "Loft", elevation: 5.4 },
    { name: "Ground", elevation: 0 },
    { name: "Footing", elevation: -0.9 },
  ];
  close(cutHeight(levels, "Ground", 9), 1.2);
  close(cutHeight(levels, "Footing", 9), -0.45);
  close(cutHeight(levels, "Loft", 6), 5.7);
  close(cutHeight(levels, "Loft", 5), 5.4);
  assert.equal(cutHeight(levels, undefined, 9), undefined);
  assert.equal(cutHeight(levels, "Gone", 9), undefined);
});

test("Alder survey is checked against the existing site elevation", async () => {
  const path = file("scratch/alder/house");
  const source =
    fs.readFileSync(path, "utf8") +
    "\n  |> project(survey: survey_map((0m,0m,0m), 500000m, 300000m, 64.5m, grid_bearing: 0deg, true_north: 5deg))";
  const scene = decode(await worker(path, [{ path, source }]));
  assert.equal(scene.coordinates.survey.true_north, 5);
  assert.equal(scene.coordinates.levels.length, 4);
  assert(scene.bounds.max.x < 50);
  await assert.rejects(
    worker(path, [{ path, source: source.replace("64.5m", "64m") }]),
    /plot location/,
  );
  scene.dispose();
});
