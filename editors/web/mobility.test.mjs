// A padlock is only offered where the compiler could move one of its sides.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { appendRule, measuredRule } from "./constraints.js";
import { frameOf } from "./drivers.js";
import { measure } from "./measure.js";
import { measurements } from "./measured.js";
import { itemsOf, leading, placing, sorted, stringsOf } from "./spans.js";
import { compiler } from "./wasm.js";

const root = new URL("../../", import.meta.url);
const make = compiler(
  new WebAssembly.Module(
    await readFile(new URL("zig-out/bin/slopifc-compiler.wasm", root)),
  ),
);
const entry = "main.slopifc";
const build = (text) => make.preview({ entry, sources: { [entry]: text } });
const example = (name) =>
  readFile(new URL("examples/models/" + name + ".slopifc", root), "utf8");

// The pairs with a padlock on the dimensions of an element, by its anchor.
function select(text, name) {
  const bytes = build(text);
  const scene = JSON.parse(
    Buffer.from(bytes, 4, Buffer.from(bytes).readUInt32LE(0)),
  );
  const model = measure(bytes);
  const items = itemsOf(scene.products, model, false);
  const item = (anchor) => {
    const found = [...items.values()].find((i) => i.anchor === anchor);
    assert.ok(found, anchor);
    return found;
  };
  const own = item(name);
  const frame = frameOf(model, leading(own, items).guids);
  const place = placing(model, frame);
  const pairFor = measurements(scene);
  const between = (k, marks) => {
    const [a, b] = sorted(marks, k, place, own);
    return pairFor(a, b, frame[k], own);
  };
  const strings = {};
  for (const { key, k, marks } of stringsOf(
    own,
    items,
    place,
    frame[2][2] > 0.999,
  )) {
    const all = sorted(marks, k, place, own);
    strings[key] = all
      .slice(1)
      .map((b, i) => pairFor(all[i], b, frame[k], own))
      .filter(Boolean);
  }
  return { strings, item, between };
}
const ends = (pairs) =>
  pairs.map(({ first, second }) =>
    [first, second].map((s) => s.name + "." + s.feature).join(" "),
  );
const edit = (text, from, to) => {
  assert.ok(text.includes(from), from);
  return text.replaceAll(from, to);
};
const lock = (text, { first, second, distance }) =>
  appendRule(text, measuredRule(first, second, distance));

test("joined walls offer no padlock across a room, and one in the code can be unlocked", async () => {
  for (const [name, walls, clear, plan, wider] of [
    ["garden_office", "walls", 3560, "rect(7m, 4m)", "rect(7m, 4.4m)"],
    ["bakery", "shop", 6140, "rect(10m, 6.4m)", "rect(10m, 6.8m)"],
  ]) {
    const text = await example(name);
    for (const side of ["south", "north", "east", "west"])
      assert.deepEqual(select(text, walls + "/" + side).strings.across, []);
    // This is what the padlock wrote. It holds now, and not in a wider plan.
    const locked = appendRule(
      text,
      `constrain(ref("${walls}/south").max_y, ref("${walls}/north").min_y, distance: ${clear}mm)`,
    );
    const { across } = select(locked, walls + "/south").strings;
    assert.equal(across.length, 1);
    assert.equal(across[0].rule.kind, "constrain");
    assert.throws(() => build(edit(locked, plan, wider)), /cannot move either/);
    build(edit(text, plan, wider));
  }
});

test("openings keep their padlocks to a neighbour and to the ends of a joined wall", async () => {
  const text = await example("garden_office");
  const { along } = select(text, "walls/south").strings;
  assert.deepEqual(ends(along), [
    "walls/south.start walls/south/door.start_jamb",
    "walls/south/door.end_jamb walls/south/window.start_jamb",
    "walls/south.end walls/south/window.end_jamb",
  ]);
  assert.ok(along[1].rule);
  // Locked to the start of its wall, the door stays there in a wider plan.
  const locked = lock(text, along[0]);
  build(edit(locked, "rect(7m, 4m)", "rect(7.4m, 4m)"));
  const after = select(locked, "walls/south").strings.along;
  assert.equal(after[0].rule.kind, "constrain");
  assert.equal(after[0].distance, 1000);
});

test("a door on the floor has no padlock to the wall top, a window has both", async () => {
  const text = await example("garden_office");
  assert.deepEqual(select(text, "walls/south/door").strings.up, []);
  const window = select(text, "walls/south/window").strings.up;
  assert.deepEqual(ends(window), [
    "walls/south.base walls/south/window.sill",
    "walls/south.top walls/south/window.head",
  ]);
  build(edit(lock(text, window[1]), "to: ground + 3m", "to: ground + 3.1m"));
  // Code can still hold a door by its head, and the drawing shows that.
  const authored = appendRule(
    text,
    'constrain(ref("walls/south").top, ref("walls/south/door").head, distance: -900mm)',
  );
  const { up } = select(authored, "walls/south/door").strings;
  assert.equal(up.length, 1);
  assert.equal(up[0].rule.distance, -0.9);
  // Between a door and a window, the window is the one to move.
  for (const own of ["door", "window"]) {
    const { item, between } = select(text, "walls/south/" + own);
    const pair = between(2, [
      { item: item("walls/south/door"), side: 2 },
      { item: item("walls/south/window"), side: 0 },
    ]);
    assert.equal(pair.second.name, "walls/south/window");
    build(lock(text, pair));
  }
});

const parts = `
g = level("G", 0m)
w = (a, b) -> wall(a, b, 200mm, from: g, to: g + 3m)
p = part(kind: :furniture, body: box(1m, 1m, 1m))
hole = {near: opening(1m, 1m, sill: 1m) |> at(1.5m), far: opening(1m, 1m, sill: 1m) |> at(5m)}
room = join({south: w((0m, 0m), (8m, 0m)), west: w((0m, 5m), (0m, 0m)), east: w((8m, 0m), (8m, 5m))})
assemble(room: room, unit: p |> move(2m, 1m), slope: w((20m, 0m), (26m, 8m)) |> host(hole),
  one: w((0m, 20m), (6m, 20m)), two: w((0m, 24m), (6m, 24m)))
`;
test("parts, free walls and openings in an oblique wall keep their padlocks", () => {
  const unit = select(parts, "unit").strings;
  assert.deepEqual(ends(unit.side0), [
    "room/west.max_x unit.min_x",
    "room/east.min_x unit.max_x",
  ]);
  build(edit(lock(parts, unit.side0[0]), "(8m, ", "(8.5m, "));
  assert.equal(select(parts, "one").strings.across.length, 1);
  const oblique = select(parts, "slope").strings.along;
  assert.equal(oblique.length, 3);
  for (const pair of oblique) build(lock(parts, pair));
});

test("a pin or a lock to a joined wall leaves nothing for a second padlock to move", () => {
  const { side0, side1 } = select(parts, "unit").strings;
  // The far side of the unit is where the first lock puts it.
  const locked = select(lock(parts, side0[0]), "unit").strings;
  assert.deepEqual(
    locked.side0.map((pair) => Boolean(pair.rule)),
    [true],
  );
  assert.equal(locked.side1.length, side1.length);
  const pinned = select(appendRule(parts, 'fix(ref("unit"))'), "unit").strings;
  assert.deepEqual([...pinned.side0, ...pinned.side1], []);
});
