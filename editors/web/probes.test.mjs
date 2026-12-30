// A probe is measured without a preview, from what the compiler still knows of
// the probes before it. It has to give what the whole preview gives.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import test from "node:test";

import { lengthsIn, nudged } from "./lengths.js";
import { measure, overlay } from "./measure.js";
import { leading } from "./spans.js";
import { open } from "./projects.js";
import { compiler } from "./wasm.js";

const root = new URL("../../", import.meta.url);
const module = new WebAssembly.Module(
  await readFile(new URL("zig-out/bin/slopifc-compiler.wasm", root)),
);
const make = compiler(module);

// The corners in any order: the engine draws the layers of a wall by material.
const corners = ({ points }) => {
  const all = [];
  for (let i = 0; i < points.length; i += 3)
    all.push(points.slice(i, i + 3).join());
  return all.sort();
};
function compare(probe, whole, name) {
  assert.deepEqual([...probe.keys()].sort(), [...whole.keys()].sort(), name);
  for (const [id, product] of whole) {
    const { points, ...rest } = probe.get(id);
    const { points: _, ...expected } = product;
    assert.deepEqual(rest, expected, `${name} ${id}`);
    assert.deepEqual(corners({ points }), corners(product), `${name} ${id}`);
  }
}

function same(project, name, original) {
  const whole = measure(make.preview(project));
  compare(make.measure(project), whole, name);
  if (original) {
    const trial = make.probe({ ...project, original: original.sources });
    compare(overlay(original.base, trial), whole, name + " incremental");
  }
}

function displayed({ entry, sources }) {
  const data = make.preview({ entry, sources });
  const base = measure(data, undefined, { lazy: true });
  compare(base, measure(data), "deferred geometry");
  return { sources, base };
}

test("the compiler has the export that skips the preview", () => {
  const names = WebAssembly.Module.exports(module).map((e) => e.name);
  for (const name of ["measure", "measure_base", "measure_delta"])
    assert.ok(names.includes(name), name);
});

test("the nearest whole wall path wins for nested openings", () => {
  const wall = { name: "wing", kind: "IfcWall" };
  const inner = { name: "wing/bay", kind: "IfcWallStandardCase" };
  const door = { name: "wing/bay/set/door", kind: "IfcDoor" };
  const items = new Map([
    [1, wall],
    [2, inner],
    [3, door],
  ]);
  assert.equal(leading(door, items), inner);
  assert.equal(leading({ ...door, name: "wing/bay2/door" }, items), wall);
  assert.equal(leading(door, new Map([[1, wall]])), wall);
});

test("a warm probe uses the same stock section as the whole drawing", () => {
  const entry = "stock-tolerance.slopifc";
  const beams = (first, second, span) => ({
    entry,
    sources: {
      [entry]: `beam = (mark, w, length) -> part(
  mark, kind: :beam, material: "Steel",
  body: extrude(rectangle(w, 300mm) |> named_profile("B"), length)
)
assemble(
  first: beam("X", ${first}mm, 2m),
  second: beam("Y", ${second}mm, ${span}m) |> move(1m, 0m)
)`,
    },
  });
  // The two widths agree at plan precision. IFC reuses the first one's
  // exact profile even when only the second beam changes length.
  same(beams(200, 200.002, 3), "initial stock");
  same(beams(200, 200.002, 4), "second beam length");
  same(beams(200.002, 200.002, 4), "both match");
  same(beams(200.002, 200, 4), "second beam width");
  const close = beams(200, 200.002, 3);
  assert.equal(make.prepare(close), false);
  same(beams(200, 200.002, 4), "ambiguous original", displayed(close));
  const exact = beams(200.002, 200.002, 4);
  assert.equal(make.prepare(exact), true);
  same(close, "ambiguous edit", displayed(exact));
});

