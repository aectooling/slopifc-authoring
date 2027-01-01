import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { unzipSync } from "fflate";
import { fileFor, starterWithIdentity } from "./delivery.js";
import { execFileSync, fork } from "node:child_process";
import { once } from "node:events";
import {
  chmod,
  mkdir,
  mkdtemp,
  readFile,
  readdir,
  realpath,
  rm,
  symlink,
  writeFile,
} from "node:fs/promises";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { EditorState } from "@codemirror/state";
import { history, undo, redo } from "@codemirror/commands";
import { describe, isEntry, startOf } from "./projects.js";
import {
  acceptDisk,
  dropDraft,
  isRecoveryCopy,
  keepDraft,
  merge,
  recordEdit,
  readDraft,
  recoverEntry,
} from "./drafts.js";
import { preflight, saveFiles } from "./folder.js";
import { change, located, numberBefore } from "./errors.js";
import {
  applied,
  changesOf,
  languageServer,
  offsetOf,
  respaced,
} from "./language.js";
import { alternatives } from "./alternatives.js";
import {
  appendRule,
  expression,
  relationship,
  withoutRule,
} from "./constraints.js";
import { draftRecovery, editedParameter, nearby } from "./recovery.js";
import { snapshot, applyOption } from "./options.js";
import { importsOf, withImports } from "./imports.js";
import { useCopy } from "./library.js";
import { finds, linkTo, placeIn, plain, shelvesOf } from "./navigation.js";
import { limitsFor, parameters } from "./parameters.js";
import { setStep, snapped, steps } from "./snap.js";
import { nudged, typed } from "./typed.js";
import { compiling } from "./compile.js";
import { compiler, wasm } from "./wasm.js";
import "./dimensions.test.mjs";
import "./fields.test.mjs";
import "./measure-cache.test.mjs";
import "./probes.test.mjs";
import "./redraw.test.mjs";
import "./unlock.test.mjs";
import "./linked-edits.test.mjs";
import "./mobility.test.mjs";

const work = fileURLToPath(new URL("../../.build/", import.meta.url));
let server, origin, folder, outside;
before(async () => {
  await mkdir(work, { recursive: true });
  outside = await mkdtemp(join(work, "test-"));
  folder = join(outside, "models");
  await mkdir(join(folder, "lib"), { recursive: true });
  await writeFile(join(outside, "secret.slopifc"), "width = 1m\n");
  await writeFile(join(folder, "lib/sizes.slopifc"), "# Sizes\nheight = 3m\n");
  await writeFile(
    join(folder, "frame.slopifc"),
    `# Garden frame. Two posts.\r\nimport "./lib/sizes.slopifc" as s\r\npost = part("Post", kind: :member, role: :post, material: "Steel", body: rectangle(200mm, 200mm) |> extrude(s.height))\r\nassemble(a: post |> place((0m, 0m, 0m)))\r\n`,
  );
  // A directory link needs no special rights on Windows.
  await symlink(outside, join(folder, "up"), "junction");
  folder = await realpath(folder);
  [server, origin] = await start(folder);
});
async function start(folder) {
  const server = fork(new URL("./server.mjs", import.meta.url), [folder], {
    env: { ...process.env, SLOPIFC_PORT: "0" },
    windowsHide: true,
  });
  const [origin] = await once(server, "message", {
    signal: AbortSignal.timeout(10000),
  });
  return [server, origin];
}
async function stop(server) {
  if (!server?.connected) return;
  const end = once(server, "exit");
  server.disconnect();
  await end;
}
const post = (action, body, headers = {}, to = origin) =>
  fetch(to + "/" + action, {
    method: "POST",
    // These tests compile in this thread. A large synchronous WASM build
    // can outlast the test server's idle socket timeout between requests.
    headers: {
      "Content-Type": "application/json",
      Origin: to,
      Connection: "close",
      ...headers,
    },
    body: JSON.stringify({ folder, ...body }),
  });
async function ok(action, body) {
  const response = await post(action, body);
  if (!response.ok) assert.fail(await response.text());
  return response;
}
async function refused(status, action, body, headers) {
  const response = await post(action, body, headers);
  assert.equal(response.status, status, action + " " + JSON.stringify(body));
  return response.json();
}
const open = async (project) => (await ok("open", { project })).json();
const moduleOf = async (name) =>
  new WebAssembly.Module(
    await readFile(new URL("../../zig-out/bin/" + name, import.meta.url)),
  );
const make = compiler(await moduleOf("slopifc-compiler.wasm"));
async function scene(project, edit = (files) => files) {
  const { entry, files } = await open(project);
  const bytes = Buffer.from(make.preview({ entry, sources: edit(files) }));
  return JSON.parse(bytes.subarray(4, 4 + bytes.readUInt32LE(0)));
}
const wrong = (project) => {
  try {
    make.preview(project);
  } catch (e) {
    return e.message;
  }
  assert.fail("The model builds");
};
const mine = { from: "folder", entry: "frame.slopifc" };
const fresh = { from: "new", entry: "untitled.slopifc" };
const alder = { from: "examples", entry: "alder/house.slopifc" };
const sizes = "lib/sizes.slopifc";
const onDisk = (file) => readFile(join(folder, file), "utf8");

test("every example found in the folder builds, and points into its own files", async () => {
  const { examples, library } = await (await ok("list", {})).json();
  assert(examples.length > 5);
  for (const { entry, title } of examples) {
    assert(title);
    const project = { from: "examples", entry };
    const { files } = await open(project);
    const { products } = await scene(project);
    assert(products.length > 0, entry);
    for (const { source } of products)
      if (source) assert(source.path in { ...files, ...library }, entry);
  }
});
test("space-only previews have geometry, sources and same-storey overlap areas", async () => {
  const source = `g = level("Ground", 0m)
r = name -> space(rect(4m,3m), name, from: g, to: g + 3m)
assemble(a: r("Study"), b: r("Office") |> move(3m, 0m))`;
  const frame = await scene(fresh, () => ({ [fresh.entry]: source }));
  assert(frame.meshes.length > 0);
  assert.deepEqual(
    frame.rooms.map((room) => room.area),
    [12, 12],
  );
  const [{ first, second, area }] = frame.overlaps;
  assert.equal(area, 3);
  assert.equal(frame.products[first].name, "a");
  assert.equal(frame.products[second].name, "b");
  assert.equal(frame.products[first].source.path, fresh.entry);
  const { overlaps } = make.download({
    format: "schedule",
    entry: fresh.entry,
    sources: { [fresh.entry]: source },
  });
  assert.equal(overlaps, 1);
});
test("examples/library.json gives every example one place", async () => {
  const { examples, catalogue } = await (await ok("list", {})).json();
  const places = Object.values(catalogue).flatMap((groups) =>
    Object.values(groups).flatMap((entries) => Object.entries(entries)),
  );
  // An example missing on the left has to be added to that file.
  assert.deepEqual(
    places.map(([path]) => path + ".slopifc").sort(),
    examples.map(({ entry }) => entry).sort(),
  );
  const disciplines =
    /^(architecture|civil|interior|landscape|services|structure)$/;
  for (const [path, tags] of places)
    if (path.startsWith("fundamentals/")) assert.equal(tags, "", path);
    else for (const tag of tags.split(", ")) assert.match(tag, disciplines);
  const [{ title, groups }] = shelvesOf(catalogue, examples);
  assert.equal(title, "Fundamentals");
  assert.equal(groups[0].items[0].title, "Part");
  // One idea in a few lines, and a title with one sentence that fits the pane.
  for (const { items } of groups)
    for (const { entry, about } of items) {
      const { files } = await open({ from: "examples", entry });
      const lines = files[entry.split("/").at(-1)].split("\n");
      assert(about && lines[0].length <= 80, entry);
      assert(lines.length <= 25, entry);
    }
});
test("an address leads to a model and a file of it", () => {
  for (const [key, file] of [
    ["examples/alder/house.slopifc", "lib/walls.slopifc"],
    ["folder/50% café, a b#1.slopifc", "std:roofs"],
    ["new/untitled.slopifc", undefined],
  ]) {
    const [from, ...entry] = key.split("/");
    const place = { from, entry: entry.join("/"), file };
    assert.deepEqual(placeIn(linkTo(key, file)), place);
  }
  for (const address of ["", "#", "#examples", "#examples/%"])
    assert.equal(placeIn(address), null);
});
test("a comma in the name of a model does not end it", () => {
  const entry = "a/front.slopifc,old.slopifc";
  for (const file of ["lib/b,c.slopifc", undefined])
    assert.deepEqual(placeIn(linkTo("folder/" + entry, file)), {
      from: "folder",
      entry,
      file,
    });
});

test("a text names the files it imports as the project does", () => {
  const text = String.raw`import "../lib/a.slopifc" as a
import ".\/b.slopifc" as b
import "std:roofs" as r
import "C:/c.slopifc" as c
# import "d.slopifc" as d
`;
  assert.deepEqual(importsOf(text, "parts/x.slopifc"), [
    "lib/a.slopifc",
    "parts/b.slopifc",
  ]);
  assert.deepEqual(importsOf(text, "x.slopifc")[0], "../lib/a.slopifc");
});

test("a file that is gone from the disk is kept only if it has unsaved text", () => {
  const p = { sources: {}, was: {}, stamps: {}, states: {} };
  merge(p, {}, { files: { a: "1", b: "2", c: "3" } });
  p.sources.b = "2 and more";
  merge(p, {}, { files: { a: "1" } });
  assert.deepEqual(p.sources, { a: "1", b: "2 and more" });
  assert.deepEqual(p.was, { a: "1", b: null });
});

