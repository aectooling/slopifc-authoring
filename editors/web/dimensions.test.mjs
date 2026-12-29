// From an object of the model to the numbers of the code that set it.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { EditorState } from "@codemirror/state";
import { history, undo } from "@codemirror/commands";
import { asked, elementOf, frameOf, sets, wayOf } from "./drivers.js";
import { lengthsIn, ordered, put, written } from "./lengths.js";
import { hold } from "./numbers.js";
import { open } from "./projects.js";
import {
  driverOf,
  itemsOf,
  leading,
  placing,
  sorted,
  stringsOf,
  targets,
} from "./spans.js";
import { compiler } from "./wasm.js";

const examples = fileURLToPath(new URL("../../examples/", import.meta.url));
const make = compiler(
  new WebAssembly.Module(
    await readFile(
      new URL("../../zig-out/bin/slopifc-compiler.wasm", import.meta.url),
    ),
  ),
);
const productsOf = (project) => {
  const bytes = Buffer.from(make.preview(project));
  return JSON.parse(bytes.subarray(4, 4 + bytes.readUInt32LE(0))).products;
};
// What the page finds for the product of that name, as it finds it: each string
// as its lengths in millimetres and, behind each, the number that sets it.
async function found(example, name, edit = (files) => files) {
  const { entry, files } = await open(examples, example);
  const sources = edit(files);
  const products = productsOf({ entry, sources });
  const before = make.measure({ entry, sources });
  const product = products.find((p) => p.name === name);
  const guids = elementOf(products, product.guid).filter((g) => before.has(g));
  const all = itemsOf(products, before);
  const own = [...all.values()].find((i) => i.guids.includes(product.guid));
  own.guids = guids;
  const frame = frameOf(before, leading(own, all).guids);
  const place = placing(before, frame);
  const strings = stringsOf(own, all, place, frame[2][2] > 0.999).map((s) => ({
    ...s,
    marks: sorted(s.marks, s.k, place, own),
  }));
  const items = new Set(strings.flatMap((s) => s.marks.map((m) => m.item)));
  const object = { guids, frame, items: [...items] };
  const build = async (text) => make.measure({ entry, sources: text });
  const answers = [];
  for (const length of ordered(sources, [product.caller, product.source])) {
    length.order = answers.length;
    const answer = await asked(build, before, sources, object, length);
    if (answer) answers.push(answer);
  }
  const parts = Object.fromEntries(
    strings.map(({ key, k, marks }) => [
      key,
      marks.slice(1).map((b, i) => ({
        long: b.at - marks[i].at,
        driver: driverOf(answers, marks[i], b, k, own),
      })),
    ]),
  );
  const mm = (key) => parts[key].map((p) => Math.round(p.long * 1000));
  const set = (key) =>
    parts[key].map(
      ({ driver: d }) =>
        d && `${d.answer.length.name}${d.grows === 1 ? "" : " x" + d.grows}`,
    );
  const drags = answers
    .filter((a) => wayOf(a, frame))
    .map((a) => a.length.name);
  const also = answers.filter(sets).map((a) => a.length.name);
  return {
    entry,
    sources,
    own,
    all,
    place,
    strings,
    parts,
    mm,
    set,
    drags,
    also,
    guids,
    asked: answers.map((a) => a.length.name),
  };
}
const house = "house.slopifc";
const door = "walls/south/door/fill/leaf";
const survey = "components/survey.slopifc";

test("a door is measured from end to end of its wall, over each opening", async () => {
  const { mm, set, drags, guids } = await found(house, door);
  assert.equal(guids.length, 2, "the leaf and the frame are one object");
  assert.deepEqual(mm("along"), [1150, 1600, 900, 1000, 3650]);
  assert.deepEqual(set("along"), [
    "line 28 1.8m",
    "line 28 1.6m",
    "line 27 4m",
    "line 27 1m",
    "line 27 4m x-1",
  ]);
  assert.deepEqual(mm("whole"), [8300]);
  assert.deepEqual(set("whole"), ["length"]);
  assert.deepEqual(mm("up"), [2100, 605]);
  assert.deepEqual(set("up"), ["line 27 2.1m", "line 27 2.1m x-1"]);
  assert.ok(drags.includes("line 27 4m"));
});

test("typing a part changes the number behind it by as much as it takes", async () => {
  const { sources, parts } = await found(house, door);
  const to = async (key, i, long) => {
    const { long: now, driver } = parts[key][i];
    const { length } = driver.answer;
    const digits = written(length.si + (long - now) / driver.grows, length);
    const text = put(sources[house], length, digits);
    const again = await found(house, door, () => ({ [house]: text }));
    return [digits, again.mm(key)[i]];
  };
  // From the door to the end of the wall. The code has its middle, from the
  // corner of the outline, which is half a wall away from the end.
  assert.deepEqual(await to("along", 4, 3.5), ["4.15", 3500]);
  assert.deepEqual(await to("whole", 0, 9), ["8.7", 9000]);
  assert.deepEqual(await to("up", 0, 2.2), ["2.2", 2200]);
});

test("a wall has its openings, its height and the wall across", async () => {
  const { mm, set, also } = await found(house, "walls/south");
  assert.deepEqual(mm("along"), [1150, 1600, 900, 1000, 3650]);
  assert.deepEqual(mm("up"), [2705]);
  assert.deepEqual(mm("across"), [300, 4700]);
  assert.deepEqual(set("across"), ["thick", "thick x-1"]);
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
  assert.ok(!b.asked.includes("depth"));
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
  const { strings, mm } = await found(survey, "front/B", alone);
  const { marks } = strings.find((s) => s.key === "row0");
  assert.deepEqual(
    marks.map((m) => m.item.name),
    ["front/A", "grid A", "grid B", "front/B", "grid C"],
  );
  assert.deepEqual(mm("row0"), [1000, 4000, 500, 3500]);
});

test("a beam goes from post to post, and to the next beam", async () => {
  const { mm } = await found(survey, "centre");
  assert.deepEqual(mm("along"), [4000]);
  assert.deepEqual(mm("row"), [4000, 4000]);
});

test("furniture is measured to the walls around it", async () => {
  const { mm, strings } = await found(
    "alder/house.slopifc",
    "furniture/down/table",
  );
  assert.deepEqual(mm("side0"), [750, 1600, 3785]);
  const { marks } = strings.find((s) => s.key === "side0");
  assert.equal(marks[0].item.name, "ground/living");
});

test("a grip can go to edges, centres and grid lines, each place once", async () => {
  const { own, all, place } = await found(survey, "front/B");
  const names = targets(own, all, 0, place).map(
    (t) => `${t.item.name} ${t.side}`,
  );
  for (const name of ["front/B 0", "front/B 1", "front/C 2", "front/A 1"])
    assert.ok(names.includes(name), name);
  const at = targets(own, all, 0, place).map((t) => Math.round(t.at * 200));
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
  const text = `# 3m high\nwall2 = 2m\nname = "4m"\ngrey = rgb(1, 2, 3)\nturn = 35deg\nmass = 2400kg/m3\nn = 1.5\n`;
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
  const view = {
    state: EditorState.create({ doc: "at(4m)", extensions: history() }),
    // A command gives a transaction, a caller what to make one from.
    dispatch: (...specs) =>
      (view.state = (
        specs[0].state ? specs[0] : view.state.update(...specs)
      ).state),
  };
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