test("a probe replaces one wall with its locked openings and preserves its neighbours", async () => {
  const { entry, files } = await open(
    fileURLToPath(new URL("examples/", root)),
    "models/garden_office.slopifc",
  );
  const { base } = displayed({ entry, sources: files });
  const sources = {
    ...files,
    [entry]: files[entry].replace("door_centre = 1.5m", "door_centre = 2m"),
  };
  const trial = make.probe({ entry, sources, original: files });
  assert.ok(trial.removed.length > 0);
  assert.ok(trial.products.size > 0 && trial.products.size < base.size);
  const after = overlay(base, trial);
  compare(after, measure(make.preview({ entry, sources })), "following window");
  for (const [id, p] of base)
    if (!trial.removed.includes(id)) assert.equal(after.get(id), p);
  const reverse = make.probe({ entry, sources: files, original: sources });
  compare(overlay(after, reverse), base, "same paths, new original");
  const unchanged = make.probe({ entry, sources: files, original: files });
  assert.deepEqual(unchanged.removed, []);
  assert.equal(unchanged.products.size, 0);
});

test("an edit in an imported file replaces the worker's index", async () => {
  const { entry, files } = await open(
    fileURLToPath(new URL("examples/", root)),
    "outpatient/entrance.slopifc",
  );
  const file = Object.keys(files).find((path) =>
    path.endsWith("dimensions.slopifc"),
  );
  const changed = {
    ...files,
    [file]: files[file].replace("entrance_gap = 600mm", "entrance_gap = 750mm"),
  };
  const a = { entry, sources: files };
  const b = { entry, sources: changed };
  assert.equal(make.prepare(a), true);
  same(b, "gap in library", displayed(a));
  same(a, "undo library edit", displayed(b));
});

test("stacked windows retain their own elevations, cuts and references", () => {
  const entry = "floors.slopifc";
  const floors = (width, sill) => ({
    entry,
    sources: {
      [entry]: `import "std:windows" as win
repeat(5, i -> do
  floor = level(text(i), 2.25m + i * 3.125m)
  wall((0m, 0m), (6m, 0m), 250mm, from: floor, to: floor + 3m)
    |> host({view: win.window(${width}mm, 1.5m, sill: if(i == 3, ${sill}mm, 875mm)) |> at(2m)})
end)`,
    },
  });
  const original = displayed(floors(1200, 900));
  same(floors(1500, 1100), "stack", original);
  same(floors(1200, 875), "same cut on every floor", original);
});

test("a trial can add and remove entire bays and grid lines", async () => {
  const { entry, files } = await open(
    fileURLToPath(new URL("examples/", root)),
    "models/market_hall.slopifc",
  );
  const original = displayed({ entry, sources: files });
  for (const n of [4, 6]) {
    const sources = {
      ...files,
      [entry]: files[entry].replace("bays = 5", "bays = " + n),
    };
    const trial = make.probe({ entry, sources, original: files });
    const next = overlay(original.base, trial);
    assert.ok(
      n === 4 ? next.size < original.base.size : next.size > original.base.size,
    );
    compare(next, measure(make.preview({ entry, sources })), "bays " + n);
  }
});

for (const example of [
  "models/clinic.slopifc",
  "components/windows.slopifc",
  "components/survey.slopifc",
  "outpatient/entrance.slopifc",
  "roofs.slopifc",
])
  test(`probes of ${example} measure what the preview shows`, async () => {
    const { entry, files } = await open(
      fileURLToPath(new URL("examples/", root)),
      example,
    );
    const original = displayed({ entry, sources: files });
    same({ entry, sources: files }, "as written", original);
    const lengths = lengthsIn(entry, files[entry]);
    const step = Math.max(1, Math.floor(lengths.length / 5));
    for (let i = 0; i < lengths.length; i += step) {
      const next = nudged(files[entry], lengths[i], i % 2 === 1);
      if (!next) continue;
      const project = { entry, sources: { ...files, [entry]: next.text } };
      let error;
      try {
        make.preview(project);
      } catch (e) {
        error = e.message;
      }
      if (error) {
        assert.throws(() => make.measure(project), { message: error });
        assert.throws(() => make.probe({ ...project, original: files }), {
          message: error,
        });
      } else same(project, `${entry}:${lengths[i].from}`, original);
    }
    same({ entry, sources: files }, "as written again");
  });
