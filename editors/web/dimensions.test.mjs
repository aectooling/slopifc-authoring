// From an object of the model to the numbers of the code that set it.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { setTimeout } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { EditorState } from "@codemirror/state";
import { history, undo } from "@codemirror/commands";
import { handling } from "./handles.js";
import { lengthsIn, nudged, ordered, written } from "./lengths.js";
import { hold } from "./numbers.js";
import { open } from "./projects.js";
import { compiler } from "./wasm.js";

const examples = fileURLToPath(new URL("../../examples/", import.meta.url));
const make = compiler(
  new WebAssembly.Module(
    await readFile(
      new URL("../../zig-out/bin/slopifc-compiler.wasm", import.meta.url),
    ),
  ),
);
const editorOf = (doc) => {
  const view = {
    state: EditorState.create({ doc, extensions: history() }),
    // A command gives a transaction, a caller what to make one from.
    dispatch: (...specs) =>
      (view.state = (
        specs[0].state ? specs[0] : view.state.update(...specs)
      ).state),
  };
  return view;
};
// Clicks the product of that name, as in the page: each string as its lengths
// in millimetres and, behind each, the number that sets it.
async function clicked(files, entry, name) {
  const p = { file: entry, active: entry, sources: files, good: files };
  const bytes = make.preview({ entry, sources: files });
  const size = Buffer.from(bytes).readUInt32LE(0);
  p.products = JSON.parse(Buffer.from(bytes, 4, size)).products;
  let view;
  const editor = editorOf(files[entry]);
  const handles = handling({
    show: (now) => "handles" in now && (view = now.handles),
    where: () => ({ p, editor }),
    goTo(file) {
      p.active = file;
      editor.state = editorOf(files[file]).state;
    },
    build() {},
    rest() {},
    pointed() {},
  });
  handles.use([async (what, project) => make[what](project)]);
  handles.drawn(p, bytes);
  const product = p.products.find((x) => x.name === name);
  assert.ok(product, name);
  handles.pick(product);
  do {
    view?.more?.();
    await setTimeout(5);
  } while (!view || view.more);
  const lengths = Object.fromEntries(
    Object.entries(files).map(([file, text]) => [file, lengthsIn(file, text)]),
  );
  const called = (key) => {
    const [, file, index] = key?.match(/(.*):(\d+)$/) ?? [];
    return file && lengths[file][index].name;
  };
  const string = (key) => view.strings.find((x) => x.key === key);
  return {
    view,
    mm: (key) => string(key).parts.map((x) => Number(x.text)),
    set: (key) => string(key).parts.map((x) => called(x.number)),
    marks: (key) => string(key).marks.map((m) => m.name),
    drags: view.ways.map((w) => called(w.key)),
    also: view.also.map((a) => a.text),
    // Types in a part and gives what is wrong, or else the text of its file.
    type(key, i, text) {
      const part = string(key).parts[i];
      const wrong = view.type(part.key, text, part.number);
      return wrong ?? editor.state.doc.toString();
    },
  };
}
async function found(example, name, edit = (files) => files) {
  const { entry, files } = await open(examples, example);
  return clicked(edit(files), entry, name);
}
const house = "house.slopifc";
const door = "walls/south/door/fill/leaf";
const survey = "components/survey.slopifc";

test("dimensions and shared drivers stay in the picked layer", async () => {
  const file = "components/orders.slopifc";
  const wall = await found(file, "front");
  const height = (view) => view.strings.find((s) => s.key === "up").parts[0];
  assert.equal(height(wall.view).ready, true);
  assert.deepEqual(height(wall.view).others, []);
  const room = await found(file, "west", (files) => ({
    ...files,
    "orders.slopifc": files["orders.slopifc"].replace(
      "move(0m, 100mm)",
      "move(0m, 500mm)",
    ),
  }));
  assert.deepEqual(room.mm("side1"), [3000]);
  const targets = room.view.targets("side1");
  assert.ok(targets.some((t) => t.name.startsWith("east")));
  assert.ok(targets.every((t) => !t.name.startsWith("front")));
  assert.equal(height(room.view).others.length, 1);
  assert.ok(targets.some((t) => t.id === height(room.view).others[0]));
});

test("a door is measured from end to end of its wall, over each opening", async () => {
  const { mm, set, drags } = await found(house, door);
  assert.deepEqual(mm("along"), [1150, 1600, 900, 1000, 3650]);
  assert.deepEqual(set("along"), [
    "line 28 1.8m",
    "line 28 1.6m",
    "line 27 4m",
    "line 27 1m",
    "line 27 4m",
  ]);
  assert.deepEqual(mm("whole"), [8300]);
  assert.deepEqual(set("whole"), ["length"]);
  assert.deepEqual(mm("up"), [2100, 605]);
  assert.deepEqual(set("up"), ["line 27 2.1m", "line 27 2.1m"]);
  assert.ok(drags.includes("line 27 4m"));
});