test("a search takes every word, whatever the accents", () => {
  const text = plain("Façades. Six fronts from Athena Nike");
  assert(finds("facade", text) && finds("ATHENA  six", text));
  assert(!finds("facade seven", text));
});
test("an entry ends in an expression and a library does not", () => {
  assert(isEntry('import "./a.slopifc" as a\nx = 1m\nassemble(\n  a: x)\n'));
  assert(isEntry("x = 1m\nassemble(a: x)\n  |> project(b)"));
  assert(
    !isEntry('import "./a.slopifc" as a\nf = (x) -> do\n  y = x\n  y\nend\n'),
  );
  assert(
    !isEntry(
      'table = {\n  a: "assemble(",\n}\nlong =\n  1m +\n  2m # assemble(\n',
    ),
  );
  assert(!isEntry("# only words\n"));
  assert.deepEqual(
    describe("# Garden frame, 1.5 m. Two posts.\nx = 1", "a.slopifc"),
    {
      title: "Garden frame, 1.5 m",
      about: "Two posts",
    },
  );
  assert.equal(
    describe("x = 1\n# later", "tall-frame.slopifc").title,
    "Tall frame",
  );
});
test("numbers and switches are the plain lines at the margin of a file", () => {
  const text = `# storeys = 1
storeys = 20 in 4 .. 40  # Including the podium.
west=-1.85m
skin = 7850kg/m3\r
garage = true
sum = 2 + 3
wrong = 5m in 4 .. 40
label = "x = 1"
f = a -> do
  inner = 5
  inner
end
x == 3`;
  const found = parameters(text);
  assert.deepEqual(
    found.map((p) => [p.name, text.slice(p.from, p.to), p.unit ?? p.on]),
    [
      ["storeys", "20", ""],
      ["west", "-1.85", "m"],
      ["skin", "7850", "kg/m3"],
      ["garage", "true", true],
    ],
  );
  const { low, high } = found[0].limits;
  assert.deepEqual([low, high], [4, 40]);
  assert.deepEqual(
    found.slice(0, 3).map((p) => text.slice(p.from, p.end)),
    ["20 in 4 .. 40", "-1.85m", "7850kg/m3"],
  );
  assert.equal(found[0].note, "Including the podium.");
});
test("export and preview share pending imports and keep their own edits", async () => {
  const entry = "frame.slopifc";
  const file = "lib/sizes.slopifc";
  const edit = 'import "./lib/sizes.slopifc" as sizes\n';
  const p = {
    from: "folder",
    entry,
    sources: { [entry]: edit },
    was: {},
    stamps: {},
  };
  let reads = 0,
    updates = 0;
  const load = () =>
    withImports(
      p,
      async (project, also) => {
        reads++;
        assert.deepEqual(project, { from: "folder", entry });
        assert.deepEqual(also, [file]);
        return {
          files: { [file]: "height = 3m", [entry]: "# saved" },
          stamps: { [file]: 7 },
        };
      },
      () => updates++,
    );
  const preview = load();
  p.sources[entry] += "h = sizes.height";
  const download = load();
  assert.deepEqual(await preview, { [entry]: edit, [file]: "height = 3m" });
  assert.deepEqual(await download, {
    [entry]: edit + "h = sizes.height",
    [file]: "height = 3m",
  });
  assert.equal(reads, 1);
  assert.equal(updates, 1);
  assert.equal(p.stamps[file], 7);
});
test("a box takes a number as it is typed, another unit and a sum", () => {
  const read = (now, text) => typed(text, parameters("x = " + now)[0]);
  const reads = (now, cases) => {
    for (const [text, digits] of Object.entries(cases))
      assert.equal(read(now, text), digits, `${text} over ${now}`);
  };
  reads("2.7m", {
    3: "3",
    "2.70": "2.70",
    ".5": "0.5",
    "3,2": "3.2",
    "2.8 m": "2.8",
    "2800mm": "2.8",
    "+100mm": "2.8",
    "-100mm": "2.6",
    "*2": "5.4",
    "/2": "1.35",
    "8/3": "2.667",
    "(1 + 2) * 1.5m": "4.5",
    "(6m / 2m) * 4m": "12",
    "/2m": null,
    "2 - -1": "3",
    // As on a drawing, unless it is long already or has its unit.
    4200: "4.2",
    900: "0.9",
    "120m": "120",
  });
  reads("80m", { 120: "120", "+50": "130" });
  for (const text of ["", "abc", "2.7deg", "8/", "2m*2m", "8/2m", "1 2", "1/0"])
    assert.equal(read("2.7m", text), null, text);
  reads("300mm", { "0.35m": "350", "+5cm": "350", 250.5: "250.5" });
  reads("1m2", {
    "500000mm2": "0.5",
    "2m * 1500mm": "3",
    "8m3 / 2m": "4",
    "*3": "3",
    "*3m2": null,
    "+500000mm2": "1.5",
    "2m + 1m2": null,
    "4mm3": null,
  });
  reads("2mm2", { "2m2": "2000000", "2m * 15mm": "30000" });
  reads("0.0000001m2", { "*2": "0.0000002" });
  reads("1", {
    "6m / 2m": "3",
    "12m2 / 4000000mm2": "3",
    "6m3 / 2m3": "3",
    "2m": null,
    "6m / 2m2": null,
  });
  reads("1m3", { "1mm3": "0.000000001", "6m * 3m * 300mm": "5.4" });
  reads("1mm3", { "2m2 * 500mm": "1000000000" });
  reads("35deg", {
    "40deg": "40",
    "+2.5": "37.5",
    "2deg * 4deg / 2deg": null,
  });
  // A minus takes away, unless the number may be negative itself.
  reads("-2m", { "-3": "-3", "+1": "-1", "-0": "0" });
  reads("1m in -4m .. 4m", { "-2": "-2" });
  reads("8m", { "8m/3": "2.667", "8m / 3": "2.667" });
  assert.deepEqual(parameters("x = 8m/3"), []);
  reads("2.0", { 3: "3.0", "/2": "1.0" });
  reads("20", { 7: "7", "+1": "21" });
});
test("+100 and -200 on a card in metres are millimetres, as 900 is", () => {
  const reads = (now, cases) => {
    const [p] = parameters("x = " + now);
    for (const [text, digits] of Object.entries(cases))
      assert.equal(typed(text, p), digits, `${text} over ${now}`);
  };
  reads("1.5m", {
    900: "0.9",
    "+100": "1.6",
    "-200": "1.3",
    "+ 100": "1.6",
    "- 200": "1.3",
    "+1200": "2.7",
    // Fewer digits, a decimal or a unit say what they are.
    "+1": "2.5",
    "+10": "11.5",
    "+0.1": "1.6",
    "+100.0": "101.5",
    "+100m": "101.5",
    "-200mm": "1.3",
    "+20cm": "1.7",
    // A factor is no length, and a sum is read as it is written.
    "*100": "150",
    "/100": "0.015",
    "+100mm*2": "1.7",
    "+(1m + 200mm)/2": "2.1",
  });
  reads("80m", { "+100": "180", "-200": "-120" });
  // Where a number may be negative, a minus writes a new one.
  reads("-2m", { "-200": "-0.2", "+100": "-1.9" });
  reads("1m in -4m .. 4m", { "-200": "-0.2", "+100": "1.1" });
  reads("1m in 0m .. 4m", { "-200": "0.8" });
  // Only metres have a shorthand.
  reads("300mm", { "+100": "400", "-200": "100" });
  reads("2m2", { "+100": "102" });
  reads("210GPa", { "+100": "310", "-200": "10" });
  reads("20", { "+100": "120" });
});
test("a box takes every unit of the same dimension that the language has", async () => {
  const read = (now, text) => typed(text, parameters("x = " + now)[0]);
  const source = await readFile(
    new URL("../../zig/units.zig", import.meta.url),
    "utf8",
  );
  const units = Array.from(
    source.matchAll(
      /\.suffix = "([^"]+)", \.dimension = \.(\w+)(?:, \.scale = ([\d.e-]+))?/g,
    ),
    ([, suffix, dimension, scale = "1"]) => ({
      suffix,
      dimension,
      scale: Number(scale),
    }),
  );
  assert(units.length >= 16);
  for (const card of units)
    for (const own of units) {
      const digits = read("3" + card.suffix, "2" + own.suffix);
      const name = `${own.suffix} over ${card.suffix}`;
      if (own.dimension !== card.dimension) assert.equal(digits, null, name);
      else {
        const wanted = (2 * own.scale) / card.scale;
        assert(Math.abs(digits / wanted - 1) < 1e-9, `${name}: ${digits}`);
      }
    }
  for (const [now, text, digits] of [
    ["210GPa", "500MPa", "0.5"],
    ["210GPa", "+500MPa", "210.5"],
    ["210GPa", "-500 MPa", "209.5"],
    ["210GPa", "(1GPa + 500MPa) * 2", "3"],
    ["210GPa", "1000MPa / 3", "0.333"],
    ["210GPa", "200/3", "66.667"],
    ["210GPa", "355.5Pa", "0.0000003555"],
    ["355MPa", "1.1GPa", "1100"],
    ["2kPa", "1000Pa", "1"],
    ["7.85g/cm3", "2500kg/m3", "2.5"],
    ["7850kg/m3", "2.5g/cm3", "2500"],
    ["470J/kgK", "+0.5kJ/kgK", "970"],
    ["210GPa", "500kg/m3", null],
    ["210GPa", "500mm", null],
    ["210GPa", "2GPa * 3GPa", null],
    ["210GPa", "2GPa / 500MPa", null],
    ["2.7m", "5Pa", null],
    ["50W/mK", "470J/kgK", null],
    ["20", "500MPa", null],
    ["210GPa", "5constructor", null],
  ])
    assert.equal(read(now, text), digits, `${text} over ${now}`);
});
test("an arrow key moves the last decimal that is written", () => {
  const up = (digits, count) => nudged({ digits, value: +digits }, count);
  assert.equal(up("2.7", 1), "2.8");
  assert.equal(up("2.70", 1), "2.71");
  assert.equal(up("0.1", -1), "0.0");
  assert.equal(up("8", 10), "18");
});
test("a dragged number stops at multiples of its step", () => {
  const drag = (text, count) => {
    const [{ digits, value, unit, limits }] = parameters("x = " + text);
    const { low: least = -Infinity, high: most = Infinity } = limits ?? {};
    return snapped({ digits, value, unit, least, most }, count);
  };
  assert.equal(drag("312mm", 0), "312");
  assert.equal(drag("312mm", 1), "315");
  assert.equal(drag("312mm", -1), "310");
  assert.equal(drag("315mm", 1), "320");
  assert.equal(drag("4m", 1), "4.05");
  assert.equal(drag("4m", 20), "5");
  assert.equal(drag("2.70m", 2), "2.80");
  assert.equal(drag("40deg", -3), "37");
  assert.equal(drag("0.000000001m3", 1), "0.000000002");
  assert.equal(drag("0.0000001m2", 1), "0.0000002");
  assert.equal(drag("0.0000000001m3", -1), "0.0000000000");
  assert.equal(drag("1m2 in 0.0000001m2 .. 2m2", -2), "0.0000001");
  assert.equal(drag("0.000001m2 in 0m2 .. 0.0000015m2", 1), "0.0000015");
  assert.equal(drag("2.00 in 0.0 .. 3.0", 500), "3.00");
  assert.equal(drag("0.05m", -1), "0.00");
  assert.equal(drag("20", 2), "22");
  assert.equal(drag("2.0", 1), "2.1");
  assert.equal(drag("20 in 4 .. 21", 5), "21");
  setStep("mm", "12,5");
  assert.equal(drag("312mm", 1), "312.5");
  setStep("mm", "0");
  assert.equal(steps.mm, 5);
});
test("a number without limits has some to start from", () => {
  const limits = (text) =>
    Object.values(limitsFor(parameters("x = " + text)[0])).join(" ");
  assert.equal(limits("20"), "10 40");
  assert.equal(limits("11m"), "5 22");
  assert.equal(limits("317mm"), "140 640");
  assert.equal(limits("60deg"), "30 90");
  assert.equal(limits("-2m"), "-4 -1");
  for (const unit of ["", "mm", "deg"])
    assert.equal(limits("-1" + unit), "-2 0");
  assert.equal(limits("2.0"), "1.0 4.0");
  assert.equal(limits("0m"), "0 10");
  assert.equal(limits("0.000001m2"), "0.0000005 0.000002");
  assert.equal(limits("0.000000001m3"), "0.0000000005 0.000000002");
});
test("dragging small areas and volumes reaches both generated bounds and compiles", () => {
  const entry = "limits.slopifc";
  const body = "assemble(c: part(kind: :column, body: box(1m, 1m, 1m)))";
  for (const literal of ["0.000001m2", "0.000000001m3", "-0.000001m2"]) {
    const [p] = parameters("x = " + literal);
    const { low, high } = limitsFor(p);
    const range = " in " + low + p.unit + " .. " + high + p.unit;
    for (const [count, bound] of [
      [-1, low],
      [1, high],
    ]) {
      const digits = snapped({ ...p, least: +low, most: +high }, count);
      assert.equal(digits, bound);
      const source = "x = " + digits + p.unit + range + "\n" + body;
      assert.equal(parameters(source).length, 1);
      make.preview({ entry, sources: { [entry]: source } });
    }
  }
});
test("unsaved text reaches the model, its errors and the exported IFC", async () => {
  const file = "lib/datums.slopifc";
  const to = (value) => (files) => ({
    ...files,
    [file]: files[file].replace(
      "storey_height = 2.7m",
      "storey_height = " + value,
    ),
  });
  const loft = ({ coordinates }) =>
    coordinates.levels.find((l) => l.name === "Loft").elevation;
  assert.equal(loft(await scene(alder, to("3.1m"))), 6.2);
  assert.equal(loft(await scene(alder)), 5.4);
  const { entry, files } = await open(alder);
  const { place, message: text } = located(
    wrong({ entry, sources: to("3.1deg")(files) }),
  );
  assert.equal(place.file, file);
  assert.match(files[file].split("\n")[place.line - 1], /storey_height/);
  assert.match(text, /^level expects a name and length/);
  const ifc = new TextDecoder().decode(
    make.ifc({ entry, sources: to("3.1m")(files) }),
  );
  assert.match(ifc, /=IFCBUILDINGSTOREY\(.*'Loft'.*6\.2\);/);
});
test("the page writes the same IFC as the command line", async () => {
  const { entry, files: sources } = await open(alder);
  const target = join(outside, "native");
  const name = process.platform === "win32" ? ".exe" : "";
  execFileSync(
    fileURLToPath(
      new URL("../../zig-out/bin/slopifc-authoring" + name, import.meta.url),
    ),
    [
      "build",
      fileURLToPath(new URL("../../examples/" + alder.entry, import.meta.url)),
      "-o",
      target,
    ],
  );
  const native = await readFile(join(target, "model.ifc"));
  assert(native.equals(Buffer.from(make.ifc({ entry, sources }))));
  const { data, usesFilename } = make.download({
    entry,
    sources,
    format: "bundle",
  });
  const files = unzipSync(new Uint8Array(data));
  assert(usesFilename);
  assert.deepEqual(Object.keys(files).sort(), (await readdir(target)).sort());
  for (const [path, bytes] of Object.entries(files))
    assert((await readFile(join(target, path))).equals(bytes), path);
  const manifest = JSON.parse(new TextDecoder().decode(files["manifest.json"]));
  const hash = (file) => createHash("sha256").update(files[file]).digest("hex");
  assert.equal(manifest.ifc_sha256, hash("model.ifc"));
  assert.equal(manifest.plan_sha256, hash("plan.json"));
  assert(!manifest.draft);
  const draft = make.download({
    entry,
    sources,
    format: "bundle",
    draft: true,
  });
  const marked = unzipSync(new Uint8Array(draft.data));
  assert.deepEqual(
    JSON.parse(new TextDecoder().decode(marked["manifest.json"])),
    { ...manifest, draft: true },
  );
  for (const report of ["schedule", "orders", "takeoff"]) {
    const csv = await readFile(join(target, report + ".csv"));
    assert(csv.equals(Buffer.from(make[report]({ entry, sources }))), report);
  }
});
test("source backups keep broken drafts and imports out of the IFC package", async () => {
  const { entry, files: sources } = await open(alder);
  sources["lib/datums.slopifc"] += "\nbroken = (";
  assert.throws(() => make.download({ entry, sources, format: "bundle" }));
  const { data } = make.download({ entry, sources, format: "source" });
  const files = unzipSync(new Uint8Array(data));
  assert.deepEqual(Object.keys(files).sort(), Object.keys(sources).sort());
  for (const [name, bytes] of Object.entries(files))
    assert.equal(new TextDecoder().decode(bytes), sources[name]);
  for (const path of ["../s.slopifc", "/s.slopifc", "x\\s.slopifc", "x.txt"])
    assert.throws(() =>
      make.download({ entry, sources: { [path]: "x" }, format: "source" }),
    );
  assert.equal(fileFor(entry, "bundle", true).name, "house.draft.bundle.zip");
  assert.equal(fileFor(entry, "ifc", true).name, "house.draft.ifc");
  assert.equal(fileFor(entry, "ifc", false).name, "house.ifc");
  assert.equal(fileFor(entry, "orders", true).name, "house.draft.orders.csv");
});
// The server of the page, with a stand-in for its worker.
const module = await moduleOf("slopifc-lsp.wasm");
function language() {
  const news = {},
    workers = [];
  const server = languageServer(
    () => {
      const inside = wasm(module);
      const worker = {
        terminate() {},
        postMessage: (message) =>
          queueMicrotask(() =>
            worker.onmessage({ data: inside.serve(message) }),
          ),
      };
      workers.push(worker);
      return worker;
    },
    (file, text, list) => (news[file] = { text, list }),
  );
  // `needle` is a piece of the text of `file`, with | where the cursor is.
  const ask = (method, sources, file, needle, more) => {
    const before = needle.indexOf("|");
    const at = sources[file].indexOf(needle.replace("|", "")) + before;
    assert(at >= before, needle);
    const lines = sources[file].slice(0, at).split("\n");
    const position = {
      line: lines.length - 1,
      character: lines.at(-1).length,
    };
    return server.ask(method, { id: 1, sources, file, position }, more);
  };
  return { ...server, ask, news, workers };
}
const datums = "lib/datums.slopifc",
  walls = "lib/walls.slopifc";
