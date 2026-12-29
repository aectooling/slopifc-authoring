// From an object of the model to the numbers of the code that set it.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { EditorState } from "@codemirror/state";
import { history, undo } from "@codemirror/commands";
import {
  asked,
  boxIn,
  elementOf,
  frameOf,
  landmarks,
  read,
} from "./drivers.js";
import { lengthsIn, ordered, put } from "./lengths.js";
import { hold } from "./numbers.js";
import { open } from "./projects.js";
import { typed } from "./typed.js";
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
// What the page finds for the product of that name, as it finds it.
async function found(example, name, edit = (files) => files) {
  const { entry, files } = await open(examples, example);
  const sources = edit(files);
  const products = productsOf({ entry, sources });
  const before = make.measure({ entry, sources });
  const product = products.find((p) => p.name === name);
  const guids = elementOf(products, product.guid).filter((g) => before.has(g));
  const object = { guids, frame: frameOf(before, guids) };
  const build = async (text) => make.measure({ entry, sources: text });
  const answers = [];
  for (const length of ordered(sources, [product.caller, product.source])) {
    const answer = await asked(build, before, sources, object, length);
    if (answer) answers.push(answer);
  }
  const box = boxIn(before, guids, object.frame);
  const all = read(box, object.frame, answers, landmarks(before, guids));
  const say = (d) =>
    `${d.length.text} line ${d.length.row}` +
    (d.others.length ? ` +${d.others.length}` : "");
  return {
    entry,
    sources,
    before,
    guids,
    dimensions: all.dimensions,
    shown: all.dimensions.map(say),
    also: all.also.map((d) => d.length.name),
    drags: [...all.dimensions, ...all.also].filter((d) => d.along).map(say),
    asked: answers.map((a) => a.length.name),
  };
}
const house = "house.slopifc";
const door = "walls/south/door/fill/leaf";

test("a door finds the numbers of its own call", async () => {
  const { shown, also, drags, guids } = await found(house, door);
  assert.equal(guids.length, 2, "the leaf and the frame are one object");
  assert.deepEqual(shown, ["4m line 27", "1m line 27", "2.1m line 27"]);
  assert.deepEqual(drags, ["4m line 27"]);
  // The level moves the door too, and all the rest with it.
  assert.deepEqual(also, ["ground 0m"]);
});

test("a dimension starts from where its number is zero", async () => {
  const { dimensions } = await found(house, door);
  const [[from, to]] = dimensions[0].lines;
  // The model is measured in single precision.
  const near = (a, b) => a.every((v, i) => Math.abs(v - b[i]) < 1e-4);
  assert.ok(near(from, [0, 0, 0]), "the corner where the wall starts");
  assert.ok(near(to, [4, 0, 0]), "the middle of the door, at its foot");
  assert.ok(near(dimensions[0].along, [1, 0, 0]));
});

test("a number that sets other objects too says how many", async () => {
  const { shown, also } = await found(house, "walls/south");
  assert.deepEqual(shown, ["300mm line 7 +3"]);
  // The box of a wall with joined corners is longer than `length`, so that
  // is no dimension of it. An angle never is.
  for (const name of ["length", "pitch", "eaves 2.6m"])
    assert.ok(also.includes(name), name);
});

test("a slab has its thickness and its sides", async () => {
  const { shown } = await found(house, "floor");
  assert.deepEqual(shown, ["200mm line 30", "5m line 6 +5", "8m line 5 +5"]);
});

test("a roof of a library has no dimension, and says what sets it", async () => {
  const { shown, also, drags } = await found(house, "roof/south");
  assert.deepEqual(shown, []);
  assert.deepEqual(drags, []);
  for (const name of ["eaves 2.6m", "cover 250mm", "pitch", "length"])
    assert.ok(also.includes(name), name);
});

test("a computed place is not a dimension", async () => {
  const half = (files) => ({
    ...files,
    [house]: files[house].replace("at(4m)", "at(length / 2)"),
  });
  const { shown, also, drags } = await found(house, door, half);
  assert.deepEqual(shown, ["1m line 27", "2.1m line 27"]);
  assert.deepEqual(drags, []);
  assert.ok(also.includes("length"));
});

test("a grid bay moves the next post, and only sets the one after", async () => {
  const survey = "components/survey.slopifc";
  const b = await found(survey, "front/B");
  assert.ok(b.shown.includes("4m line 3 +7"), b.shown.join());
  assert.deepEqual(b.drags, ["4m line 3 +7"]);
  // The third post goes twice as far as the number.
  const c = await found(survey, "front/C");
  assert.ok(!c.shown.some((d) => d.includes("line 3")), c.shown.join());
  assert.ok(c.also.includes("bay"));
  // The survey check refuses any other depth, so that is never offered.
  const back = await found(survey, "back/B");
  assert.ok(!back.asked.includes("depth"));
  assert.ok(back.asked.includes("bay"));
});

test("a wall at an angle is measured across itself", async () => {
  const { dimensions } = await found("outline.slopifc", "walls/2");
  const thick = dimensions.find((d) => d.length.name === "thick");
  const [from, to] = thick.lines[0];
  const across = to.map((v, i) => v - from[i]);
  assert.ok(Math.abs(Math.hypot(...across) - 0.3) < 1e-4);
  assert.ok(Math.abs(across[0]) > 0.1 && Math.abs(across[1]) > 0.1);
});

test("typing a length changes that one number and moves the object", async () => {
  const { entry, sources, before, dimensions, guids } = await found(
    house,
    door,
  );
  const { length } = dimensions[0];
  const digits = typed("4200", length);
  assert.equal(digits, "4.2");
  const text = put(sources[house], length, digits);
  assert.equal(text, sources[house].replace("at(4m)", "at(4.2m)"));
  const after = make.measure({ entry, sources: { [house]: text } });
  const frame = [
    [1, 0, 0],
    [0, 1, 0],
    [0, 0, 1],
  ];
  const was = boxIn(before, guids, frame),
    now = boxIn(after, guids, frame);
  assert.ok(Math.abs(now.min[0] - was.min[0] - 0.2) < 1e-4);
  assert.ok(Math.abs(now.max[2] - was.max[2]) < 1e-4);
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