test("typing a part changes the number behind it by as much as it takes", async () => {
  const to = async (key, i, text) => {
    const { type } = await found(house, door);
    const edited = type(key, i, text);
    const again = await found(house, door, () => ({ [house]: edited }));
    return [edited, again.mm(key)[i]];
  };
  // From the door to the end of the wall. The code has its middle, from the
  // corner of the outline, which is half a wall away from the end.
  const [text, long] = await to("along", 4, "3500");
  assert.match(text, /at\(4\.15m\)/);
  assert.equal(long, 3500);
  const whole = await to("whole", 0, "9m");
  assert.match(whole[0], /^length = 8\.7m/m);
  assert.equal(whole[1], 9000);
  assert.equal((await to("up", 0, "+100"))[1], 2200);
});

// A model of one box, whose first side is what `width` says.
const boxed = (lines, width) => ({
  "a.slopifc": `${lines}\nassemble(it: part(kind: :column, body: box(${width}, 3m, 4m)))\n`,
});
const typedIn = async (lines, width, text) => {
  const all = await clicked(boxed(lines, width), "a.slopifc", "it");
  return all.type("side0", 0, text).split("\n")[0];
};
test("a part that is typed as it was changes nothing", async () => {
  const line = "width = 95.5mm";
  assert.equal(await typedIn(line, "width", "95.5"), line);
  assert.equal(await typedIn(line, "width", "96.5"), "width = 96.5mm");
  assert.equal(await typedIn("width = 1m", "width", "1.2"), "width = 1.2m");
});
test("a part that is not one to one with its number gets the right one", async () => {
  const line = "width = 1m";
  assert.equal(await typedIn(line, "width * 0.98", "1960"), "width = 2m");
});
test("a negative number and one with little room keep to their limits", async () => {
  const west = "west = -2m in -4m .. -1m";
  assert.equal(
    await typedIn(west, "-west", "3000"),
    "west = -3m in -4m .. -1m",
  );
  assert.match(
    await typedIn(west, "-west", "5000"),
    /west would be -5m, under -4m/,
  );
  const free = "x = -2m in -4m .. 4m";
  // There is no room to try the other number, so it has to be this one.
  const fixed = "\nrest = 3m in 2.9999m .. 3.0001m";
  assert.equal(
    await typedIn(free + fixed, "rest + x", "4000"),
    "x = 1m in -4m .. 4m",
  );
  const [length] = lengthsIn("a", "width = 1m in 0.995m .. 1.005m");
  // As far as the limit, and not past it.
  assert.equal(written(-1.00206, { ...length, least: -1.00206 }), "-1.00206");
  for (const text of [
    "w = 1m in 1m .. 1.001m",
    "w = 1000mm in 1000mm .. 1001mm",
  ])
    assert.ok(nudged(text, lengthsIn("a", text)[0]), text);
  assert.equal(
    nudged("width = 1m in 0.995m .. 1.005m", length).text,
    "width = 1.005m in 0.995m .. 1.005m",
  );
});

test("a wall has its openings, its height and the wall across", async () => {
  const { mm, set, also } = await found(house, "walls/south");
  assert.deepEqual(mm("along"), [1150, 1600, 900, 1000, 3650]);
  assert.deepEqual(mm("up"), [2705]);
  assert.deepEqual(mm("across"), [300, 4700]);
  assert.deepEqual(set("across"), ["thick", "thick"]);
  assert.ok(also.includes("pitch"), "an angle sets it, and is no part");
});

test("windows of another storey are not in the string", async () => {
  const { mm } = await found("farmhouse.slopifc", "walls/2");
  assert.deepEqual(mm("along"), [1100, 1200, 1100, 1200, 1400]);
  assert.deepEqual(mm("whole"), [6000]);
});

test("a slab has its sides and its thickness", async () => {
  const { mm, set } = await found(house, "floor");
  assert.deepEqual(
    [...mm("side0"), ...mm("side1"), ...mm("up")],
    [8000, 5000, 200],
  );
  assert.deepEqual([...set("side0"), ...set("side1")], ["length", "depth"]);
});

