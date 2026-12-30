// From an object of the model to the numbers of the code that set it.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { setTimeout } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { EditorState } from "@codemirror/state";
import { history, undo } from "@codemirror/commands";
import { handling } from "./handles.js";
import { lengthOf, stepDimension } from "./dimension-edit.js";
import { editedParameter, keepClearance, shortfall } from "./recovery.js";
import { located } from "./errors.js";
import { referencesOf, solvedCentres } from "./measured.js";
import { measure, reuseMeasurements } from "./measure.js";
import { frameOf } from "./drivers.js";
import { itemsOf, leading, placing } from "./spans.js";
import { forFile, formula, showHints, solvedHints } from "./solved.js";
import { appendRule, relationship, withoutRule } from "./constraints.js";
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
async function clicked(files, entry, name, lock) {
  const p = { file: entry, active: entry, sources: files, good: files };
  const bytes = make.preview({ entry, sources: files });
  const size = Buffer.from(bytes).readUInt32LE(0);
  const scene = JSON.parse(Buffer.from(bytes, 4, size));
  p.products = scene.products;
  let view, described;
  const editor = editorOf(files[entry]);
  const handles = handling({
    lock,
    describe: (preview, checked) => (described = { preview, checked }),
    async trial(project) {
      const bytes = make.preview(project);
      const size = Buffer.from(bytes).readUInt32LE(0);
      const scene = JSON.parse(Buffer.from(bytes, 4, size));
      return { bytes, scene, products: scene.products };
    },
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
  handles.drawn(p, bytes, scene);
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
    get view() {
      return view;
    },
    get described() {
      return described;
    },
    scene,
    editor,
    p,
    handles,
    mm: (key) => string(key).parts.map((x) => Number(x.text)),
    set: (key) => string(key).parts.map((x) => called(x.number)),
    marks: (key) => string(key).marks.map((m) => m.name),
    drags: view.ways.map((w) => called(w.key)),
    also: view.also.map((a) => a.text),
    // Types in a part and gives what is wrong, or else the text of its file.
    async type(key, i, text) {
      const part = string(key).parts[i];
      const edit = part.plan(text);
      const checked = await edit.check?.();
      const wrong = edit.error ?? checked?.error ?? checked?.apply?.();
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

const glass = "front/view/fill/glass";
const gapOf = (view, text = "1100") =>
  view.strings
    .find((s) => s.key === "along")
    .parts.find((p) => p.text === text);

function positions(entry, text) {
  const bytes = make.preview({ entry, sources: { [entry]: text } });
  const scene = JSON.parse(
    Buffer.from(bytes, 4, Buffer.from(bytes).readUInt32LE(0)),
  );
  const state = EditorState.create({
    doc: text,
    extensions: [history(), solvedHints],
  });
  const results = solvedCentres(scene);
  return { scene, state, results, rows: forFile(state.doc, entry, results) };
}

test("a dimension accepts millimetres, metres and snapped steps without accumulating rounding errors", () => {
  assert.equal(lengthOf("99.5", 1.1), 0.0995);
  assert.equal(lengthOf("12.5", 12), 12.5);
  assert.equal(lengthOf("12,5", 12), 12.5);
  assert.equal(lengthOf("10.5", 9.6), 10.5);
  assert.equal(lengthOf("10.0", 8), 10);
  assert.equal(lengthOf("+0.5", 1.1), 1.6);
  assert.equal(lengthOf("-0,5", 1.1), 0.6);
  assert.equal(lengthOf("+0.5mm", 1.1), 1.1005);
  assert.equal(lengthOf("12.5mm", 12), 0.0125);
  assert.equal(stepDimension("10.5", 10, 1), "10505");
  assert.equal(lengthOf("1.2", 0), 1.2);
  assert.equal(lengthOf("1.2mm", 1.1), 0.0012);
  assert.equal(lengthOf("+550", 5.6002), 6.1502);
  assert.equal(lengthOf("1,1m", 0.05), 1.1);
  assert.equal(stepDimension("1100", 1.1, 1), "1105");
  assert.equal(stepDimension("1.1m", 1.1, 10), "1150");
  assert.equal(stepDimension("1.2", 1.1, -1), "1195");
  assert.equal(stepDimension("0", 1.1, -1), "0");
  assert.equal(stepDimension("bad input", 1.1, 1), undefined);
});

test("cancel restores every measured mark and a checked change uses exactly one undo step", async () => {
  const { entry, files } = await open(examples, "models/garden_office.slopifc");
  const c = await clicked(
    files,
    entry,
    "walls/south/window/fill/glass",
    () => {},
  );
  const part = gapOf(c.view);
  const vertical = () => c.view.strings.find((s) => s.key === "up").centre[0];
  const x = vertical();
  const proposal = part.plan("1650");
  assert.equal(proposal.name, "gap");
  assert.equal(proposal.before, "1100mm");
  assert.equal(proposal.after, "1650mm");
  assert.equal(proposal.check(), proposal.check());
  const checked = await proposal.check();
  const restore = checked.preview();
  assert.deepEqual(c.mm("along"), [1000, 1000, 1650, 1200, 2150]);
  assert.ok(Math.abs(vertical() - x - 0.55) < 1e-6);
  assert.equal(c.editor.state.doc.toString(), files[entry]);
  assert.ok(c.view.preview);
  restore();
  assert.equal(c.view.preview, undefined);
  assert.equal(vertical(), x);
  assert.deepEqual(c.mm("along"), [1000, 1000, 1100, 1200, 2700]);
  assert.equal(part.plan("1100").check, undefined);
  assert.match(part.plan("1999").error, /over 1800mm/);
  assert.equal(part.plan("1999").suggestion, "1800mm");
  const apply = await part.plan("1.25m").check();
  assert.equal(apply.apply(), undefined);
  assert.equal(
    c.editor.state.doc.toString(),
    files[entry].replace("gap = 1100mm", "gap = 1250mm"),
  );
  assert.equal(undo(c.editor), true);
  assert.equal(c.editor.state.doc.toString(), files[entry]);
  assert.equal(undo(c.editor), false);
});

test("small edits across repeated bays and risers keep enough source precision", async () => {
  const entry = "repeats.slopifc";
  for (const [before, end, height, key, wanted, after] of [
    ["bay = 6m", "8 * bay", "3m", "along", "48050", "bay = 6.00625m"],
    ["bay = 6000mm", "8 * bay", "3m", "along", "48010", "bay = 6001.25mm"],
    ["riser = 175mm", "4m", "18 * riser", "up", "3200", "riser = 177.78mm"],
  ]) {
    const source =
      before +
      '\ng = level("G", 0m)\nassemble(w: wall((0m, 0m), (' +
      end +
      ", 0m), 200mm, from: g, to: g + " +
      height +
      "))\n";
    const wall = await clicked({ [entry]: source }, entry, "w");
    const result = await wall.type(key, 0, wanted);
    assert.equal(result, source.replace(before, after));
    assert.deepEqual((await clicked({ [entry]: result }, entry, "w")).mm(key), [
      Number(wanted),
    ]);
  }
});

test("the applied portal bay keeps the requested precision behind a rounded label", async () => {
  const { entry, files } = await open(examples, "models/market_hall.slopifc");
  const source = files[entry]
    .replace("bay = 6m", "bay = 6.944m")
    .replace("entry_bay = 7.5m", "entry_bay = 7.68m");
  const c = await clicked({ ...files, [entry]: source }, entry, "frames/3/B");
  const bay = c.view.strings.find((s) => s.key === "row0").parts[2];
  const checked = await bay.plan("12900mm/2").check();
  assert.equal(checked.after, "6.45m");
  const restore = checked.preview();
  assert.equal(c.mm("row0")[2], 6450);
  assert.equal(bay.explain("12900mm/2").result, 6.45);
  restore();
  assert.equal(checked.apply(), undefined);
  assert.equal(c.editor.state.doc.toString(), source.replace("7.68m", "6.45m"));
  assert.equal(undo(c.editor), true);
  assert.equal(c.editor.state.doc.toString(), source);
});

test("centre locks use exact reference planes far from the model origin", async () => {
  const entry = "site.slopifc";
  for (const origin of ["0m", "60.123m", "150.123m", "1000.123m"]) {
    const source =
      "p = part(kind: :column, body: box(300mm, 300mm, 3m))\nx = " +
      origin +
      "\nassemble(a: p |> move(x, 0m), b: p |> move(x + 2.71m, 0m))\n";
    let distance;
    const c = await clicked({ [entry]: source }, entry, "a", (pair) => {
      distance = pair.distance;
    });
    const part = c.view.strings
      .flatMap((s) => s.parts)
      .find((p) => p.text === "2710");
    await part.lock.run();
    assert.equal(distance, -2710);
  }
});

test("reusing a measurement preserves jambs, frames, grids and missing products", async () => {
  const post = {
    points: new Float64Array([0, 0, 0, 1, 1, 1]),
    frame: [
      [1, 0, 0],
      [0, 1, 0],
      [0, 0, 1],
    ],
  };
  const cut = (x) => ({
    ...post,
    opening: {
      sill: [
        [x, 0, 1],
        [x + 1, 0, 1],
      ],
    },
  });
  const base = new Map([
    ["post", post],
    ["swing", post],
    ["cut", cut(1)],
    ["old", post],
    ["grid", { ...post, grid: "grid A" }],
  ]);
  const after = new Map([
    ["post", structuredClone(post)],
    ["swing", { ...post, frame: [...post.frame].reverse() }],
    ["cut", cut(1.00001)],
    ["new", post],
    ["grid", { ...post, grid: "grid B" }],
  ]);
  const reuse = reuseMeasurements(base);
  await reuse("width+", () => after);
  const again = await reuse("width+", () => assert.fail("rebuilt"));
  assert.deepEqual(again, after);
  assert.equal(again.get("post"), post);
  assert.ok(base.has("old") && !base.has("new"));
  await assert.rejects(reuse("width-", () => Promise.reject(Error("busy"))));
  assert.equal(await reuse("width-", () => base), base);
  const tiny = reuseMeasurements(base, 600);
  await tiny("width+", () => after);
  assert.equal(await tiny("width+", () => base), base);
  let finish;
  const waiting = reuse("in flight", () => new Promise((ok) => (finish = ok)));
  const nextPick = reuse("in flight", () => assert.fail("duplicate build"));
  finish(after);
  assert.equal(await waiting, await nextPick);
});

test("a different pick clears the previous draft even during a source rebuild", async () => {
  const { entry, files } = await open(examples, "models/garden_office.slopifc");
  const c = await clicked(files, entry, door, () => {});
  const next = c.scene.products.find((x) => x.name === "walls/south");
  const checked = await gapOf(c.view).plan("1400").check();
  const restore = checked.preview();
  assert.ok(c.view.preview);
  c.handles.pick(next);
  assert.equal(c.view, undefined);
  restore();
  assert.match(checked.apply(), /changed/);
  for (let i = 0; i < 120 && !c.view; i++) await setTimeout(5);
  assert.ok(c.view && !c.view.preview);
  c.p.sources = { [entry]: files[entry] + "?" };
  c.handles.pick(c.scene.products.find((x) => x.name === door));
  await setTimeout(5);
  assert.equal(c.view, undefined);
});

// Stop a real compiler between probes. Assert on the sequence of replies
// rather than how fast a particular machine can compile a building.
async function paused(example, edit = (source) => source, beforeTrial) {
  const { entry, files } = await open(examples, example + ".slopifc");
  files[entry] = edit(files[entry]);
  const preview = (project) => {
    const bytes = make.preview(project);
    const scene = JSON.parse(
      Buffer.from(bytes, 4, Buffer.from(bytes).readUInt32LE(0)),
    );
    return { bytes, scene, products: scene.products };
  };
  const { scene, bytes, products } = preview({ entry, sources: files });
  const p = {
    file: entry,
    active: entry,
    sources: files,
    good: files,
    products,
  };
  const editor = editorOf(files[entry]);
  let view, pointed, paint, request, accepted;
  const handles = handling({
    where: () => ({ p, editor }),
    show(next) {
      if ("handles" in next) view = next.handles;
      if (view) paint?.resolve(view);
    },
    pointed: (length) => (pointed = length),
    async trial(project) {
      await beforeTrial?.(project);
      return preview(project);
    },
    build(checked) {
      accepted = checked;
    },
    lock() {},
  });
  handles.use([
    (what, project) => {
      const pending = Promise.withResolvers();
      request = () => pending.resolve(make[what](project));
      return pending.promise;
    },
  ]);
  handles.drawn(p, bytes, scene);
  return {
    p,
    editor,
    handles,
    get accepted() {
      return accepted;
    },
    get view() {
      return view;
    },
    get pointed() {
      return pointed;
    },
    pick(name) {
      const product = products.find((x) => x.name === name);
      assert.ok(product, name);
      paint = Promise.withResolvers();
      handles.pick(product);
      return paint.promise;
    },
    async reply() {
      request();
      await setTimeout(0);
    },
  };
}

test("idle preparation never replaces a newer model or holds up a pick", async () => {
  const c = await paused("models/garden_office");
  const late = Promise.withResolvers();
  let calls = 0;
  let action;
  c.handles.use([
    async (what) => {
      action = what;
      calls++;
      return late.promise;
    },
  ]);
  const pending = c.handles.prepare();
  assert.equal(calls, 1);
  assert.equal(action, "prepare");
  const p = c.p;
  p.sources = p.good = {
    ...p.sources,
    [p.file]: p.sources[p.file].replace("gap = 1100mm", "gap = 1250mm"),
  };
  const bytes = make.preview({ entry: p.file, sources: p.good });
  const scene = JSON.parse(
    Buffer.from(bytes, 4, Buffer.from(bytes).readUInt32LE(0)),
  );
  p.products = scene.products;
  c.handles.drawn(p, bytes, scene);
  late.resolve(true);
  await pending;
  const next = Promise.withResolvers();
  c.handles.use([() => next.promise]);
  const preparing = c.handles.prepare();
  const view = await c.pick("walls/south/window/fill/glass");
  const gap = gapOf(view, "1250");
  assert.equal(gap.plan("1300").before, "1250mm");
  next.reject(Error("worker stopped"));
  await preparing;
  assert.equal(gap.plan("1300").after, "1300mm");
  c.handles.leave();
});

test("a slow draft skips superseded values and shares the checked drawing with Enter", async () => {
  const gate = Promise.withResolvers();
  const seen = [];
  const c = await paused(
    "models/garden_office",
    undefined,
    ({ entry, sources }) => {
      seen.push(sources[entry].match(/gap = (\d+)mm/)[1]);
      return gate.promise;
    },
  );
  const gap = gapOf(await c.pick("walls/south/window/fill/glass"));
  const first = gap.plan("1150").check();
  const skipped = gap.plan("1200").check();
  const last = gap.plan("1250");
  const entered = last.check();
  assert.equal(last.check(), entered);
  assert.deepEqual(seen, ["1150"]);
  gate.resolve();
  const checked = await entered;
  assert.deepEqual(seen, ["1150", "1250"]);
  assert.ok((await first).error && (await skipped).error);
  checked.preview();
  const { preview, previewHeader } = c.view;
  assert.ok(previewHeader.products.length);
  assert.equal(checked.apply(), undefined);
  assert.equal(c.accepted.bytes, preview);
  assert.equal(c.accepted.scene, previewHeader);
  assert.deepEqual(c.accepted.base, measure(preview));
  c.handles.leave();
});

test("only the accepted clinic drawing can use its early probe, with a retry on failure", async () => {
  for (const mode of ["accepted", "failed", "changed", "pending"]) {
    const c = await paused("models/clinic");
    const width = (mm) =>
      c.view.strings
        .flatMap((s) => s.parts)
        .find(
          (d) =>
            d.ready &&
            !d.pending &&
            d.text === String(mm) &&
            d.title.startsWith("light "),
        );
    await c.pick("clinic/0/exterior/south/0/fill/glass");
    for (let i = 0; i < 12 && !width(1800); i++) await c.reply();
    assert.ok(width(1800));
    const { p } = c;
    const requests = [];
    const probe = async (what, project) => {
      // Keep unrelated measurements out of the reply sequence.
      if (!project.sources[p.file].includes("win.window(1.86m,"))
        return new Promise(() => {});
      requests.push(project);
      if (mode === "pending") return new Promise(() => {});
      if (mode === "failed" && requests.length === 1)
        throw Error("worker stopped");
      return make[what](project);
    };
    c.handles.use([probe, probe]);
    const checked = await width(1800).plan("1850").check();
    assert.equal(requests.length, 1);
    assert.equal(checked.apply(), undefined);
    const { bytes, scene, base, project } = c.accepted;
    assert.deepEqual(requests[0].original, project.sources);
    p.sources = p.good = { ...project.sources };
    if (mode === "changed") {
      p.sources[p.file] += "\n# Edited before the drawing arrived\n";
      const fresh = make.preview({ entry: p.file, sources: p.sources });
      const header = JSON.parse(
        Buffer.from(fresh, 4, Buffer.from(fresh).readUInt32LE(0)),
      );
      p.products = header.products;
      c.handles.drawn(p, fresh, header);
    } else {
      p.products = scene.products;
      c.handles.drawn(p, bytes, scene, base);
    }
    for (let i = 0; i < 50 && !width(1850); i++) await setTimeout(5);
    const edit = width(1850)?.plan("1900");
    assert.equal(edit?.before, "1.85m", mode);
    if (mode === "pending") {
      assert.match(width(1850).title, /checking what else moves/);
      const checkedAgain = await edit.check();
      assert.equal(checkedAgain.after, "1.9m");
      assert.ok(checkedAgain.residual < 0.00005);
      assert.equal(checkedAgain.apply(), undefined);
      assert.match(c.editor.state.doc.toString(), /win\.window\(1\.9m,/);
      c.handles.leave();
      continue;
    }
    assert.equal(requests.length, mode === "accepted" ? 1 : 2, mode);
    assert.deepEqual(requests.at(-1).original, p.sources);
    c.handles.leave();
  }
});

test("a confirmed width appears while the next probe is still pending", async () => {
  const c = await paused("models/garden_office");
  await c.pick("walls/south/window/fill/glass");
  await c.reply(); // locked gap
  await c.reply(); // window width, batched with the first reply
  await setTimeout(100); // let the 75 ms batch flush without another reply
  const parts = c.view.strings.flatMap((s) => s.parts);
  assert.ok(parts.some((p) => p.ready && p.title?.includes("window_width")));
  c.handles.leave();
});

test("a gap opens before any worker replies, highlights its declaration and still needs a checked edit", async () => {
  const c = await paused("models/garden_office");
  const view = await c.pick("walls/south/window/fill/glass");
  const part = gapOf(view);
  assert.ok(part.ready);
  assert.equal(view.ways.length, 0);
  view.point(part.number);
  const { from, to } = c.pointed;
  assert.equal(c.editor.state.doc.sliceString(from, to), "1100");
  assert.equal(formula(part.explain()), "1.5 + 0.5 + 1.1 + 0.6");
  assert.equal(part.plan("2000").suggestion, "1800mm");
  const checked = await part.plan("1350").check();
  const restore = checked.preview();
  assert.equal(formula(part.explain("1350")), "1.5 + 0.5 + 1.35 + 0.6");
  restore();
  await c.reply();
  assert.equal(gapOf(c.view).number, part.number);
  assert.equal(formula(part.explain("1350")), "1.5 + 0.5 + 1.35 + 0.6");
  assert.equal(checked.apply(), undefined);
  assert.match(c.editor.state.doc.toString(), /gap = 1350mm/);
  assert.ok(undo(c.editor));
  assert.equal(c.editor.state.doc.toString(), c.p.sources[c.p.file]);
});

test("only a traced distance can bypass discovery, preserving its sign and source file", async () => {
  const reverse = (d) => (text) =>
    appendRule(
      text,
      'constrain(ref("front/view").start_jamb, ref("front/entry").end_jamb, distance: ' +
        d +
        ")",
    );
  const negative = await paused("components/pick", reverse("-750mm"));
  const gap = gapOf(await negative.pick(glass), "750");
  assert.equal(gap.plan("900").after, "-900mm");
  const checked = await gap.plan("900").check();
  assert.equal(checked.error, undefined);
  const computed = await paused("components/pick", reverse("-500mm - 250mm"));
  assert.equal(gapOf(await computed.pick(glass), "750").ready, false);
  const zero = await paused("components/pick", reverse("0mm"));
  assert.equal(gapOf(await zero.pick(glass), "0").ready, false);
  const reception = await paused("outpatient/entrance");
  const window = await reception.pick("walls/south/reception/fill/glass");
  const plan = gapOf(window, "600").plan("750");
  assert.equal(plan.file, "dimensions.slopifc");
  assert.equal(plan.external, true);
  assert.equal(plan.name, "entrance_gap");
});

test("an interrupted search restores verified choices and resumes on the outstanding input", async (t) => {
  let now = 0;
  t.mock.method(performance, "now", () => now);
  const c = await paused("models/market_hall");
  const post = "frames/3/B";
  const parts = (view) => view.strings.flatMap((s) => s.parts);
  const initial = await c.pick(post);
  assert.ok(!parts(initial).some((p) => p.ready));
  await c.reply();
  const bay = parts(c.view).find((p) => p.ready);
  assert.ok(bay);
  const plan = bay.plan("+100");
  assert.ok(["hall", "bay", "entry_bay", "aisle"].includes(plan.name));
  assert.equal((await plan.check()).error, undefined);
  const progress = c.view.note;
  assert.match(progress, /Finding inputs.*1 of /);
  for (const other of ["frames/0/B", "frames/1/B", "frames/2/B", "frames/4/B"])
    await c.pick(other);
  const again = await c.pick(post);
  assert.equal(again.note, progress);
  assert.equal(parts(again).find((p) => p.ready).number, bay.number);
  assert.match(bay.plan("+100").error, /changed/);
  now += 100;
  await c.reply();
  now += 100;
  await c.reply();
  assert.ok(parts(c.view).filter((p) => p.ready).length > 1);
  // An automatic pause, in contrast, should stay paused until asked.
  now += 5000;
  await c.reply();
  assert.match(c.view.note, /4 of .* numbers tried/);
  const old = c.view;
  await c.pick("frames/0/B");
  const restored = await c.pick(post);
  assert.equal(restored.note, old.note);
  old.more();
  assert.equal(c.view, restored);
  restored.more();
  assert.match(c.view.note, /Finding inputs.*4 of /);
  assert.equal(c.view.more, undefined);
  now += 100;
  await c.reply();
  assert.match(c.view.note, /Finding inputs.*5 of /);
});

test("a declared gap is confirmed on the first reply and a new selection reuses the measured model", async () => {
  const { entry, files } = await open(examples, "models/garden_office.slopifc");
  const bytes = make.preview({ entry, sources: files });
  const scene = JSON.parse(
    Buffer.from(bytes, 4, Buffer.from(bytes).readUInt32LE(0)),
  );
  const p = {
    file: entry,
    active: entry,
    sources: files,
    good: files,
    products: scene.products,
  };
  let view,
    calls = 0;
  const handles = handling({
    where: () => ({ p }),
    lock() {},
    pointed() {},
    show(next) {
      if ("handles" in next) view = next.handles;
    },
  });
  let resume;
  const pause = new Promise((ok) => (resume = ok));
  handles.use([
    async (what, project) => {
      if (++calls === 2) await pause;
      return make[what](project);
    },
  ]);
  const window = scene.products.find(
    (p) => p.name === "walls/south/window/fill/glass",
  );
  handles.drawn(p, bytes, scene);
  handles.pick(window);
  for (let i = 0; i < 60 && calls < 2; i++) await setTimeout(10);
  assert.equal(calls, 2);
  assert.equal(gapOf(view).plan("1200").name, "gap");
  assert.match(view.note, /Finding inputs/);
  resume();
  for (let i = 0; i < 60 && view.note?.includes("Finding inputs"); i++)
    await setTimeout(10);
  const full = calls;
  assert.ok(full > 2);
  handles.pick();
  handles.pick(window);
  for (let i = 0; i < 60 && !view; i++) await setTimeout(10);
  assert.equal(gapOf(view).plan("1200").name, "gap");
  assert.equal(calls, full);
  // Pick a different object. It needs its own marks and edit choices.
  handles.pick();
  handles.pick(scene.products.find((p) => p.name === door));
  for (
    let i = 0;
    i < 60 && (!view || view.note?.includes("Finding inputs"));
    i++
  )
    await setTimeout(10);
  assert.equal(gapOf(view).plan("1200").name, "gap");
  assert.equal(calls, full);
  handles.drawn(p, bytes, scene);
  for (let i = 0; i < 60 && full === calls; i++) await setTimeout(10);
  assert.ok(calls > full);
});

test("a source edit closes the trial model even when the next build is invalid", async () => {
  const { entry, files } = await open(examples, "components/pick.slopifc");
  const c = await clicked(files, entry, glass, () => {});
  const checked = await gapOf(c.view, "1900").plan("1500").check();
  checked.preview();
  assert.ok(c.view.preview);
  c.p.sources = { ...files, [entry]: files[entry] + "?" };
  c.handles.edited();
  assert.equal(c.view.preview, undefined);
  assert.equal(c.mm("along")[2], 1900);
  assert.match(checked.apply(), /changed/);
});

test("an impossible edit and a late result after deselection cannot write to Code", async () => {
  const { entry, files } = await open(examples, "components/pick.slopifc");
  const c = await clicked(files, entry, glass, () => {});
  const part = gapOf(c.view, "1900");
  const beyond = await part.plan("12m").check();
  assert.ok(beyond.error);
  assert.equal(beyond.apply, undefined);
  const checking = part.plan("1350").check();
  c.handles.leave();
  const result = await checking;
  assert.equal(result.apply, undefined);
  assert.match(result.error, /changed/);
  assert.equal(c.editor.state.doc.toString(), files[entry]);
});

test("editing the far margin preserves a locked gap and both opening widths", async () => {
  const { entry, files } = await open(examples, "models/garden_office.slopifc");
  for (const name of [
    "walls/south/window/fill/glass",
    "walls/south/door/fill/leaf",
  ]) {
    const clickedPart = await clicked(files, entry, name, () => {});
    assert.equal(clickedPart.set("along")[4], "door_centre");
    const edited = await clickedPart.type("along", 4, "2800");
    assert.equal(
      edited,
      files[entry].replace("door_centre = 1.5m", "door_centre = 1.4m"),
    );
    assert.deepEqual(
      (await clicked({ [entry]: edited }, entry, name)).mm("along"),
      [900, 1000, 1100, 1200, 2800],
    );
  }
});

test("directed locks survive zero between jambs and at the wall end", async () => {
  const { entry, files } = await open(examples, "components/pick.slopifc");
  for (const corner of [false, true])
    for (const named of [false, true]) {
      const driver = named ? "signed_gap" : "-750mm";
      const params = named ? "signed_gap = -750mm\n" : "";
      const a = corner
        ? 'ref("front").end, ref("front/view").end_jamb'
        : 'ref("front/view").start_jamb, ref("front/entry").end_jamb';
      const source = appendRule(
        files[entry].replace("door_centre =", params + "door_centre ="),
        "constrain(" + a + ", distance: " + driver + ")",
      );
      const i = corner ? 4 : 2;
      const selected = await clicked(
        { [entry]: source },
        entry,
        glass,
        () => {},
      );
      const touching = await selected.type("along", i, "0");
      const zero = await clicked({ [entry]: touching }, entry, glass, () => {});
      assert.equal(zero.mm("along")[i], 0);
      assert.ok(gapOf(zero.view, "0").lock.locked);
      assert.equal(await zero.type("along", i, "750"), source);
    }
});

test("a centre grip cannot add a second horizontal lock between the same openings", async () => {
  const { entry, files } = await open(examples, "models/garden_office.slopifc");
  const c = await clicked(
    files,
    entry,
    "walls/south/window/fill/glass",
    () => {},
  );
  const along = c.view.strings.find((s) => s.key === "along");
  c.view.turn("along", along.marks[3].id);
  for (let i = 0; i < 50 && !gapOf(c.view, "1700"); i++) await setTimeout(5);
  assert.equal(gapOf(c.view, "1700").lock, undefined);
});

test("a kitchen aisle can be widened from either the room or both worktops", async () => {
  const { entry, files } = await open(examples, "models/galley.slopifc");
  const c = await clicked(files, entry, "sink/top", () => {});
  const aisle = c.view.strings
    .flatMap((s) => s.parts)
    .find((p) => p.minimum?.mm === "1050");
  assert.equal(aisle.text, "1260");
  assert.match(aisle.plan("1000").error, /at least 1050 mm/);
  const suggested = aisle.plan("1000").suggestion;
  assert.equal(suggested, "1050mm");
  assert.equal((await aisle.plan(suggested).check()).error, undefined);
  assert.equal(aisle.plan("1350").name, "width");
  const depth = aisle.variants.find((v) => v.name === "deep").select();
  const plan = depth.plan("1350");
  assert.equal(plan.after, "555mm");
  const checked = await plan.check();
  assert.equal(checked.error, undefined);
  const restore = checked.preview();
  assert.equal(
    c.view.strings.flatMap((s) => s.parts).find((p) => p.minimum?.mm === "1050")
      .text,
    "1350",
  );
  restore();
  assert.equal(c.editor.state.doc.toString(), files[entry]);
  assert.ok(c.view.targets("side1").some((t) => t.name.includes("cook/top")));
  const hob = await clicked(files, entry, "cook/hob");
  const edited = await hob.type("side0", 0, "1500");
  assert.equal(
    edited,
    files[entry].replace("hob_centre = 1.7m", "hob_centre = 1.79m"),
  );
});

test("a change in the number of battens explains an unreachable spacing", async () => {
  const { entry, files } = await open(examples, "outpatient/entrance.slopifc");
  const c = await clicked(files, entry, "canopy/battens/2");
  const part = c.view.strings.find((s) => s.key === "row").parts[1];
  for (const [value, count] of [
    ["234mm", 8],
    ["175mm", 6],
  ]) {
    const blocked = await part.plan(value).check();
    assert.ok(
      blocked.error.includes(`canopy/battens changes from 7 to ${count} parts`),
    );
    assert.match(blocked.error, /spacing becomes .* mm instead of/);
    assert.equal(blocked.apply, undefined);
    assert.equal(c.view.preview, undefined);
    assert.equal(c.editor.state.doc.toString(), files[entry]);
  }
  const feasible = await part.plan("210mm").check();
  const restore = feasible.preview();
  assert.deepEqual(c.mm("row"), Array(6).fill(210));
  restore();
  assert.equal(c.p.active, entry);
});

test("joists cut around a flue keep the edited marks when another member crosses or disappears", async () => {
  const { entry, files } = await open(examples, "fill.slopifc");
  const c = await clicked(files, entry, "joists/joists/2");
  const row = () => c.view.strings.find((s) => s.key === "row");
  const before = c.mm("row");
  const spacing = row().parts[5];
  // A 10 mm increase removes one end of this dimension. A decrease
  // keeps both joists and reveals the true relationship to 'every'.
  assert.equal(spacing.plan("+0.0005m").after, "450.5mm");
  const removed = await spacing.plan("460").check();
  assert.match(removed.error, /removes a measured edge/);
  assert.equal(removed.apply, undefined);
  const wider = await spacing.plan("500").check();
  const cancel = wider.preview();
  assert.equal(row().parts.find((p) => p.key === spacing.key).text, "500");
  assert.ok(c.mm("row").every((x) => x > 0));
  cancel();
  assert.deepEqual(c.mm("row"), before);
  // Editing a different pair can legitimately remove that joist. No
  // witness or label should refer to it in the new layout.
  const start = await row().parts[0].plan("460").check();
  const original = row().marks.map((m) => m.id);
  const restore = start.preview();
  const now = row().marks.map((m) => m.id);
  assert.ok(!now.includes(original[6]));
  assert.ok(c.mm("row").every((x) => x > 0));
  restore();
  assert.equal(start.apply(), undefined);
  const actual = await clicked(
    { ...files, [entry]: c.editor.state.doc.toString() },
    entry,
    "joists/joists/2",
  );
  assert.deepEqual(
    actual.view.strings.find((s) => s.key === "row").marks.map((m) => m.id),
    now,
  );
  assert.equal(undo(c.editor), true);
  assert.equal(c.editor.state.doc.toString(), files[entry]);
});

test("the outpatient gap previews the new centre and edits its imported parameter", async () => {
  const { entry, files } = await open(examples, "outpatient/entrance.slopifc");
  const c = await clicked(
    files,
    entry,
    "walls/south/reception/fill/glass",
    () => {},
  );
  assert.deepEqual(c.mm("along"), [850, 1900, 700, 1500, 600, 2400, 1650]);
  const part = gapOf(c.view, "600");
  assert.ok(part.lock.locked);
  assert.match(part.plan("950").error, /over 900mm/);
  const edit = part.plan("750");
  assert.equal(edit.external, true);
  assert.equal(edit.name, "entrance_gap");
  assert.equal(edit.file, "dimensions.slopifc");
  const checked = await edit.check();
  const restore = checked.preview();
  c.view.describe(undefined, true);
  assert.equal(c.described.checked[0].result.toFixed(1), "6.9");
  assert.equal(c.p.active, entry);
  restore();
  assert.equal(checked.apply(), undefined);
  assert.equal(c.p.active, edit.file);
  assert.equal(
    c.editor.state.doc.toString(),
    files[edit.file].replace("entrance_gap = 600mm", "entrance_gap = 750mm"),
  );
});

test("a staggered cable tray identifies the projected gap to the pipe", async () => {
  const { entry, files } = await open(examples, "plant/plant_void.slopifc");
  const tray = await clicked(files, entry, "power/tray");
  const part = tray.view.strings.flatMap((s) => s.parts).find((p) => p.minimum);
  assert.equal(part.text, "245");
  assert.equal(part.minimum.projected, true);
  assert.equal(part.minimum.axis, "Y");
});

test("a duct elevation has two vertical clearances and no lock that would break the feed", async () => {
  const { entry, files } = await open(examples, "plant/plant_void.slopifc");
  const duct = await clicked(files, entry, "supply/duct/legs/end", () => {});
  const minimums = () =>
    duct.view.strings.flatMap((s) => s.parts).filter((p) => p.minimum);
  assert.ok(minimums().every((p) => !p.minimum.projected));
  assert.deepEqual(
    minimums().map((p) => [p.text, p.minimum.mm]),
    [
      ["320", "200"],
      ["160", "100"],
      ["430", "150"],
    ],
  );
  assert.ok(!duct.view.strings.some((s) => s.parts.some((p) => p.lock)));
  assert.ok(duct.drags.includes("duct_z"));
  assert.ok(duct.view.targets("up").some((t) => t.name.includes("ceiling")));
  const gap = minimums()[1];
  const plan = gap.plan("120");
  assert.equal(plan.name, "duct_z");
  assert.equal(plan.after, "3.19m");
  const checked = await plan.check();
  assert.equal(checked.error, undefined);
  const restore = checked.preview();
  assert.deepEqual(
    minimums().map((p) => p.text),
    ["360", "120", "430"],
  );
  restore();
  assert.match(gap.plan("90").error, /at least 100 mm/);
  const partition = await clicked(files, entry, "walls/partition");
  assert.deepEqual(partition.mm("penetrations"), [1550, 1800, 650]);
  assert.equal(partition.set("penetrations")[1], "opening_width");
});

test("a widened grid bay updates the setting out, never the anonymous origin", async () => {
  const { entry, files } = await open(examples, "models/market_hall.slopifc");
  const column = await clicked(files, entry, "frames/2/B", () => {});
  assert.equal(column.set("row0")[2], "entry_bay");
  assert.equal(column.set("row1")[0], "hall");
  const edited = await column.type("row0", 2, "8000");
  assert.equal(
    edited,
    files[entry].replace("entry_bay = 7.5m", "entry_bay = 8m"),
  );
});

test("a tested clearance repair keeps the requested aisle, can stop early and never lowers the minimum", async () => {
  const { entry, files } = await open(examples, "models/galley.slopifc");
  const original = files[entry];
  const source = original.replace(
    "clear_aisle = 1050mm",
    "clear_aisle = 1500mm",
  );
  const input = editedParameter(files, { [entry]: source });
  const previous = positions(entry, original).scene.constraints;
  let need;
  assert.throws(
    () => positions(entry, source),
    (e) => {
      need = shortfall(located(e.message).message);
      return need?.missing === 240;
    },
  );
  const params = { input, source, need, previous };
  const proposal = await keepClearance(
    params,
    async (text) => positions(entry, text).scene,
    () => true,
  );
  assert.equal(proposal.name, "width");
  assert.equal(proposal.text, source.replace("width = 2.5m", "width = 2.74m"));
  let queries = 0;
  const cancelled = await keepClearance(
    params,
    async (text) => {
      queries++;
      return positions(entry, text).scene;
    },
    () => queries === 0,
  );
  assert.equal(queries, 1);
  assert.equal(cancelled, undefined);
  const weakened = await keepClearance(
    params,
    async () => ({ constraints: previous }),
    () => true,
  );
  assert.equal(weakened, undefined);
});

test("a measured margin previews the following window in Code and keeps its source links", async () => {
  const { entry, files } = await open(examples, "models/garden_office.slopifc");
  const c = await clicked(files, entry, "walls/south/door/fill/leaf", () => {});
  const margin = c.view.strings.find((s) => s.key === "along").parts[0];
  const { state, results } = positions(entry, files[entry]);
  const checked = await margin.plan("1500").check();
  const restore = checked.preview();
  const hints = () => {
    c.view.describe(undefined, true);
    return forFile(state.doc, entry, results, undefined, c.described.checked);
  };
  const [row] = hints();
  assert.equal(formula(row), "2 + 0.5 + 1.1 + 0.6");
  assert.equal(row.result.toFixed(1), "4.2");
  assert.equal(row.draft, true);
  assert.equal(files[entry].slice(row.distance.from, row.distance.to), "1100");
  assert.equal(c.editor.state.doc.toString(), files[entry]);
  restore();
  const [restored] = hints();
  assert.equal(restored.draft, false);
  assert.equal(formula(restored), "1.5 + 0.5 + 1.1 + 0.6");
});

test("Code shows the solved position and terms without editing the fallback value", async () => {
  const { entry, files } = await open(examples, "components/pick.slopifc");
  const source = files[entry].replace("4.5m", "3.7m").replace("1.5m", "2m");
  const rule =
    'constrain(ref("front/entry").end_jamb, ref("front/view").start_jamb, distance: 1100mm)';
  const text = appendRule(source, rule);
  const { rows, state, results } = positions(entry, text);
  assert.equal(rows.length, 1);
  const [row] = rows;
  assert.equal(row.name, "window_centre");
  assert.equal(row.at, state.doc.line(5).to);
  assert.equal(formula(row), "2 + 0.5 + 1.1 + 0.6");
  assert.equal(Math.round(1000 * row.result), 4200);
  assert.equal(row.rule.line, 15);
  assert.deepEqual(forFile(state.doc, "elsewhere.slopifc", results), []);
  const view = editorOf(text);
  view.state = state;
  showHints(view, rows, () => {}, row);
  assert.equal(view.state.field(solvedHints).marks.size, 3);
  assert.equal(text.slice(row.distance.from, row.distance.to), "1100");
  assert.equal(text.slice(row.distance.from, row.distance.end), "1100mm");
  assert.equal(view.state.doc.toString(), text);
  assert.equal(undo(view), false);
  view.dispatch({ changes: { from: 0, insert: "# changed\n" } });
  assert.equal(view.state.field(solvedHints).marks.size, 0);
  assert.deepEqual(positions(entry, source).rows, []);
  // An opening centre calculated from an expression cannot be assigned
  // to a single constituent parameter, even one with the same value.
  const expression = text.replace(
    "W12, window_centre,",
    "W12, window_centre + 0m,",
  );
  assert.deepEqual(positions(entry, expression).rows, []);
});

test("a lock from the far end of a wall subtracts both the gap and half-width", async () => {
  const { entry, files } = await open(examples, "components/pick.slopifc");
  const text = appendRule(
    files[entry],
    'constrain(ref("front").end, ref("front/view").end_jamb, distance: -2700mm)',
  );
  const [window] = positions(entry, text).rows;
  assert.equal(window.name, "window_centre");
  assert.equal(formula(window), "7 − 2.7 − 0.6");
  assert.equal(Math.round(1000 * window.result), 3700);
  assert.equal(text.slice(window.distance.from, window.distance.to), "2700");
  assert.equal(text[window.distance.from - 1], "-");
});

test("only a directly editable gap offers a source selection", async () => {
  const { entry, files } = await open(examples, "components/pick.slopifc");
  const gap = (d) =>
    appendRule(
      files[entry],
      'constrain(ref("front/entry").end_jamb, ref("front/view").start_jamb, distance: ' +
        d +
        ")",
    );
  const source = gap("\n    1.1m");
  const [literal] = positions(entry, source).rows;
  assert.equal(source.slice(literal.distance.from, literal.distance.to), "1.1");
  assert.equal(literal.rule.distance_source.line, 16);
  const [computed] = positions(entry, gap("0.55m + 0.55m")).rows;
  assert.equal(formula(computed), formula(literal));
  assert.equal(computed.distance, undefined);
  assert.equal(computed.rule.distance_source, null);
});

test("both shop windows preview and follow one pier, even from the second dimension", async () => {
  const { entry, files } = await open(examples, "models/bakery.slopifc");
  const source = files[entry];
  const { state, rows } = positions(entry, source);
  const [display, counter] = rows;
  assert.equal(formula(display), "1.6 + 0.6 + 0.6 + 1.1");
  assert.equal(display.rows[2][0], "Measured gap");
  assert.equal(counter.rows[0][0], "Display window centre");
  assert.deepEqual(display.distance, counter.distance);
  assert.equal(source.slice(display.distance.from, display.distance.to), "600");
  const editor = editorOf(source);
  editor.state = state;
  showHints(editor, rows, () => {});
  assert.equal(editor.state.field(solvedHints).marks.size, 3); // two hints, one source
  const selected = await clicked(
    files,
    entry,
    "shop/south/counter/fill/glass",
    () => {},
  );
  const parts = selected.view.strings.find((s) => s.key === "along").parts;
  const results = solvedCentres(selected.scene);
  for (const i of [2, 4]) {
    assert.ok(parts[i].lock.locked);
    const preview = parts[i].explain("750");
    const hints = forFile(state.doc, entry, results, preview).sort(
      (a, b) => a.at - b.at,
    );
    assert.equal(hints.length, 2);
    assert.ok(hints.every((h) => h.active));
    assert.deepEqual(hints.map(formula), [
      "1.6 + 0.6 + 0.75 + 1.1",
      "4.05 + 1.1 + 0.75 + 1.1",
    ]);
  }
  assert.match(await selected.type("along", 4, "900"), /over 850mm/);
  const edited = await selected.type("along", 4, "750");
  assert.equal(edited, source.replace("pier = 600mm", "pier = 750mm"));
  const centres = (s) =>
    positions(entry, s).rows.map((c) => Math.round(c.result * 1000));
  assert.deepEqual(centres(edited), [4050, 7000]);
  assert.deepEqual(
    centres(source.replace("entry_centre = 1.6m", "entry_centre = 2m")),
    [4300, 7100],
  );
  assert.deepEqual(centres(withoutRule(edited, counter.rule)), [4050]);
  assert.equal(
    withoutRule(source.trimEnd() + " # keep", counter.rule),
    undefined,
  );
  assert.equal(
    withoutRule(
      source.replaceAll("distance: pier", "distance: pier * 2"),
      counter.rule,
    ),
    undefined,
  );
});

test("a tilted mast keeps its true diameter when its height changes", async () => {
  const entry = "mast.slopifc";
  const source = `height = 82m
diameter = 2.4m
angle = 180deg - 180deg / 2 + 180deg / 7 * 2
oval = (a, r, z) -> (r * cos(a), (r + 23m) * sin(a), z)
head = oval(angle, 139m, height * (0.68 + 0.32 * sin(2 * 180deg / 7)))
assemble(pole: part(
  kind: :column,
  role: :column,
  body: sweep(circle(diameter), line(oval(angle, 145m, 0m), head))
))
`;
  const pick = (text) => clicked({ [entry]: text }, entry, "pole", () => {});
  const c = await pick(source);
  for (const { key, parts } of c.view.strings) {
    if (!key.startsWith("side")) continue;
    assert.deepEqual(c.set(key), ["diameter"]);
    assert.equal(parts[0].variants, undefined, "height is not a width input");
  }
  const up = c.view.strings.find((s) => s.key === "up");
  const proposal = up.parts[0].plan("+25");
  const checked = await proposal.check();
  assert.equal(checked.error, undefined);
  const restore = checked.preview();
  const trial = c.view.strings.map((s) => [s.along, c.mm(s.key)]);
  restore();
  assert.equal(checked.apply(), undefined);
  const rebuilt = await pick(c.editor.state.doc.toString());
  assert.deepEqual(
    rebuilt.view.strings.map((s) => [s.along, rebuilt.mm(s.key)]),
    trial,
  );
});

test("mirrored fronts share each gap and report each distinct solution once", async () => {
  const { entry, files } = await open(examples, "components/terrace.slopifc");
  const source = files[entry];
  const { rows } = positions(entry, source);
  const bays = rows.filter((r) => r.name === "bay_centre");
  assert.deepEqual(
    bays.map((b) => b.openings),
    [
      ["0/front/bay", "2/front/bay"],
      ["1/front/bay", "3/front/bay"],
    ],
  );
  assert.deepEqual(bays.map(formula), [
    "4.2 − 0.5 − 0.6 − 0.9",
    "1.2 + 0.5 + 0.6 + 0.9",
  ]);
  for (const bay of bays)
    assert.equal(source.slice(bay.distance.from, bay.distance.to), "600");
  for (const side of [0, 1]) {
    const c = await clicked(
      files,
      entry,
      side + "/front/bay/fill/glass",
      () => {},
    );
    assert.equal(
      gapOf(c.view, "1300").lock,
      undefined,
      "margin is already determined",
    );
    assert.equal(gapOf(c.view, "600").lock.locked, true);
    const preview = gapOf(c.view, "600").explain();
    const { state, results } = positions(entry, source);
    const focused = forFile(state.doc, entry, results, preview);
    assert.deepEqual(
      focused.map((c) => c.openings),
      rows.map((c) => c.openings),
    );
    assert.ok(
      focused.some((r) => r.active && r.openings.includes(side + "/front/bay")),
    );
    assert.equal(
      await c.type("along", 2, "835"),
      source.replace("pier = 600mm", "pier = 835mm"),
    );
    assert.equal(undo(c.editor), true);
    assert.equal(c.editor.state.doc.toString(), source);
  }
});

test("a rotated reading room measures from the far corner and keeps its door gap", async () => {
  const { entry, files } = await open(examples, "models/reading_room.slopifc");
  const source = files[entry];
  const { rows } = positions(entry, source);
  const [door, reading] = rows;
  assert.equal(formula(door), "8 − 0.75 − 0.5");
  assert.equal(formula(reading), "6.75 − 0.5 − 0.9 − 1.5");
  assert.equal(source.slice(door.distance.from, door.distance.to), "750");
  assert.equal(source.slice(reading.distance.from, reading.distance.to), "900");
  const selected = await clicked(
    files,
    entry,
    "envelope/south/entry/fill/leaf",
    () => {},
  );
  assert.deepEqual(selected.mm("along"), [2350, 3000, 900, 1000, 750]);
  assert.equal(gapOf(selected.view, "2350").lock, undefined);
  const corner = gapOf(selected.view, "750");
  assert.equal(corner.lock.locked, true);
  const change = corner.explain("1000");
  assert.equal(formula(change), "8 − 1 − 0.5");
  assert.deepEqual(change.related.map(formula), ["6.5 − 0.5 − 0.9 − 1.5"]);
  const edited = await selected.type("along", 4, "1000");
  assert.equal(edited, source.replace("corner = 750mm", "corner = 1000mm"));
  assert.deepEqual(positions(entry, edited).rows.map(formula), [
    formula(change),
    formula(change.related[0]),
  ]);
  const wider = source.replace("frontage = 8m", "frontage = 9m");
  assert.deepEqual(positions(entry, wider).rows.map(formula), [
    "9 − 0.75 − 0.5",
    "7.75 − 0.5 − 0.9 − 1.5",
  ]);
  assert.doesNotMatch(withoutRule(source, door.rule), /distance: -corner/);
});

test("a terminal pin or wall anchor explains the whole chain in either rule order", async () => {
  for (const name of ["bakery", "reading_room"]) {
    const { entry, files } = await open(
      examples,
      "models/" + name + ".slopifc",
    );
    const bakery = name === "bakery";
    const src = bakery
      ? files[entry].replace("pier = 600mm", "pier = 750mm") +
        "  |> fix(second.start_jamb)\n"
      : files[entry].replace("frontage = 8m", "frontage = 9m");
    const reversed = src.replace(
      /(  \|> constrain[^\n]+)\n(  \|> constrain[^\n]+)/,
      "$2\n$1",
    );
    assert.notEqual(reversed, src);
    const hints = (code) =>
      Object.fromEntries(
        positions(entry, code).rows.map((row) => [row.name, formula(row)]),
      );
    assert.deepEqual(
      hints(src),
      bakery
        ? {
            entry_centre: "3.75 − 1.1 − 0.75 − 0.6",
            display_centre: "6.7 − 1.1 − 0.75 − 1.1",
          }
        : {
            door_centre: "9 − 0.75 − 0.5",
            reading_centre: "7.75 − 0.5 − 0.9 − 1.5",
          },
    );
    assert.deepEqual(hints(src), hints(reversed));
  }
});

test("a reverse lock survives a margin edit and can reopen at a multiline zero", async () => {
  const { entry, files } = await open(examples, "components/pick.slopifc");
  for (const distance of ["-1100mm", "-1.1m"]) {
    const text = appendRule(
      files[entry].replace("4.5m", "3.7m"),
      'constrain(ref("front/view").start_jamb, ref("front/entry").end_jamb, distance:\n      ' +
        distance +
        ")",
    );
    const click = (src) =>
      clicked({ [entry]: src }, entry, "front/entry/fill/leaf", () => {});
    const locked = await click(text);
    const part = gapOf(locked.view);
    assert.equal(part.plan("900").name, "Constraint distance");
    assert.equal(
      await locked.type("along", 0, "800"),
      text.replace("3.7m", "3.5m"),
    );
    const touching = await (await click(text)).type("along", 2, "0");
    const zero = await click(touching);
    assert.equal(await zero.type("along", 2, "1100"), text);
  }
});

test("touching jambs keep their lock, edit and units at zero", async () => {
  const { entry, files } = await open(examples, "components/pick.slopifc");
  for (const distance of ["1100mm", "1.1m"]) {
    const text = appendRule(
      files[entry],
      'constrain(ref("front/entry").end_jamb, ref("front/view").start_jamb, distance: ' +
        distance +
        ")",
    );
    const locked = await clicked({ [entry]: text }, entry, glass, () => {});
    const touching = await locked.type("along", 2, "0");
    assert.match(touching, /distance: 0mm?\)/);
    const zero = await clicked({ [entry]: touching }, entry, glass, () => {});
    assert.equal(gapOf(zero.view, "0").lock.locked, true);
    assert.equal(await zero.type("along", 2, "1100"), text);
    assert.equal(withoutRule(text, locked.scene.constraints[0]), files[entry]);
  }
  const legacy = appendRule(
    files[entry],
    'lock("front/view", :min_x, "front/entry", :max_x, offset: 1100mm)',
  );
  assert.equal(
    formula(positions(entry, legacy).rows[0]),
    "1.5 + 0.5 + 1.1 + 0.6",
  );
});

test("a roof cut has no vertical wall lock, and editing a shared input names the source", async () => {
  const { entry, files } = await open(examples, "models/reading_room.slopifc");
  const selected = await clicked(
    files,
    entry,
    "envelope/south/reading/fill/glass",
    () => {},
  );
  assert.ok(
    selected.view.strings
      .find((s) => s.key === "up")
      .parts.every((p) => !p.lock),
  );
  const linked = await found(
    "components/constraints.slopifc",
    "front/near/fill/glass",
  );
  const index = linked.mm("along").indexOf(1400);
  const calc = gapOf(linked.view, "1400").explain("+100");
  assert.equal(calc.name, linked.set("along")[index]);
  assert.match(calc.note, /Line \d+/);
});

test("piped helpers trace both centre and distance to their imported declarations", async () => {
  const { entry, files } = await open(examples, "components/pick.slopifc");
  const dims = "window_centre = 4.5m\ngap = 1100mm\n";
  const source =
    'import "./dims.slopifc" as dims\n' +
    files[entry]
      .replace(
        "window_centre = 4.5m",
        "place_win = x -> win.at_centre(win.W12, x, 900mm)",
      )
      .replace(
        "win.at_centre(win.W12, window_centre, 900mm)",
        "dims.window_centre |> place_win()",
      );
  const rule =
    'constrain(ref("front/entry").end_jamb, ref("front/view").start_jamb, distance: dims.gap)';
  const bytes = Buffer.from(
    make.preview({
      entry,
      sources: { [entry]: appendRule(source, rule), "dims.slopifc": dims },
    }),
  );
  const scene = JSON.parse(bytes.subarray(4, 4 + bytes.readUInt32LE(0)));
  const results = solvedCentres(scene);
  const doc = editorOf(dims).state.doc;
  assert.deepEqual(forFile(doc, entry, results), []);
  const [row] = forFile(doc, "dims.slopifc", results);
  assert.equal(row.name, "window_centre");
  assert.equal(formula(row), "1.5 + 0.5 + 1.1 + 0.6");
  assert.equal(doc.sliceString(row.distance.from, row.distance.end), "1100mm");
});

test("window hoods, shutters and door mechanisms do not change opening dimensions", async () => {
  for (const [name, cases] of [
    [
      "windows",
      [
        ["louvre/sample/light", 2, [750, 2150]],
        ["cross/sample/light", 0, [312.5, 1987.5]],
      ],
    ],
    [
      "doors",
      [
        ["roller/entry/entry", 2, [0, 2310]],
        ["shoji/entry/entry", 0, [460, 2260]],
      ],
    ],
  ]) {
    const { entry, files } = await open(
      examples,
      "models/" + name + ".slopifc",
    );
    const bytes = make.preview({ entry, sources: files });
    const scene = JSON.parse(
      Buffer.from(bytes, 4, Buffer.from(bytes).readUInt32LE(0)),
    );
    const base = measure(bytes);
    const items = itemsOf(scene.products, base, false);
    for (const [path, k, expected] of cases) {
      const item = [...items.values()].find((x) => x.anchor === path);
      const host = leading(item, items);
      const frame = frameOf(base, host.guids);
      const { at } = placing(base, frame);
      const start = at({ item: host, side: 0 }, k);
      const mm = [0, 2].map(
        (side) => Math.round((at({ item, side }, k) - start) * 2000) / 2,
      );
      assert.deepEqual(mm, expected, path);
    }
  }
});

test("a window inside a corridor assembly can follow its neighbour", async () => {
  const { entry, files } = await open(examples, "models/corridor.slopifc");
  const wall = "coleshill/passage/garden";
  const lit = relationship(
    { name: wall + "/a", feature: "end_jamb" },
    { name: wall + "/b", feature: "start_jamb" },
    "constrain",
    1300,
  );
  const code = appendRule(files[entry], lit);
  const bytes = Buffer.from(
    make.preview({ entry, sources: { ...files, [entry]: code } }),
  );
  const scene = JSON.parse(bytes.subarray(4, 4 + bytes.readUInt32LE(0)));
  const refs = referencesOf(scene);
  assert.ok(refs.get(wall).has("start"));
  const a = refs.get(wall + "/a").get("end_jamb").a,
    b = refs.get(wall + "/b").get("start_jamb").a;
  assert.equal(
    Math.round(Math.hypot(...a.map((x, i) => x - b[i])) * 1000),
    1300,
  );
});

test("the garden office keeps its clear opening when either width changes", async () => {
  const { entry, files } = await open(examples, "models/garden_office.slopifc");
  const base = files[entry];
  const moved = base.replace("door_centre = 1.5m", "door_centre = 2m");
  const wide = moved.replace("door_width = 1m", "door_width = 1.2m");
  for (const [code, mm] of [
    [base, 3700],
    [moved, 4200],
    [wide, 4300],
    [wide.replace("window_width = 1.2m", "window_width = 1.6m"), 4500],
  ]) {
    const { rows, scene } = positions(entry, code);
    assert.equal(Math.round(1000 * rows[0].result), mm);
    const refs = referencesOf(scene);
    const left = refs.get("walls/south/door").get("end_jamb").a;
    const right = refs.get("walls/south/window").get("start_jamb").a;
    assert.equal(Math.round(1000 * (right[0] - left[0])), 1100);
    assert.equal(
      code.slice(rows[0].distance.from, rows[0].distance.to),
      "1100",
    );
  }
});

test("a pin on a rotated wall switches the named parameter and the signs in Code", async () => {
  const { entry, files } = await open(examples, "components/jambs.slopifc");
  const [forward] = positions(entry, files[entry]).rows;
  assert.equal(forward.name, "window_centre");
  assert.equal(formula(forward), "1.5 + 0.5 + 0.3 + 0.6");
  const [back] = positions(
    entry,
    files[entry].replace("pin_window = false", "pin_window = true"),
  ).rows;
  assert.equal(back.name, "door_centre");
  assert.equal(formula(back), "4.7 − 0.6 − 0.3 − 0.5");
  assert.equal(Math.round(1000 * back.result), 3300);
});

test("a measured jamb gap explains the actual centre written by an edit", async () => {
  const { entry, files } = await open(examples, "components/pick.slopifc");
  const { view, type } = await clicked(files, entry, glass, () => {});
  const part = gapOf(view, "1900");
  const calc = part.explain("1100");
  assert.equal(calc.name, "window_centre");
  assert.equal(calc.result, 3.7);
  assert.deepEqual(
    calc.rows.map(([name, n]) => [name, Math.round(1000 * n)]),
    [
      ["Door centre", 1500],
      ["Half door width", 500],
      ["Measured gap", 1100],
      ["Half window width", 600],
    ],
  );
  assert.match(calc.note, /line 5/);
  assert.equal(part.explain("oops"), undefined);
  assert.equal(part.explain("1.1m").result, calc.result);
  assert.equal(
    view.strings.find((s) => s.key === "along").parts[1].lock,
    undefined,
  );
  const source = await type("along", 2, "1100");
  assert.match(source, /^window_centre = 3\.7m/m);
  const edited = await clicked({ [entry]: source }, entry, glass);
  assert.equal(Number(gapOf(edited.view).explain().result.toFixed(4)), 3.7);
});

test("picking the door measures back from the window and keeps the window still", async () => {
  const { entry, files } = await open(examples, "components/pick.slopifc");
  files[entry] = files[entry].replace("4.5m", "3.7m");
  let rule;
  const { view } = await clicked(
    files,
    entry,
    "front/entry/fill/leaf",
    async (pair) => {
      rule = relationship(pair.first, pair.second, "constrain", pair.distance);
    },
  );
  const gap = gapOf(view);
  const calc = gap.explain();
  assert.equal(calc.name, "door_centre");
  assert.deepEqual(
    calc.rows.map(([, n]) => Math.round(1000 * n)),
    [3700, -600, -1100, -500],
  );
  await gap.lock.run();
  assert.equal(
    rule,
    'constrain(ref("front/view").start_jamb, ref("front/entry").end_jamb, distance: -1100mm)',
  );
  const next = appendRule(
    files[entry].replace("window_centre = 3.7m", "window_centre = 4m"),
    rule,
  );
  const moved = await clicked({ [entry]: next }, entry, glass);
  const centre = moved.scene.references.find(
    (r) => r.name === "front/entry" && r.feature === "centre",
  );
  assert.equal(Math.round(centre.a[0] * 1000), 1800);
  assert.equal(gapOf(moved.view).text, "1100");
});

test("a padlock uses named jambs, survives rotation, and can be edited or removed", async () => {
  const { entry, files } = await open(examples, "components/pick.slopifc");
  for (const rotation of ["", "  |> place(turn: 150deg)\n"]) {
    const source = files[entry].replace("4.5m", "3.7m") + rotation;
    let next;
    const click = (source, name = glass) =>
      clicked(
        { [entry]: source },
        entry,
        name,
        async ({ first, second, distance, rule }) => {
          next = rule
            ? withoutRule(source, rule)
            : appendRule(
                source,
                relationship(first, second, "constrain", distance),
              );
        },
      );
    const free = await click(source);
    const part = gapOf(free.view);
    assert.equal(part.lock.locked, false);
    assert.equal(part.explain().name, "window_centre");
    await part.lock.run();
    assert.ok(
      next.endsWith(
        '  |> constrain(ref("front/entry").end_jamb, ref("front/view").start_jamb, distance: 1100mm)\n',
      ),
    );
    const locked = await click(next);
    const gap = gapOf(locked.view);
    assert.equal(gap.lock.locked, true);
    assert.match(gap.explain().note, /gap locked on line/);
    assert.equal(Number(gap.explain("1250").result.toFixed(4)), 3.85);
    assert.equal(locked.scene.references.length, free.scene.references.length);
    for (const [i, ref] of free.scene.references.entries()) {
      for (const end of ["a", "b"])
        ref[end].forEach((v, j) =>
          assert.ok(Math.abs(v - locked.scene.references[i][end][j]) < 1e-6),
        );
    }
    const other = await click(next, "front/entry/fill/leaf");
    const reverse = gapOf(other.view);
    assert.equal(reverse.lock.locked, true);
    assert.equal(reverse.explain("1250").name, "Window centre");
    assert.match(await locked.type("along", 2, "1250"), /distance: 1250mm/);
    await reverse.lock.run();
    assert.equal(next, source);
  }
});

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
    const edited = await type(key, i, text);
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
  return (await all.type("side0", 0, text)).split("\n")[0];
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
test("a nonlinear length shows the checked source value and applies one undo step", async () => {
  const entry = "taper.slopifc";
  const source =
    "run = 5m\nassemble(p: part(kind: :beam, body: box(run * (run / 5m), 200mm, 300mm)))";
  const c = await clicked({ [entry]: source }, entry, "p");
  const part = c.view.strings.find((s) => s.key === "along").parts[0];
  const plan = part.plan("6.0");
  const result = await plan.check();
  assert.equal(result.error, undefined);
  assert.equal(plan.reading, "6000 mm");
  assert.notEqual(plan.after, result.after);
  const restore = result.preview();
  assert.deepEqual(c.mm("along"), [6000]);
  const calc = part.explain("6.0");
  assert.equal(calc.result + "m", result.after);
  assert.equal(c.editor.state.doc.toString(), source);
  restore();
  assert.deepEqual(c.mm("along"), [5000]);
  assert.equal(result.apply(), undefined);
  assert.equal(
    c.editor.state.doc.toString(),
    source.replace("5m", result.after),
  );
  assert.equal(undo(c.editor), true);
  assert.equal(c.editor.state.doc.toString(), source);
  const large = await part.plan("9m").check();
  assert.match(large.error, /instead of 9000 mm/);
  assert.equal(large.apply, undefined);
});

test("an almost level beam keeps its true rate and signed coordinates cross zero", async () => {
  const entry = "beam.slopifc";
  const beam =
    "run = 5m\nassemble(p: part(kind: :beam, body: box(run * cos(4deg), 200mm, 300mm)))";
  const c = await clicked({ [entry]: beam }, entry, "p");
  const wider = await c.type("along", 0, "6000");
  assert.match(wider, /^run = 6\.01/);
  const after = await clicked({ [entry]: wider }, entry, "p");
  assert.deepEqual(after.mm("along"), [6000]);
  const wall =
    'g = level("G", 0m)\nw = wall((-4m, 0m), (4m, 0m), 250mm, from: g, to: g + 3m)\nassemble(w: w)';
  const w = await clicked({ [entry]: wall }, entry, "w");
  const edge = w.view.strings.find((s) => s.key === "along").parts[0];
  assert.equal(edge.plan("9000").before, "-4m");
  assert.equal(edge.plan("9000").after, "-5m");
  assert.equal(await w.type("along", 0, "3000"), wall.replace("-4m", "1m"));
  assert.deepEqual(
    lengthsIn(entry, "p = x - 4m\nq = (-4m, 0m)").map((l) => l.text),
    ["4m", "-4m", "0m"],
  );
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
  // The survey allows 1 mm. Try a small step if a normal probe fails.
  assert.deepEqual(b.mm("row1"), [4000]);
  assert.deepEqual(b.set("row1"), ["depth"]);
  assert.match(
    await b.type("row1", 0, "4002"),
    /Survey check: 'A2'.*Only 1 mm/,
  );
  assert.match(await b.type("row1", 0, "4000.5"), /depth = 4\.0005m/);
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