test("the language server answers for unsaved text", async () => {
  const { files } = await open(alder);
  const { ask, news } = language();
  const on = (needle, method, sources = files, file = datums) =>
    ask(method, sources, file, needle);
  const hover = await on("ground = lev|el", "hover");
  assert.match(hover.contents.value, /level\(name, elevation\)/);
  const items = await on("ground = lev|el", "completion");
  assert(items.some((o) => o.label === "level"));
  const help = await on('ground = level("Ground floor", |', "signatureHelp");
  assert.equal(help.signatures[0].activeParameter, 1);
  for (const { list } of Object.values(news)) assert.deepEqual(list, []);

  const edited = {
    ...files,
    [datums]: files[datums].replace(
      "storey_height = 2.7m",
      "storey_height = 2.7",
    ),
    [walls]: files[walls].replace("d.study", "d.stu"),
  };
  assert(
    (await on("d.stu|", "completion", edited, walls))[0].label === "study",
  );
  assert.equal(news[datums].text, edited[datums]);
  const wrong = Object.values(news).flatMap(({ list }) => list);
  assert(wrong.some(({ severity }) => severity === 1));
  await on("ground = lev|el", "hover");
  for (const { list } of Object.values(news)) assert.deepEqual(list, []);
});
test("the compiler starts again after it has stopped", async () => {
  const workers = [];
  const compile = compiling(() => {
    const worker = {
      terminate() {},
      postMessage: ({ id, what, project }) =>
        queueMicrotask(() =>
          worker.onmessage({ data: { id, bytes: make[what](project) } }),
        ),
    };
    workers.push(worker);
    return worker;
  });
  const { entry, files: sources } = await open(mine);
  const lost = compile("preview", { entry, sources });
  workers[0].onerror();
  workers[0].onmessage = () => {};
  await assert.rejects(lost, /has stopped/);
  assert((await compile("preview", { entry, sources })).byteLength > 0);
  assert.equal(workers.length, 2);
});
test("a definition leads to a file of the project or to a library", async () => {
  const { files } = await open(alder);
  const { ask, fileOf } = language();
  const to = async (sources, file, needle) => {
    const { uri, range } = await ask("definition", sources, file, needle);
    return [fileOf(uri), range.start.line];
  };
  const line = files[datums].split("\n").findIndex((l) => /^study =/.test(l));
  assert.deepEqual(await to(files, walls, "d.stu|dy"), [datums, line]);
  assert.deepEqual(await to(files, "house.slopifc", "./lib/wa|lls"), [
    walls,
    0,
  ]);
  const { files: sources } = await open(fresh);
  assert.deepEqual(await to(sources, fresh.entry, "std:ro|ofs"), [
    "std:roofs",
    0,
  ]);
  const [file, at] = await to(sources, fresh.entry, "roofs.ga|ble");
  const { library } = await (await ok("list", {})).json();
  assert.match(library[file].split("\n")[at], /^gable =/);
  // Inside a library too, which the page shows read-only.
  const text = library[file].replace(/^.*$/m, "$&\n");
  const uses = await ask(
    "references",
    { ...sources, [file]: text },
    file,
    "gab|le =",
    { context: { includeDeclaration: true } },
  );
  assert.equal(fileOf(uses[0].uri), "std:roofs");
});
test("a rename reaches every file and leaves the model as it was", async () => {
  const { files } = await open(alder);
  const { ask, fileOf } = language();
  const { shared, placeholder } = await ask(
    "prepareRename",
    files,
    walls,
    "d.stu|dy",
  );
  assert.equal(placeholder, "study");
  assert.equal(fileOf(shared), datums);
  const { documentChanges } = await ask("rename", files, walls, "d.stu|dy", {
    newName: "study_axis",
  });
  assert(documentChanges.length > 2);
  const sources = { ...files };
  for (const { textDocument, edits } of documentChanges) {
    const file = fileOf(textDocument.uri);
    sources[file] = applied(files[file], changesOf(files[file], edits));
  }
  assert.match(sources[datums], /^study_axis =/m);
  const products = (await scene(alder, () => sources)).products;
  const guids = (list) => list.map((p) => p.guid);
  assert.deepEqual(guids(products), guids((await scene(alder)).products));
  await assert.rejects(
    ask("rename", files, walls, "d.stu|dy", { newName: "kitchen" }),
    /Cannot safely rename/,
  );
});
test("the server starts again after it has stopped", async () => {
  const { files } = await open(alder);
  const { ask, workers } = language();
  const lost = ask("hover", files, datums, "ground = lev|el");
  workers[0].onerror();
  await assert.rejects(lost, /stopped/);
  assert(await ask("hover", files, datums, "ground = lev|el"));
  assert.equal(workers.length, 2);
});
test("formatting only changes the space between the characters", async () => {
  const { format } = wasm(module);
  const { examples, library } = await (await ok("list", {})).json();
  const texts = Object.values(library);
  for (const { entry } of examples)
    texts.push(
      ...Object.values((await open({ from: "examples", entry })).files),
    );
  const bare = (text) => text.replace(/\s/g, "");
  for (const text of texts) {
    assert.equal(format(text), text);
    // Without comments and strings, whose spaces are their own.
    const messy = text
      .replace(/#.*/g, "")
      .replace(/^ +/gm, "\t")
      .replace(/ (?=[=+(])|(?<=,) /g, "   ");
    const tidy = format(messy);
    assert(tidy, messy);
    assert.equal(applied(messy, respaced(messy, tidy)), tidy);
    assert.equal(bare(tidy), bare(messy));
  }
  assert.equal(format("a = (1m,"), "");
  assert.equal(format(" "), "");
  assert.deepEqual(respaced("a=1m \nb", "a = 1m\nb"), [
    { from: 1, to: 1, insert: " " },
    { from: 2, to: 2, insert: " " },
    { from: 4, to: 5, insert: "" },
  ]);
});
test("colours come from the tokens of the server", () => {
  const text =
    '# 🏠 in\nx = 2m in 1m .. 3m\ny = part("🏠", kind: :wall) |> f(x)';
  const found = wasm(module)
    .colors(text)
    .map(({ from, to, kind }) => [kind, text.slice(from, to)]);
  assert.deepEqual(found, [
    ["comment", "# 🏠 in"],
    ["number", "2"],
    ["unit", "m"],
    ["keyword", "in"],
    ["number", "1"],
    ["unit", "m"],
    ["number", "3"],
    ["unit", "m"],
    ["call", "part"],
    ["string", '"🏠"'],
    ["label", "kind"],
    ["symbol", ":"],
    ["symbol", "wall"],
    ["operator", "|>"],
    ["call", "f"],
  ]);
  assert.deepEqual(wasm(module).colors(""), []);
  assert.equal(offsetOf("a\nbc\nd", { line: 1, character: 1 }), 3);
});
test("a name is coloured by what it is, also in unfinished text", async () => {
  const { files } = await open(alder);
  const { names } = language();
  const read = async (sources) =>
    (await names({ id: 1, sources, file: walls })).map(
      ({ from, to, class: name }) => [sources[walls].slice(from, to), name],
    );
  const found = await read(files);
  const of = (list, name) => new Set(list.filter(([n]) => n === name).flat());
  assert(of(found, "win").has("n-namespace"));
  assert(of(found, "west").has("n-variable is-quantity"));
  assert(of(found, "ground").has("n-variable is-level"));
  assert(of(found, "glass").has("n-variable is-material"));
  assert(of(found, "walls").has("n-function is-defaultLibrary"));
  assert(of(found, "door").has("n-function is-library"));
  assert(of(found, "near").has("n-variable is-product"));
  const broken = files[walls].replace("near = passage(", "near = passage((");
  const still = await read({ ...files, [walls]: broken });
  assert(of(still, "west").has("n-variable is-quantity"));
});
test("a new model builds before it has a file", async () => {
  const { products } = await scene(fresh);
  const kinds = new Set(products.map((p) => p.kind));
  for (const kind of ["IfcWall", "IfcSlab", "IfcRoof", "IfcWindow"])
    assert(kinds.has(kind), kind);
});
test("new drafts have independent identities that survive save as and reload", async () => {
  const { entry, files } = await open(fresh);
  const starter = files[entry];
  const source = starterWithIdentity(starter);
  const id = (name, text) => {
    const { data, usesFilename, overlaps } = make.download({
      entry: name,
      sources: { [name]: text },
      format: "ifc",
    });
    assert(!usesFilename);
    assert.equal(overlaps, 0);
    return new TextDecoder().decode(data).match(/=IFCPROJECT\('([^']+)'/)[1];
  };
  const first = id(entry, source);
  assert.equal(
    id("project.slopifc", starterWithIdentity(starter, source)),
    first,
  );
  assert.notEqual(id(entry, starterWithIdentity(starter)), first);
});
test("the new model stays valid while its numbers are dragged", async () => {
  const drags = {
    "length = 6m": ["1m", "20m"],
    "depth = 4m": ["1m", "12m"],
    "thick = 300mm": ["20mm", "800mm"],
    "pitch = 40deg": ["0deg", "65deg"],
    "height = 2.6m": ["2.4m", "6m"],
  };
  for (const [from, ends] of Object.entries(drags))
    for (const end of ends)
      await scene(fresh, ({ [fresh.entry]: text }) => {
        assert(text.includes(from));
        return {
          [fresh.entry]: text.replace(from, from.replace(/\S+$/, end)),
        };
      });
});
test("an error or a product from a library names the user's call and the library", async () => {
  const { library } = await (await ok("list", {})).json();
  const { files } = await open(fresh);
  const lineAt = ({ file, path = file, line }) =>
    (files[path] ?? library[path]).split("\n")[line - 1];
  const steep = files[fresh.entry].replace("40deg", "90deg");
  const failure = located(
    wrong({ entry: fresh.entry, sources: { [fresh.entry]: steep } }),
  );
  assert.match(lineAt(failure.place), /roofs\.gable\(/);
  assert.match(lineAt(failure.library), /tan\(pitch\)/);
  assert(!failure.message.includes("std:"));
  const { products } = await scene(fresh);
  const called = products.filter((p) => p.caller);
  assert(called.length > 0);
  for (const { source, caller, kind } of called) {
    assert(source.path in library);
    if (kind === "IfcRoof") assert.match(lineAt(caller), /roofs\.gable\(/);
    assert(caller.path in files);
  }
});
test("the place of an error is read from the message", () => {
  assert.deepEqual(
    located("lib\\a.slopifc:14:9: no (such) angle (in std:roofs:29:27)"),
    {
      message: "no (such) angle",
      place: { file: "lib/a.slopifc", line: 14, column: 9 },
      library: { file: "std:roofs", line: 29, column: 27 },
    },
  );
  assert.deepEqual(located("a.slopifc:1:1: unknown place"), {
    message: "unknown place",
    place: undefined,
    library: undefined,
  });
  assert.equal(located("The compiler did not answer.").place, undefined);
});
test("a project opens where there is a number to drag", async () => {
  const { examples } = await (await ok("list", {})).json();
  for (const { entry } of examples) {
    const { start, files } = await open({ from: "examples", entry });
    if (entry === alder.entry) assert.equal(start, "lib/datums.slopifc");
    if (entry === "reedbank/centre.slopifc") assert.equal(start, "brief.slopifc");
    if (Object.keys(files).length === 1)
      assert.equal(start, entry.split("/").pop());
  }
  const files = {
    a: "x = f(1m)\n",
    b: "y = 1m\nz = -2.5deg # tilt\n",
    c: "n = 3\n",
  };
  assert.equal(startOf(files, "a"), "b");
  assert.equal(startOf(files, "c"), "c");
  assert.equal(startOf({ a: "f()" }, "a"), "a");
});
test("a project can use its own copy of every library", async () => {
  const { library } = await (await ok("list", {})).json();
  assert(library["std:roofs"].includes("gable ="));
  const { files } = await open(fresh);
  const sources = { ...files };
  for (const [name, text] of Object.entries(library)) {
    const file = name.slice(4) + ".slopifc";
    if (!sources[fresh.entry].includes(name))
      sources[fresh.entry] =
        `import "${name}" as own_${name.slice(4)}\n` + sources[fresh.entry];
    sources[fresh.entry] = useCopy(
      sources[fresh.entry],
      fresh.entry,
      name,
      file,
    );
    sources[file] = text;
  }
  assert(!sources[fresh.entry].includes("std:"));
  const guids = ({ products }) => products.map((p) => p.guid);
  assert.deepEqual(
    guids(await scene(fresh, () => sources)),
    guids(await scene(fresh)),
  );
  assert.equal(
    useCopy(
      'import "std:roofs" as r\n',
      "lib/a.slopifc",
      "std:roofs",
      "roofs.slopifc",
    ),
    'import "../roofs.slopifc" as r\n',
  );
});
test("saving writes the edited files and keeps their line endings", async () => {
  const { projects } = await (await ok("list", {})).json();
  assert.deepEqual(projects, [
    {
      entry: "frame.slopifc",
      files: ["frame.slopifc", sizes],
      title: "Garden frame",
      about: "Two posts",
    },
  ]);
  const { files, stamps } = await open(mine);
  const was = files["frame.slopifc"];
  const text = was.replace("Two posts", "One post");
  await ok("save", {
    project: mine,
    files: {
      "frame.slopifc": { text, stamp: stamps["frame.slopifc"] },
      [sizes]: { stamp: stamps[sizes] },
    },
  });
  assert.equal(await onDisk("frame.slopifc"), text.replaceAll("\n", "\r\n"));
  assert.equal((await open(mine)).files["frame.slopifc"], text);
});
test("a file that changed on disk is not overwritten, nor is any other", async () => {
  const { files, stamps } = await open(mine);
  const edit = (f) => ({ text: files[f] + "# mine\n", stamp: stamps[f] });
  await writeFile(join(folder, sizes), "height = 4m\n");
  const before = await onDisk("frame.slopifc");
  const both = {
    "frame.slopifc": edit("frame.slopifc"),
    [sizes]: edit(sizes),
  };
  const conflict = await refused(409, "save", { project: mine, files: both });
  assert.equal(conflict.file, sizes);
  assert.equal(conflict.disk, "height = 4m\n");
  assert.equal(await onDisk(sizes), "height = 4m\n");
  assert.equal(await onDisk("frame.slopifc"), before);
  both[sizes].stamp = conflict.stamp;
  await ok("save", { project: mine, files: both });
  assert.match(await onDisk(sizes), /# mine/);
});

const checkExport = (p) =>
  preflight(p, { ...p.sources }, async (action, body) =>
    (await ok(action, body)).json(),
  );
async function shared(t) {
  const dir = join(folder, "shared");
  await mkdir(join(dir, "lib"), { recursive: true });
  t.after(() => rm(dir, { recursive: true }));
  const project = { ...mine, entry: "shared/" + mine.entry };
  const frame = await onDisk(mine.entry);
  await writeFile(join(dir, mine.entry), frame);
  await writeFile(join(dir, sizes), "height = 3m\n");
  async function load(drafts = {}) {
    const p = {
      ...project,
      file: mine.entry,
      draft: Object.keys(drafts).length ? JSON.stringify(drafts) : null,
      was: {},
      sources: {},
      stamps: {},
      states: {},
    };
    const found = await (
      await ok("open", {
        project,
        also: Object.keys(drafts),
        recover: !!p.draft,
      })
    ).json();
    if (!recoverEntry(p, drafts, found)) return { orphaned: drafts };
    merge(p, drafts, found, (doc) =>
      EditorState.create({ doc, extensions: [history()] }),
    );
    return p;
  }
  return { dir, project, frame, load };
}

test("an import-only draft survives a missing entry without replacing a newer one", async (t) => {
  const { dir, project, load } = await shared(t);
  const storage = browserStorage(),
    session = browserStorage();
  const one = await load(),
    two = await load();
  const entry = one.file,
    path = join(dir, entry);
  one.sources[sizes] = "height = 4m\n";
  assert(keepDraft(storage, "k", one));
  two.sources[sizes] = "height = 5m\n";
  assert(!keepDraft(storage, "k", two, session));
  await rm(path);
  const reopen = (tab) => load(JSON.parse(readDraft(storage, "k", tab)));
  const recovered = await reopen();
  assert.equal(recovered.sources[entry], one.sources[entry]);
  assert.equal(recovered.sources[sizes], "height = 4m\n");
  assert.equal((await reopen(session)).sources[sizes], "height = 5m\n");
  assert.equal(recovered.stamps[entry], null);
  assert(isRecoveryCopy(recovered, entry));
  assert(!isRecoveryCopy(recovered, sizes));
  make.preview({ entry, sources: recovered.sources });
  await assert.rejects(checkExport(recovered), /Export stopped/);
  await assert.rejects(readFile(path), { code: "ENOENT" });
  const old = { [sizes]: JSON.parse(one.draft)[sizes] };
  assert.deepEqual((await load(old)).orphaned, old);

  recovered.sources[sizes] = "height = 6m\n";
  assert(keepDraft(storage, "k", recovered));
  const newer = "# Newer entry\n" + one.sources[entry];
  await writeFile(path, newer);
  await refused(409, "save", { project, files: saveFiles(recovered) });
  assert.equal(await readFile(path, "utf8"), newer);
  assert.equal(await readFile(join(dir, sizes), "utf8"), "height = 3m\n");
  const latest = await reopen();
  assert.equal(latest.sources[entry], newer);
  assert(!isRecoveryCopy(latest, entry));
  assert.equal(latest.sources[sizes], "height = 6m\n");
  assert.deepEqual(saveFiles(latest)[entry], { stamp: latest.stamps[entry] });
});

test("a restored shared draft undoes to today's disk and still needs an explicit overwrite", async (t) => {
  const { dir, project, frame, load } = await shared(t);
  const initial = await load();
  const draft = "height = 4m\n",
    disk = "height = 5m\n";
  initial.sources[sizes] = draft;
  const storage = browserStorage();
  assert(keepDraft(storage, "k", initial));
  const other = { from: "folder", entry: "shared/other.slopifc" };
  await writeFile(join(dir, "other.slopifc"), frame);
  const { stamps } = await open(other);
  await ok("save", {
    project: other,
    files: {
      "other.slopifc": { stamp: stamps["other.slopifc"] },
      [sizes]: { text: disk, stamp: stamps[sizes] },
    },
  });
  const p = await load(JSON.parse(storage.getItem("k")));
  assert.equal(p.sources[sizes], draft);
  assert.equal(
    snapshot("On disk", p.file, p.was).parameters.find((s) => s.file === sizes)
      .value,
    "5m",
  );
  await assert.rejects(
    checkExport(p),
    /sizes\.slopifc changed.*Save to choose/,
  );
  const editor = {
    get state() {
      return p.states[sizes];
    },
    dispatch(tr) {
      p.states[sizes] = tr.state;
      recordEdit(p, sizes, { state: tr.state, transactions: [tr] });
    },
  };
  assert(undo(editor));
  assert.equal(p.sources[sizes], disk);
  assert.deepEqual(saveFiles(p), {});
  await checkExport(p);
  merge(p, {}, await open(project));
  assert(redo(editor));
  assert.equal(p.sources[sizes], draft);
  await assert.rejects(checkExport(p), /Save to choose/);
  p.sources[p.file] += "# still editing\n";
  assert(keepDraft(storage, "k", p));
  assert(undo(editor));
  editor.dispatch(
    editor.state.update({ changes: change(disk, "height = 9m\n") }),
  );
  assert.equal(saveFiles(p)[sizes].stamp, p.stamps[sizes]);
  await checkExport(p);
  const reopened = await load(JSON.parse(storage.getItem("k")));
  const files = saveFiles(reopened);
  const conflict = await refused(409, "save", { project, files });
  assert.equal(conflict.disk, disk);
  assert.equal(await onDisk(project.entry), frame);
  assert.equal(await onDisk("shared/" + sizes), disk);
  acceptDisk(reopened, conflict);
  await ok("save", { project, files: saveFiles(reopened) });
  assert.equal(await onDisk("shared/" + sizes), draft);
});

test("a stale or missing unedited import blocks the entire save and export without replacing drafts", async (t) => {
  const { dir, project, frame, load } = await shared(t);
  const p = await load();
  p.sources[p.file] += "# entry draft\n";
  const files = saveFiles(p);
  assert.deepEqual(files[sizes], { stamp: p.stamps[sizes] });
  const before = structuredClone(p);
  await checkExport(p);
  const disk = "height = 5m\n";
  await writeFile(join(dir, sizes), disk);
  const conflict = await refused(409, "save", { project, files });
  assert.equal(conflict.file, sizes);
  assert.equal(conflict.disk, disk);
  assert.equal(await onDisk(project.entry), frame);
  assert.equal(await onDisk("shared/" + sizes), disk);
  await assert.rejects(checkExport(p), /sizes\.slopifc changed.*Reload/);
  await rm(join(dir, sizes));
  assert.equal((await refused(409, "save", { project, files })).disk, null);
  await assert.rejects(checkExport(p), /sizes\.slopifc is missing.*Restore/);
  assert.equal(await onDisk(project.entry), frame);
  await assert.rejects(onDisk("shared/" + sizes), { code: "ENOENT" });
  assert.deepEqual(p, before);
  await writeFile(join(dir, sizes), disk);
  merge(p, {}, await open(project));
  assert.equal(p.sources[p.file], before.sources[p.file]);
  assert.equal(p.sources[sizes], disk);
  await checkExport(p);
  const saved = await (
    await ok("save", { project, files: saveFiles(p) })
  ).json();
  assert.deepEqual(Object.keys(saved.stamps), [p.file]);
  assert.match(await onDisk(project.entry), /entry draft/);
  assert.equal(await onDisk("shared/" + sizes), disk);
});

test("even an omitted or byte-only change in a transitive dependency prevents writes", async (t) => {
  const { dir, project, frame, load } = await shared(t);
  const nested = "lib/levels.slopifc";
  const lib = 'import "./levels.slopifc" as l\nheight = l.height\n';
  await writeFile(join(dir, sizes), lib);
  await writeFile(join(dir, nested), "height = 3m\n");
  const p = await load();
  p.sources[p.file] += "# edited\n";
  p.sources["new.slopifc"] = "width = 1m\n";
  p.was["new.slopifc"] = p.stamps["new.slopifc"] = null;
  const files = saveFiles(p);
  assert.deepEqual(files[nested], { stamp: p.stamps[nested] });
  await writeFile(join(dir, nested), "height = 3m\r\n");
  await assert.rejects(checkExport(p), /levels\.slopifc changed/);
  assert.equal((await refused(409, "save", { project, files })).file, nested);
  delete files[nested];
  assert.match(
    (await refused(409, "save", { project, files })).message,
    /levels\.slopifc.*reload/,
  );
  assert.equal(await onDisk(project.entry), frame);
  assert.equal(await onDisk("shared/" + sizes), lib);
  assert.equal(await onDisk("shared/" + nested), "height = 3m\r\n");
  assert.deepEqual((await readdir(dir)).sort(), [p.file, "lib"]);
});

test("of two saves at the same time from the same text, one is refused", async () => {
  const { files, stamps } = await open(mine);
  const saves = await Promise.all(
    ["# one\n", "# two\n", "# three\n"].map((more) =>
      post("save", {
        project: mine,
        files: {
          [mine.entry]: { stamp: stamps[mine.entry] },
          [sizes]: { text: files[sizes] + more, stamp: stamps[sizes] },
        },
      }),
    ),
  );
  assert.deepEqual(saves.map((r) => r.status).sort(), [200, 409, 409]);
});
test("a save from a page of another folder is refused", async () => {
  const { stamps } = await open(mine);
  const before = await onDisk(sizes);
  const files = { [sizes]: { text: "height = 9m\n", stamp: stamps[sizes] } };
  for (const other of [outside, null, undefined]) {
    const { message } = await refused(409, "save", {
      project: mine,
      files,
      folder: other,
    });
    assert.match(message, /Reload/);
  }
  assert.equal(await onDisk(sizes), before);
});
test("a save that fails leaves every file as it was", async () => {
  const { files, stamps } = await open(mine);
  const before = [await onDisk("frame.slopifc"), await onDisk(sizes)];
  const good = {
    [sizes]: { stamp: stamps[sizes] },
    "frame.slopifc": {
      text: files["frame.slopifc"] + "# more\n",
      stamp: stamps["frame.slopifc"],
    },
    "fresh/new.slopifc": { text: "a = 1m\n", stamp: null },
  };
  // A folder cannot be made where there is a file.
  await writeFile(join(folder, "wall"), "");
  await refused(400, "save", {
    project: mine,
    files: { ...good, "wall/new.slopifc": { text: "a = 1m\n", stamp: null } },
  });
  await chmod(join(folder, sizes), 0o444);
  await refused(400, "save", {
    project: mine,
    files: { ...good, [sizes]: { text: "a = 1m\n", stamp: stamps[sizes] } },
  });
  await chmod(join(folder, sizes), 0o666);
  await rm(join(folder, "wall"));
  assert.deepEqual(
    [await onDisk("frame.slopifc"), await onDisk(sizes)],
    before,
  );
  const names = await readdir(folder, { recursive: true });
  assert(!names.some((n) => /\.tmp$|fresh/.test(n)), names.join());
});
test("a file keeps its byte order mark and the line endings it has", async () => {
  const file = "lib/mixed.slopifc",
    path = join(folder, file);
  const project = { from: "folder", entry: file };
  const name = "mixed.slopifc";
  await writeFile(path, "\uFEFFa = 1m\r\nb = 2m\nc = 3m\r\n");
  const { files, stamps } = await open(project);
  assert.equal(files[name], "a = 1m\nb = 2m\nc = 3m\n");
  const text = "a = 1m\nb = 2m\nb2 = 5m\nc = 3m\n";
  const save = (stamp) => ({ project, files: { [name]: { text, stamp } } });
  const saved = await (await ok("save", save(stamps[name]))).json();
  const wanted = "\uFEFFa = 1m\r\nb = 2m\nb2 = 5m\r\nc = 3m\r\n";
  assert.equal(await onDisk(file), wanted);
  // The same words with other line endings, or without the mark, are a change.
  for (const other of [wanted.replaceAll("\r", ""), wanted.slice(1)]) {
    await writeFile(path, other);
    await refused(409, "save", save(saved.stamps[name]));
    assert.equal(await onDisk(file), other);
  }
  await rm(path);
});
test("names that Windows keeps for devices are refused", async () => {
  const files = { "untitled.slopifc": "a = 1m\n" };
  for (const name of ["NUL", "con", "COM1", "lpt1", "aux.old", "PRN .x"])
    await refused(400, "save", { project: fresh, name, files });
  for (const file of ["nul.slopifc", "con/a.slopifc"])
    await refused(400, "save", {
      project: mine,
      files: { [file]: { text: "a = 1m\n", stamp: null } },
    });
  await ok("save", { project: fresh, name: "console", files });
  await rm(join(folder, "console.slopifc"));
});
test("the examples stay read-only when the opened folder overlaps them", async () => {
  const root = await realpath(new URL("../../", import.meta.url));
  const examples = join(root, "examples");
  const first = join(examples, alder.entry);
  const before = await readFile(first);
  const [within, around] = await Promise.all([
    start(join(examples, "alder")),
    start(root),
  ]);
  try {
    const ask = async ([, to], action, body) => {
      const response = await post(action, body, {}, to);
      return { status: response.status, ...(await response.json()) };
    };
    const same = await ask(within, "list", { folder: null });
    assert.equal(same.folder, null);
    assert.deepEqual(same.projects, []);
    assert(same.examples.length > 5);
    const { status } = await ask(within, "save", {
      folder: null,
      project: alder,
      name: "copy",
      files: { "house.slopifc": "a = 1m\n" },
    });
    assert.equal(status, 409);

    const more = await ask(around, "list", { folder: undefined });
    assert.equal(more.folder, root);
    assert(!more.projects.some((p) => p.entry.startsWith("examples/")));
    const entry = "examples/" + alder.entry;
    const refusal = await ask(around, "save", {
      folder: root,
      project: { from: "folder", entry },
      files: { "house.slopifc": { text: "a = 1m\n", stamp: "" } },
    });
    assert.equal(refusal.status, 403);
    assert.deepEqual(await readFile(first), before);
  } finally {
    await Promise.all([stop(within[0]), stop(around[0])]);
  }
});
function browserStorage() {
  const drafts = new Map();
  return {
    getItem: (k) => drafts.get(k) ?? null,
    setItem: (k, v) => drafts.set(k, v),
    removeItem: (k) => drafts.delete(k),
  };
}
const tab = (text, draft = null) => ({
  sources: { a: text },
  was: { a: "disk" },
  stamps: { a: "1" },
  draft,
});
test("a tab removes only a draft that it wrote or loaded", () => {
  const storage = browserStorage();
  const one = tab("one"),
    two = tab("two");
  keepDraft(storage, "k", one);
  two.sources.a = "disk";
  keepDraft(storage, "k", two);
  assert.equal(JSON.parse(storage.getItem("k")).a.text, "one");
  // A tab that shows that draft can undo it.
  dropDraft(storage, "k", tab("disk", storage.getItem("k")));
  assert.equal(storage.getItem("k"), null);
  keepDraft(storage, "k", one);
  one.sources.a = "disk";
  keepDraft(storage, "k", one);
  assert.equal(storage.getItem("k"), null);
});
test("two tabs keep both drafts across edits, a reload and a stale confirmation", () => {
  const shared = browserStorage(),
    session = browserStorage();
  const one = tab("one"),
    two = tab("two");
  assert(keepDraft(shared, "k", one));
  const seen = one.draft;
  assert(!keepDraft(shared, "k", two, session));
  two.sources.a = "two again";
  assert(!keepDraft(shared, "k", two, session));
  assert.equal(readDraft(shared, "k"), seen);
  const mine = readDraft(shared, "k", session);
  assert.equal(JSON.parse(mine).a.text, "two again");
  const reopened = tab("two again", mine);
  one.sources.a = "one again";
  assert(keepDraft(shared, "k", one));
  assert(!keepDraft(shared, "k", reopened, session, seen));
  assert.equal(shared.getItem("k"), one.draft);
  assert(keepDraft(shared, "k", reopened, session, one.draft));
  assert.equal(shared.getItem("k"), mine);
  assert.equal(session.getItem("k"), null);
  assert(!dropDraft(shared, "k", one));
  assert.equal(shared.getItem("k"), mine);
});
test("a tab cannot silently reinstate a draft cleared by another tab", () => {
  const shared = browserStorage(),
    session = browserStorage();
  const one = tab("one");
  keepDraft(shared, "k", one);
  const two = tab("two", one.draft);
  dropDraft(shared, "k", one);
  assert(!keepDraft(shared, "k", two, session));
  assert.equal(shared.getItem("k"), null);
  assert.equal(JSON.parse(session.getItem("k")).a.text, "two");
  two.sources.a = "disk";
  assert(keepDraft(shared, "k", two, session));
  assert.equal(session.getItem("k"), null);
});
test("recovery tests the entry and imports together and keeps new files", async () => {
  const disk = await open(mine);
  const file = disk.entry;
  const extra = "new.slopifc";
  const p = {
    file,
    from: "folder",
    was: { ...disk.files, [sizes]: "old = 1m", [extra]: null },
    sources: { [file]: "broken(", [sizes]: "height =", [extra]: "a = 1m" },
  };
  const read = async (also) => {
    assert.deepEqual(also, [file, sizes]);
    return disk;
  };
  const recovery = await draftRecovery(p, read, (project) => {
    assert.deepEqual(project.sources, { ...disk.files, [extra]: "a = 1m" });
    return make.preview(project);
  });
  assert.equal(recovery.label, "Restore from disk");
  assert.match(
    recovery.hint,
    /frame\.slopifc, lib\/sizes\.slopifc.*Ctrl\+Z.*2 files/,
  );
  assert.deepEqual(recovery.edits, disk.files);
  assert.deepEqual(recovery.stamps, disk.stamps);
  assert.equal(p.sources[file], "broken(");
  p.from = "examples";
  p.sources[file] = p.was[file];
  const example = await draftRecovery(p, () => disk, make.preview);
  assert.equal(example.label, "Restore example");
  assert.deepEqual(example.edits, { [sizes]: disk.files[sizes] });
  disk.files[sizes] = "height = invalid(";
  await assert.rejects(draftRecovery(p, () => disk, make.preview));
  p.was[sizes] = null;
  assert.equal(await draftRecovery(p, assert.fail, assert.fail), undefined);
});
test("Restore starter uses the new model's own identity", async () => {
  const { entry, files } = await open(fresh);
  const starter = starterWithIdentity(files[entry]);
  const p = {
    from: "new",
    file: entry,
    sources: { [entry]: "broken(" },
    was: { [entry]: starter },
    stamps: {},
  };
  const result = await draftRecovery(p, assert.fail, make.preview);
  assert.equal(result.label, "Restore starter");
  assert.equal(result.edits[entry], starter);
});
test("a missing entry reopens with its draft and imports, without writing", async () => {
  const entry = "lost.slopifc",
    project = { from: "folder", entry };
  const text = (await open(mine)).files[mine.entry];
  await refused(400, "open", { project });
  const found = await (
    await ok("open", { project, also: [entry, sizes], recover: true })
  ).json();
  const p = { was: {}, stamps: {}, sources: {}, states: {} };
  merge(p, { [entry]: { text, was: "", stamp: "old" } }, found);
  assert.equal(found.entry, entry);
  assert.equal(p.was[entry], null);
  assert.equal(p.stamps[entry], null);
  make.preview({ entry, sources: p.sources });
  await assert.rejects(onDisk(entry), { code: "ENOENT" });
  await writeFile(join(folder, entry), "# someone else");
  await refused(409, "save", {
    project,
    files: { [entry]: { text, stamp: p.stamps[entry] } },
  });
  assert.equal(await onDisk(entry), "# someone else");
  await rm(join(folder, entry));
  await refused(403, "open", {
    project: { from: "folder", entry: "up/lost.slopifc" },
    recover: true,
  });
});
test("the draft of a deleted library stays, builds and can be saved again", async () => {
  const first = await open(mine);
  const text = first.files[sizes] + "# draft\n";
  const draft = {
    [sizes]: { text, was: first.files[sizes], stamp: first.stamps[sizes] },
  };
  await rm(join(folder, sizes));
  const p = { was: {}, stamps: {}, sources: {}, states: {} };
  const also = Object.keys(draft);
  merge(p, draft, await (await ok("open", { project: mine, also })).json());
  assert.deepEqual(Object.keys(p.sources), ["frame.slopifc", sizes]);
  assert.equal(p.stamps[sizes], null);
  assert.equal(p.was[sizes], null);
  make.preview({ entry: mine.entry, sources: p.sources });
  const files = {
    [mine.entry]: { stamp: p.stamps[mine.entry] },
    [sizes]: { text, stamp: p.stamps[sizes] },
  };
  await ok("save", { project: mine, files });
  assert.equal(await onDisk(sizes), text);
});
test("saving an example makes a copy and never touches the example", async () => {
  const { files } = await open(alder);
  const { entry } = await (
    await ok("save", { project: alder, name: "taller", files })
  ).json();
  assert.equal(entry, "taller/house.slopifc");
  assert.equal(
    (await scene({ from: "folder", entry })).products.length,
    (await scene(alder)).products.length,
  );
  assert.match(
    (await refused(409, "save", { project: alder, name: "taller", files }))
      .message,
    /already exists/,
  );
  const text = Object.values((await open(fresh)).files)[0];
  const saved = await (
    await ok("save", {
      project: fresh,
      name: "posts",
      files: { "untitled.slopifc": text },
    })
  ).json();
  assert.equal(saved.entry, "posts.slopifc");
  assert.equal(await onDisk("posts.slopifc"), text);
  for (const name of [
    "",
    "..",
    "../out",
    "a/b",
    "C:x",
    "a:b",
    ".hidden",
    "up/x",
  ])
    await refused(400, "save", {
      project: fresh,
      name,
      files: { "untitled.slopifc": text },
    });
});
test("nothing outside the open folder is read or written", async () => {
  for (const entry of [
    "../secret.slopifc",
    "up/secret.slopifc",
    join(outside, "secret.slopifc"),
    "lib/../../secret.slopifc",
    "..\\secret.slopifc",
    "frame.slopifc:x.slopifc",
  ])
    await refused(403, "open", { project: { from: "folder", entry } });
  for (const file of [
    "../secret.slopifc",
    "up/secret.slopifc",
    "up/new.slopifc",
    "notes.txt",
  ]) {
    await refused(403, "save", {
      project: mine,
      files: { [file]: { text: "x", stamp: "" } },
    });
    await refused(403, "save", {
      project: mine,
      files: { [file]: { text: "x", stamp: null } },
    });
  }
  assert.equal(
    await readFile(join(outside, "secret.slopifc"), "utf8"),
    "width = 1m\n",
  );
  await assert.rejects(readFile(join(outside, "new.slopifc")));
  await refused(400, "open", {
    project: { from: "constructor", entry: "x.slopifc" },
  });
});
test("only the page itself can talk to the server", async () => {
  await refused(403, "list", {}, { Origin: "http://example.com" });
  await refused(403, "list", {}, { "Content-Type": "text/plain" });
  const { request } = await import("node:http");
  const status = await new Promise((done) =>
    request(origin, { headers: { Host: "example.com" } }, (r) =>
      done(r.resume().statusCode),
    ).end(),
  );
  assert.equal(status, 403);
});
test("the last good number is found from the edit", () => {
  assert.equal(numberBefore("outer = 315mm\n", "outer = 400mm\n"), "315mm");
  assert.equal(numberBefore("a = 2.7m", "a = 2.75m"), "2.7m");
  assert.equal(numberBefore("a = 2m\nb = 3m", "a = 2m"), undefined);
  assert.deepEqual(change("aba", "abba"), { from: 2, to: 2, insert: "b" });
});
test("project identity follows a rename in preview and IFC export", () => {
  const id = (entry, identity) => {
    const source = `assemble(post: part(kind: :column, body: box(1m,1m,3m)))
      |> project(identity: "${identity}")`;
    const project = { entry, sources: { [entry]: source } };
    const bytes = Buffer.from(make.preview(project));
    const { products } = JSON.parse(
      bytes.subarray(4, 4 + bytes.readUInt32LE()),
    );
    const { guid } = products.find((p) => p.name === "post");
    const ifc = new TextDecoder().decode(make.ifc(project));
    assert(ifc.includes(`=IFCCOLUMN('${guid}'`));
    return guid;
  };
  const initial = id("main.slopifc", "structure");
  assert.equal(id("issued.slopifc", "structure"), initial);
  assert.notEqual(id("main.slopifc", "architecture"), initial);
});

test("options leave expressions, units, comments and unused files alone", () => {
  const entry = "home.slopifc";
  const sources = {
    [entry]:
      'import "lib/sizes.slopifc" as d\ngarage = true\nhalf = d.width / 2\n',
    "lib/sizes.slopifc": "width = 11m in 9m .. 15m # front\r\nrise = -4mm\r\n",
    "unused.slopifc": "other = true",
  };
  const from = snapshot("Base", entry, sources);
  assert.deepEqual(
    from.parameters.map((p) => p.name),
    ["garage", "width", "rise"],
  );
  const to = structuredClone(from);
  to.parameters[0].value = "false";
  to.parameters[1].value = "13m";
  to.parameters[2].value = "18mm";
  const changed = applyOption(sources, to);
  assert.match(
    changed["lib/sizes.slopifc"],
    /^width = 13m in 9m \.\. 15m # front\r\nrise = 18mm\r\n$/,
  );
  assert.deepEqual(applyOption(changed, from), sources);
  to.parameters[1].value = "13m + 2m";
  assert.throws(() => applyOption(sources, to), /Incompatible/);
});

test("Alder impact agrees with the native CLI and follows current edits", async () => {
  const { entry, files: sources } = await open(alder);
  const file = fileURLToPath(
    new URL("../../examples/alder/wider.option.json", import.meta.url),
  );
  const to = JSON.parse(await readFile(file, "utf8"));
  const report = JSON.parse(
    new TextDecoder().decode(make.impact({ entry, sources, to })),
  );
  const name = process.platform === "win32" ? ".exe" : "";
  const native = JSON.parse(
    execFileSync(
      fileURLToPath(
        new URL("../../zig-out/bin/slopifc-authoring" + name, import.meta.url),
      ),
      [
        "impact",
        fileURLToPath(
          new URL("../../examples/" + alder.entry, import.meta.url),
        ),
        "--option",
        file,
        "--json",
      ],
    ),
  );
  for (const k of [
    "from",
    "to",
    "identity",
    "incomplete",
    "schedule",
    "orders",
    "takeoff",
    "totals",
    "unavailable",
    "without_net_volume",
  ])
    assert.deepEqual(report[k], native[k], k);
  assert.deepEqual(report.evidence.products, native.evidence.products);
  assert.equal(report.evidence.unchanged, native.evidence.unchanged);
  const edited = applyOption(sources, to);
  const reversed = JSON.parse(
    new TextDecoder().decode(
      make.impact({
        entry,
        sources: edited,
        from: snapshot("Base", entry, sources),
      }),
    ),
  );
  assert.deepEqual(reversed.totals, report.totals);
  assert.deepEqual(reversed.schedule, report.schedule);
  assert.throws(
    () =>
      make.impact({
        entry,
        sources,
        to: { ...to, parameters: [{ ...to.parameters[0], value: "13deg" }] },
      }),
    /same unit/,
  );
});

test("Reed Bank fit-outs and roof options retain unrelated draft edits", async () => {
  const ref = { from: "examples", entry: "reedbank/centre.slopifc" };
  const { entry: file, files } = await open(ref);
  const sources = {
    ...files,
    "brief.slopifc": files["brief.slopifc"]
      .replace("cabinet_kw = 10", "cabinet_kw = 9")
      .replace("landscape = true", "landscape = false"),
  };
  const project = { ...ref, file, was: files, sources, good: sources };
  const state = {},
    button = { setAttribute() {} };
  alternatives({
    button,
    current: () => project,
    key: (p) => p.entry,
    show: (update) => Object.assign(state, update),
    compile: (_, data) => make.impact(data),
    storageArea: { getItem: () => null },
    note: (error) => {
      if (error) assert.fail(error);
    },
    edit: (p, next) => {
      p.sources = p.good = next;
    },
  });
  await button.onclick();
  assert.deepEqual(state.options.names, [
    "On disk",
    "Opening day · Hall A",
    "Both halls · 24 per row",
    "Coordination · roof off",
  ]);
  for (const [index, setting] of [
    [1, "hall_b = false"],
    [2, "racks_per_row = 24"],
    [3, "roof_on = false"],
  ]) {
    await state.options.select(index);
    state.options.apply();
    const brief = project.sources["brief.slopifc"];
    assert.ok(brief.includes(setting));
    assert.ok(brief.includes("cabinet_kw = 9"));
    assert.ok(brief.includes("landscape = false"));
  }
  assert.ok(project.sources["brief.slopifc"].includes("racks_per_row = 24"));
  assert.ok(project.sources["brief.slopifc"].includes("hall_b = true"));
  await state.options.select(0);
  state.options.apply();
  assert.deepEqual(project.sources, files);
});

test("switching options keeps a return path, persists named edits and ignores stale results", async () => {
  const { entry: file, files } = await open(alder);
  const project = { ...alder, file, was: files, sources: files, good: files };
  const state = {},
    button = { setAttribute() {} },
    saved = new Map();
  let save;
  const refresh = alternatives({
    button,
    current: () => project,
    key: (p) => p.entry,
    show: (update) => Object.assign(state, update),
    compile: (_, data) => make.impact(data),
    storageArea: {
      getItem: (k) => saved.get(k),
      setItem: (k, v) => saved.set(k, v),
    },
    note: (error) => {
      if (error) assert.fail(error);
    },
    edit: (p, next) => {
      p.sources = p.good = next;
    },
    askText: (_q, _v, _action, use) => {
      save = use;
    },
  });
  await button.onclick();
  assert.deepEqual(state.options.names, [
    "On disk",
    "Wider house",
    "No garage",
  ]);
  await state.options.select(1);
  state.options.apply();
  await refresh();
  assert.equal(state.impact.from, "Previous edits");
  assert.equal(state.impact.schedule.length, 9);
  state.options.save();
  await save("My option");
  assert.equal(
    JSON.parse(saved.get("options " + alder.entry))[0].name,
    "My option",
  );
  await state.options.select(2);
  state.options.apply();
  await refresh();
  assert.match(project.sources["lib/datums.slopifc"], /^width = 11m$/m);
  assert.match(project.sources["lib/datums.slopifc"], /^garage = false$/m);
  state.options.apply();
  await refresh();
  assert.match(project.sources["lib/datums.slopifc"], /^width = 13m$/m);
  const stale = state.options.select(2);
  button.onclick();
  await stale;
  assert.equal(state.impact, undefined);
  assert.equal(state.options, undefined);
});

test("linked windows follow a door in the preview and keep a clear pier", async () => {
  const { entry, files } = await open({
    from: "examples",
    entry: "components/constraints.slopifc",
  });
  const project = (x) => ({
    entry,
    sources: {
      [entry]: files[entry].replace(
        "door_centre = 1.5m",
        "door_centre = " + x + "m",
      ),
    },
  });
  const meta = ({ entry, sources }) => {
    const b = Buffer.from(make.preview({ entry, sources }));
    return JSON.parse(b.subarray(4, b.readUInt32LE(0) + 4));
  };
  const a = meta(project(1.5)),
    b = meta(project(2));
  assert.equal(a.constraints.length, 3);
  for (const rule of a.constraints) {
    const edited = withoutRule(files[entry], rule);
    assert.ok(edited, rule.first);
    assert.equal(
      meta({ entry, sources: { [entry]: edited } }).constraints.length,
      2,
    );
  }
  assert.deepEqual(
    b.products.map((p) => p.guid),
    a.products.map((p) => p.guid),
  );
  const before = make.measure(project(1.5)),
    after = make.measure(project(2));
  // Moving a cut changes the host's triangulation, including its first vertex.
  const span = ({ points }) => {
    const xs = points.filter((_, i) => i % 3 === 0);
    return [Math.min(...xs), Math.max(...xs)];
  };
  const hits = new Set();
  for (const p of a.products) {
    if (!before.has(p.guid)) continue;
    const start = span(before.get(p.guid));
    const end = span(after.get(p.guid));
    const moved = ["upper/above", "front/near", "front/door"].includes(
      p.anchor,
    );
    for (const i of [0, 1])
      assert.ok(Math.abs(end[i] - start[i] - (moved ? 0.5 : 0)) < 1e-5, p.name);
    hits.add(p.anchor);
  }
  for (const expected of [
    "front/near",
    "front/far",
    "front/door",
    "upper/above",
  ])
    assert.ok(hits.has(expected));
  assert.equal(
    Buffer.compare(
      Buffer.from(make.orders(project(1.5))),
      Buffer.from(make.orders(project(2))),
    ),
    0,
  );
  assert.match(
    wrong(project(2.5)),
    /front\/near to front\/far.*400 mm.*600 mm.*200 mm/,
  );
});
test("a picked frame uses its opening and the generated constraint is reversible", async () => {
  const { entry, files } = await open(alder);
  for (const relation of ["centre", "min", "max", "gap", "minimum"]) {
    const rule = expression("lower", "upper", "x", relation, 75);
    const source = appendRule(
      'p = part(kind: :column, body: box(1m,1m,1m))\r\nassemble(lower:p,upper:p |> move(2m,0m)) |> project(identity: "keep")\r\n',
      rule,
    );
    const bytes = Buffer.from(
      make.preview({ entry, sources: { [entry]: source } }),
    );
    const {
      constraints: [applied],
    } = JSON.parse(bytes.subarray(4, 4 + bytes.readUInt32LE(0)));
    assert.equal(applied.line, 3);
    assert.equal(withoutRule(source, applied), source.split("  |>")[0]);
    assert.equal(
      withoutRule(source.trimEnd() + " # an edit", applied),
      undefined,
    );
  }
  const rule = expression(
    "ground/outside/south/W01",
    "first/outside/south/W05",
    "x",
    "centre",
    150,
  );
  const root = appendRule(files[entry], rule);
  const bytes = Buffer.from(
    make.preview({ entry, sources: { ...files, [entry]: root } }),
  );
  const h = JSON.parse(bytes.subarray(4, 4 + bytes.readUInt32LE(0)));
  assert.equal(
    h.products.find((p) => p.name.endsWith("W05/fill/frame")).anchor,
    "first/outside/south/W05",
  );
  assert.equal(withoutRule(root, h.constraints[0]), files[entry]);
  assert.throws(() => expression("same", "same", "x", "gap", 100), /different/);
});

test("a failed single edit names the helper and caller, and suggests only a value that builds", async () => {
  const { entry, files: good } = await open(alder);
  const file = "lib/datums.slopifc";
  const sources = {
    ...good,
    [file]: good[file].replace("depth = 9m", "depth = 6m"),
  };
  const failure = located(wrong({ entry, sources }));
  assert.match(failure.message, /depth is -365 mm/);
  assert.equal(failure.caller.file, "lib/spaces.slopifc");
  assert.equal(failure.place.file, file);
  const input = editedParameter(good, sources);
  assert.equal(input.name, "depth");
  const proposed = (value) => ({
    entry,
    sources: {
      ...sources,
      [file]:
        sources[file].slice(0, input.from) +
        value +
        sources[file].slice(input.to),
    },
  });
  const suggestion = await nearby(
    input,
    (v) => {
      try {
        make.preview(proposed(v));
        return true;
      } catch {
        return false;
      }
    },
    () => true,
  );
  assert.ok(+suggestion > 6 && +suggestion < 9);
  assert.ok(make.preview(proposed(suggestion)).byteLength > 0);
  assert.equal(
    editedParameter(good, { ...sources, [entry]: good[entry] + "\n" }),
    undefined,
  );
  assert.equal(
    await nearby(
      input,
      () => true,
      () => false,
    ),
    undefined,
  );
  assert.equal(
    await nearby(
      input,
      () => false,
      () => true,
    ),
    undefined,
  );
  assert.match(
    wrong({
      entry,
      sources: {
        ...good,
        [file]: good[file].replace("outer = 315mm", "outer = 200mm"),
      },
    }),
    /Mineral wool.*-15 mm/,
  );
  assert.match(
    wrong({
      entry,
      sources: {
        ...good,
        [file]: good[file].replace("going = 250mm", "going = 400mm"),
      },
    }),
    /rooms\/F01.*edges .*cross or touch/,
  );
});

function featureOf(frame, name, feature) {
  const edge = frame.references.find(
    (r) => r.name === name && r.feature === feature,
  );
  assert.ok(edge, name + "." + feature);
  return edge;
}
function samePoint(actual, expected) {
  for (let i = 0; i < 3; i++)
    assert.ok(
      Math.abs(actual[i] - expected[i]) < 1e-7,
      `${actual} vs ${expected}`,
    );
}

test("jamb picks use wall coordinates and pinning the other jamb reverses the move", async () => {
  const example = { from: "examples", entry: "components/jambs.slopifc" };
  const { entry, files } = await open(example);
  const original = files[entry];
  const ids = (await scene(example)).products.map((p) => p.guid);
  for (const degrees of [0, 30, 90, 150, 180]) {
    const radians = (degrees * Math.PI) / 180;
    const along = (x, z) => [x * Math.cos(radians), x * Math.sin(radians), z];
    for (const pin of [false, true]) {
      const source = original
        .replace("angle = 30deg", "angle = " + degrees + "deg")
        .replace("pin_window = false", "pin_window = " + pin);
      const frame = await scene(example, () => ({ [entry]: source }));
      const door = featureOf(frame, "front/entry", "end_jamb");
      const window = featureOf(frame, "front/view", "start_jamb");
      const first = featureOf(frame, "front/entry", "end_head");
      const second = featureOf(frame, "front/view", "start_head");
      assert.deepEqual(
        frame.products.map((p) => p.guid),
        ids,
      );
      samePoint(first.a, along(pin ? 3.8 : 2, 2.1));
      samePoint(second.a, along(pin ? 4.1 : 2.3, 2.1));
      samePoint(
        window.b.map((n, i) => n - door.b[i]),
        along(0.3, 0),
      );
      assert.equal(
        frame.references.filter(
          (r) => r.name === door.name && r.feature === door.feature,
        ).length,
        2,
      );
      assert.ok(!frame.products.find((p) => p.name === window.name).dimensions);
      assert.ok(
        make.ifc({ entry, sources: { [entry]: source } }).byteLength > 0,
      );
    }
  }
  const contradiction = appendRule(
    original,
    'fix(ref("front/view").start_jamb)',
  );
  assert.match(
    wrong({ entry, sources: { [entry]: contradiction } }),
    /front\/entry.*front\/view.*1800 mm/,
  );
});

test("wall returns solve angles, endpoints and opening dimensions before creating the frame", async () => {
  const example = { from: "examples", entry: "components/returns.slopifc" };
  const frame = await scene(example, (files) =>
    Object.fromEntries(
      Object.entries(files).map(([name, src]) => [
        name,
        src
          .replace("frontage = 6m", "frontage = 7m")
          .replace("width = 1.5m", "width = 1.7m"),
      ]),
    ),
  );
  samePoint(featureOf(frame, "west", "start").a, [0, 0, 0]);
  samePoint(featureOf(frame, "west", "end").a, [0, 3.5, 0]);
  samePoint(featureOf(frame, "east", "end").a, [7, 3.5, 0]);
  for (const opening of ["front/first", "front/second"]) {
    const a = featureOf(frame, opening, "start_sill").a;
    const b = featureOf(frame, opening, "end_head").a;
    samePoint(
      b.map((n, i) => n - a[i]),
      [1.7, 0, 1.2],
    );
    assert.deepEqual(
      frame.products.find((p) => p.name === opening).dimensions,
      ["width", "height"],
    );
  }
});

test("the editor writes semantic names, preserves project identity and can remove every generated relation", () => {
  const entry = "test.slopifc";
  const base =
    'a = part(kind: :column, body: box(1m, 1m, 2m))\nassemble(west:a,east:a |> move(2m,0m)) |> project(identity: "edges")\n';
  const build = (source) => {
    const b = Buffer.from(
      make.preview({ entry, sources: { [entry]: source } }),
    );
    return JSON.parse(b.subarray(4, 4 + b.readUInt32LE(0)));
  };
  const original = build(base);
  for (const [kind, a, b, value] of [
    ["fix", undefined, undefined, 0],
    ["fix", "min_x", undefined, 0],
    ["constrain", "max_x", "min_x", 250],
    ["align", "top", "top", -50],
    ["coincident", "centre", "centre", 0],
    ["parallel", "axis", "axis", 0],
    ["perpendicular", "axis", "axis", 0],
    ["equal", "width", "height", 0],
  ]) {
    const rule = relationship(
      { name: "west", feature: a },
      { name: "east", feature: b },
      kind,
      value,
    );
    const source = appendRule(base, rule);
    const frame = build(source);
    const [r] = frame.constraints;
    assert.equal(r.kind, kind);
    assert.equal(r.first_feature, a ?? null);
    assert.equal(r.second_feature, b ?? null);
    assert.equal(withoutRule(source, r), base);
    assert.equal(
      withoutRule(source.trimEnd() + " # keep this note", r),
      undefined,
    );
    assert.deepEqual(
      frame.products.map((p) => p.guid),
      original.products.map((p) => p.guid),
    );
  }
  assert.throws(
    () =>
      relationship(
        { name: "west", feature: "top)" },
        { name: "east", feature: "top" },
        "align",
      ),
    /feature/,
  );
});

// Register cleanup after the tests. If a name filter skips all the imported
// tests, Node 22 can run an earlier after hook before setup has even started.
after(async () => {
  await stop(server);
  if (outside) await rm(outside, { recursive: true, force: true });
});