test("posts are measured from centre to centre", async () => {
  const b = await found(survey, "front/B");
  assert.deepEqual(b.mm("row0"), [4000, 4000]);
  assert.deepEqual(b.set("row0"), ["bay", "bay"]);
  assert.deepEqual(b.drags, ["bay"]);
  assert.deepEqual(b.mm("up"), [3000]);
  // The survey check refuses any other depth, so that is never offered.
  assert.deepEqual(b.mm("row1"), [4000]);
  assert.deepEqual(b.set("row1"), [undefined]);
  // The third post goes twice as far as the number, which is no way to drag it.
  const c = await found(survey, "front/C");
  assert.deepEqual(c.mm("row0"), [4000, 4000]);
  assert.ok(!c.drags.includes("bay"));
});

test("a post without a neighbour is measured from the grid line", async () => {
  const alone = (files) => {
    const [[file, text]] = Object.entries(files);
    const row = /  A: post .*\n  B: post .*\n  C: post .*\n/;
    assert.match(text, row);
    const two =
      "  A: post |> place((-1m, 0m, 0m)),\n  B: post |> place((4.5m, 0m, 0m))\n";
    return { [file]: text.replace(row, two) };
  };
  const { marks, mm } = await found(survey, "front/B", alone);
  assert.deepEqual(marks("row0"), [
    "front/A, centre",
    "grid A",
    "grid B",
    "front/B, centre",
    "grid C",
  ]);
  assert.deepEqual(mm("row0"), [1000, 4000, 500, 3500]);
});

test("a beam goes from post to post, and to the next beam", async () => {
  const { mm } = await found(survey, "centre");
  assert.deepEqual(mm("along"), [4000]);
  assert.deepEqual(mm("row"), [4000, 4000]);
});

test("furniture is measured to the walls around it", async () => {
  const { mm, marks } = await found(
    "alder/house.slopifc",
    "furniture/down/table",
  );
  assert.deepEqual(mm("side0"), [750, 1600, 3785]);
  assert.equal(marks("side0")[0], "ground/living, edge");
});

test("a grip can go to edges, centres and grid lines, each place once", async () => {
  const { view } = await found(survey, "front/B");
  const all = view.targets("row0");
  const names = all.map((t) => `${t.name} ${t.side}`);
  for (const name of [
    "front/B, edge 0",
    "front/B, centre 1",
    "front/C, edge 2",
    "front/A, centre 1",
  ])
    assert.ok(names.includes(name), name);
  const at = all.map((t) => Math.round(t.at * 200));
  assert.equal(new Set(at).size, at.length);
});

test("the limits themselves are not lengths of the model", () => {
  const text = "wing = 6m in 5m .. 7m\nlong = 16m\n";
  assert.deepEqual(
    lengthsIn("a", text).map((l) => l.text),
    ["6m", "16m"],
  );
});

test("only numbers with a length or an angle are tried", () => {
  const text = `# 3m high\nwall2 = 2m\nname = "4m"\ngrey = rgb(1, 2, 3)\nturn = 35deg\nmass = 2400kg/m3\nn = 1.5\narea = 2m2\nvolume = 40mm3\n`;
  const all = lengthsIn("a", text);
  assert.deepEqual(
    all.map((l) => l.text),
    ["2m", "35deg"],
  );
  assert.deepEqual(
    all.map((l) => l.name),
    ["wall2", "turn"],
  );
  assert.ok(Number.isNaN(all[1].si), "an angle is no length");
});

test("the numbers nearest in the code are tried first", async () => {
  const { files } = await open(examples, house);
  const at = { path: house, line: 27, column: 13 };
  const order = ordered(files, [null, at]).map((l) => l.name);
  assert.deepEqual(order.slice(0, 3), [
    "line 27 1m",
    "line 27 2.1m",
    "line 27 4m",
  ]);
  // `assemble` names `cover`, which names `eaves`.
  assert.ok(order.indexOf("cover 250mm") < order.indexOf("eaves 2.6m"));
});

test("a drag is one step of the history, also on the same number twice", () => {
  const view = editorOf("at(4m)");
  const text = () => view.state.doc.toString();
  const first = hold(view, 3, "4");
  for (const digits of ["4.1", "4.2", "4.25"]) first.put(digits);
  first.end(false);
  assert.equal(text(), "at(4.25m)");
  const second = hold(view, 3, "4.25");
  for (const digits of ["4.3", "5", "5.5"]) second.put(digits);
  second.end(false);
  assert.equal(text(), "at(5.5m)");
  // Let go where it started: nothing to undo.
  const third = hold(view, 3, "5.5");
  third.put("6");
  third.put("5.5");
  third.end(false);
  const cancelled = hold(view, 3, "5.5");
  cancelled.put("7");
  cancelled.end(true);
  assert.equal(text(), "at(5.5m)");
  undo(view);
  assert.equal(text(), "at(4.25m)");
  undo(view);
  assert.equal(text(), "at(4m)");
});
