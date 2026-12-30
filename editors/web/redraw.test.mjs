// Compare a sequence in the interactive worker to fresh whole-file previews.
// The engine batches by shape. Indices can differ, but each product must
// still have the same triangles, transform, finish and relationships.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import test from "node:test";
import { open } from "./projects.js";
import { compiler } from "./wasm.js";

const root = new URL("../../", import.meta.url);
const module = new WebAssembly.Module(
  await readFile(new URL("zig-out/bin/slopifc-compiler.wasm", root)),
);
const make = compiler(module);

function drawing(data) {
  const bytes = Buffer.from(data);
  let at = 4 + bytes.readUInt32LE(0);
  const h = JSON.parse(bytes.toString("utf8", 4, at));
  const blocks = h.lengths.map((n) => {
    const block = new Uint32Array(data, at, n);
    at += n * 4;
    return block;
  });
  assert.equal(at, bytes.length);
  const byGuid = (i) => (i == null ? null : h.products[i].guid);
  const [shape, material, entity, matrices, rgba] = blocks.slice(
    h.vertices + h.indices,
  );
  const meshes = h.meshes.map(([vc, v, n, ic, i, length]) => {
    const vertices = blocks[vc].subarray(6 * v, 6 * (v + n));
    const indices = blocks[h.vertices + ic].slice(i, i + length);
    for (let j = 0; j < length; j++) {
      indices[j] -= v;
      assert.ok(indices[j] < n);
    }
    return [vertices, indices];
  });
  const products = new Map(
    h.products.map((p) => [
      p.guid,
      {
        ...p,
        parent: byGuid(p.parent),
        parts: [],
      },
    ]),
  );
  for (let i = 0; i < shape.length; i++) {
    const start = 4 * material[i];
    products.get(byGuid(entity[i])).parts.push({
      mesh: meshes[shape[i]],
      transform: matrices.subarray(16 * i, 16 * i + 16),
      rgba: rgba.subarray(start, start + 4),
    });
  }
  return {
    products,
    references: h.references.map((r) => JSON.stringify(r)).sort(),
    feeds: h.feeds.map((pair) => pair.map(byGuid)),
    rooms: h.rooms.map((r) => ({ ...r, product: byGuid(r.product) })),
    overlaps: h.overlaps.map((o) => ({
      ...o,
      first: byGuid(o.first),
      second: byGuid(o.second),
    })),
    coordinates: h.coordinates,
    constraints: h.constraints,
    stages: h.stages,
    fallbacks: h.fallbacks,
  };
}

test("redrawing repeated floors shares meshes and keeps the current placements and openings", () => {
  assert.ok(
    WebAssembly.Module.exports(module).some((e) => e.name === "redraw"),
  );
  const entry = "floors.slopifc";
  const source = `import "std:windows" as win
repeat(60, i -> do
  floor = level(text(i), i * 3.5m)
  wall((0m, 0m), (7m, 0m), 250mm, from: floor, to: floor + 3m)
    |> host({view: win.window(1.2m, 1.5m) |> at(2m)})
end)`;
  for (const text of [
    source,
    source.replace("3.5m", "3.7m"),
    source.replace("1.2m", "1.3m"),
    source.replace("60,", "54,"),
    source,
  ]) {
    const project = { entry, sources: { [entry]: text } };
    const compact = make.redraw(project);
    const whole = make.preview(project);
    assert.ok(compact.byteLength < whole.byteLength);
    assert.deepEqual(drawing(compact), drawing(whole));
  }
});

test("a material or source edit and a failed build leave the next drawing accurate", async () => {
  const { entry, files } = await open(
    fileURLToPath(new URL("examples/", root)),
    "models/clinic.slopifc",
  );
  const original = files[entry];
  const project = (text) => ({ entry, sources: { ...files, [entry]: text } });
  const check = (text) => {
    const p = project(text);
    const compact = make.redraw(p);
    const whole = make.preview(p);
    // One part has its own local offset. It must keep that placement
    // without forcing the rest of the clinic through a full redraw.
    assert.ok(compact.byteLength < whole.byteLength);
    const next = drawing(compact);
    assert.deepEqual(next, drawing(whole));
    return next;
  };
  const scene = check(original);
  assert.ok(scene.products.size >= 250);
  check("# Only the source locations change\n" + original);
  check(original.replace("169, 131, 108", "32, 40, 99"));
  check(original.replace("rise = 3.24m", "rise = 3.4m"));
  check(original.replace("1.8m, 1.5m", "1.8m, 1.55m"));
  check(original.replace("storeys = 2", "storeys = 3"));
  const broken = project(original.replace("bay = 3.6m", "bay = 0m"));
  assert.throws(
    () => make.preview(broken),
    (error) => {
      assert.throws(() => make.redraw(broken), { message: error.message });
      return true;
    },
  );
  check(original);
});

test("redrawing a project replaces its grids, levels and namespace", () => {
  const entry = "posts.slopifc";
  const source = `axes = grid("Main", x: {A: 0m, B: 4m}, y: {"1": 0m, "2": 5m})
ground = level("Ground", 0m)
post = part(kind: :column, material: "Steel", body: box(250mm, 250mm, 3m))
repeat(260, i -> post |> place((i * 2m, 0m), on: ground))
  |> project(grid: axes, levels: [ground], identity: "posts-a")`;
  for (const text of [
    source,
    source.replace("B: 4m", "B: 6m"),
    source.replace('level("Ground", 0m)', 'level("Ground", 1m)'),
    source.replace("posts-a", "posts-b"),
    source,
  ]) {
    const p = { entry, sources: { [entry]: text } };
    const next = drawing(make.redraw(p));
    assert.equal(next.coordinates.grids.length, 1);
    assert.deepEqual(next, drawing(make.preview(p)));
  }
});
