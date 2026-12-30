// Cold first pick, with the real worker protocol. The scene is on screen
// before the clock starts. No idle preparation or browser paint is timed.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { Worker } from "node:worker_threads";
import { EditorState } from "@codemirror/state";
import { compiling } from "./compile.js";
import { handling } from "./handles.js";
import { open } from "./projects.js";

const root = new URL("../../", import.meta.url);
const examples = fileURLToPath(new URL("examples/", root));
const module = new WebAssembly.Module(
  await readFile(new URL("zig-out/bin/slopifc-compiler.wasm", root)),
);
const edits = process.argv.includes("--edit");
const workerURL = new URL("./worker.js", import.meta.url);

// Give worker.js the same message interface that it has in the browser.
function start(workers) {
  const worker = new Worker(
    `const { parentPort, workerData } = require("node:worker_threads");
     globalThis.onmessage = undefined;
     globalThis.postMessage = (...args) => parentPort.postMessage(...args);
     import(workerData).then(() =>
       parentPort.on("message", data => onmessage({ data }))); `,
    { eval: true, workerData: workerURL.href },
  );
  workers.push(worker);
  worker.on("message", (data) => worker.onmessage({ data }));
  worker.postMessage({ compiler: module });
  return worker;
}

async function pick(model, name, mm) {
  const workers = [];
  try {
    return await timed(workers, model, name, mm);
  } finally {
    await Promise.all(workers.map((worker) => worker.terminate()));
  }
}

async function timed(workers, model, name, mm) {
  const { entry, files } = await open(examples, model + ".slopifc");
  const compile = compiling(() => start(workers));
  const trial = async (project) => {
    const bytes = await compile("redraw", project);
    const data = Buffer.from(bytes);
    const scene = JSON.parse(
      data.toString("utf8", 4, 4 + data.readUInt32LE(0)),
    );
    return { bytes, scene, products: scene.products };
  };
  const { bytes, scene } = await trial({ entry, sources: files });
  const { products } = scene;
  const selected = products.find((p) => p.name === name);
  if (!selected) throw Error("Missing product " + name);
  const p = {
    file: entry,
    active: entry,
    sources: files,
    good: files,
    products,
  };
  const editor = {
    state: EditorState.create({ doc: files[entry] }),
    dispatch(...specs) {
      this.state = this.state.update(...specs).state;
      p.sources = { ...p.sources, [entry]: this.state.doc.toString() };
      handles.edited();
    },
  };
  let ready = Promise.withResolvers();
  let target = mm;
  let shown, begin;
  const elapsed = () => Math.round(performance.now() - begin);
  const handles = handling({
    where: () => ({ p, editor }),
    trial,
    build(checked) {
      assert.deepEqual(checked.project.sources, p.sources);
      p.good = p.sources;
      p.products = checked.scene.products;
      handles.drawn(p, checked.bytes, checked.scene, checked.base);
    },
    show({ handles: view }) {
      if (!view) return;
      shown ??= elapsed();
      const part = view.strings
        .flatMap((s) => s.parts)
        .find((d) => d.ready && !d.pending && d.text === String(target));
      if (part)
        ready.resolve({
          part,
          model,
          mm,
          shown,
          editable: elapsed(),
          source: part.title,
        });
      else if (view.more)
        ready.reject(Error("Search paused before finding " + target + " mm"));
    },
    pointed() {},
    rest() {},
  });
  handles.use(Array.from({ length: 3 }, () => compiling(() => start(workers))));
  handles.drawn(p, bytes, scene);
  const timeout = setTimeout(
    () => ready.reject(Error("Timed out at " + name)),
    30000,
  );
  try {
    begin = performance.now();
    handles.pick(selected);
    const { part, ...times } = await ready.promise;
    if (edits) {
      const edit = part.plan(String(mm + 50));
      if (edit.error) throw Error(edit.error);
      const start = performance.now();
      const checked = await edit.check();
      if (checked.error) throw Error(checked.error);
      times.check = Math.round(performance.now() - start);
      times.after = checked.after;
      times.residualMm = checked.residual * 1000;
      target = mm + 50;
      ready = Promise.withResolvers();
      begin = performance.now();
      const error = checked.apply();
      if (error) throw Error(error);
      const again = await ready.promise;
      assert.equal(again.part.number, part.number);
      times.reedit = again.editable;
    }
    return times;
  } finally {
    clearTimeout(timeout);
    handles.leave();
  }
}

for (const args of [
  ["models/library", "reading/roof/collectors/0/0/0/0/glass", 1120],
  ["office", "levels/0/south/units/17/lower/door/leaf", 2400],
  ...(edits ? [["office", "levels/1/south/units/0/left", 3900]] : []),
  ["models/tower", "flats/0/flats/0/front/0/fill/glass", 1500],
])
  console.log(JSON.stringify(await pick(...args)));
