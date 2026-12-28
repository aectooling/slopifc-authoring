import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { fork } from "node:child_process";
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
import { describe, isEntry, startOf } from "./projects.js";
import { dropDraft, keepDraft, merge } from "./drafts.js";
import { change, located, numberBefore } from "./errors.js";
import { importAt, useCopy } from "./library.js";
import { parameters, rangeOf, written } from "./parameters.js";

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
after(async () => {
  await stop(server);
  await rm(outside, { recursive: true, force: true });
});

const post = (action, body, headers = {}, to = origin) =>
  fetch(to + "/" + action, {
    method: "POST",
    headers: { "Content-Type": "application/json", Origin: to, ...headers },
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
async function scene(project, edit = (files) => files) {
  const { files } = await open(project);
  const bytes = Buffer.from(
    await (
      await ok("preview", { project, sources: edit(files) })
    ).arrayBuffer(),
  );
  return JSON.parse(bytes.subarray(4, 4 + bytes.readUInt32LE(0)));
}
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
test("sliders and switches are the plain lines at the margin of a file", () => {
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
  assert.deepEqual(found[0].limits, { low: 4, high: 40 });
  assert.equal(found[0].note, "Including the podium.");
});
test("a slider has a sensible range and writes a clean number", () => {
  const range = (text) => {
    const { low, high, step } = rangeOf(parameters("x = " + text)[0]);
    return [low, high, step];
  };
  assert.deepEqual(range("20 in 4 .. 40"), [4, 40, 1]);
  assert.deepEqual(range("20"), [10, 40, 1]);
  assert.deepEqual(range("3.15m in 2.6m .. 4.5m"), [2.6, 4.5, 0.01]);
  assert.deepEqual(range("11m"), [5, 22, 0.2]);
  assert.deepEqual(range("317mm"), [140, 640, 1]);
  assert.deepEqual(range("60deg"), [30, 90, 1]);
  assert.deepEqual(range("-2m"), [-4, -1, 0.05]);
  assert.deepEqual(range("0m"), [0, 1, 0.02]);
  // Every number a slider can stop at is one it can write and read again.
  for (const text of ["0.02", "3.15m", "7", "-1.85m", "250mm", "2.0", "0.0"]) {
    const p = parameters("x = " + text)[0];
    const r = rangeOf(p);
    assert(r.low <= p.value && p.value <= r.high && r.low < r.high, text);
    const steps = (p.value - r.low) / r.step;
    assert(Math.abs(steps - Math.round(steps)) < 1e-6, text);
    for (let v = r.low; v <= r.high; v += r.step) {
      const again = parameters("x = " + written(v, r, p) + p.unit)[0];
      assert(Math.abs(again.value - v) < 1e-9, text + " at " + v);
      assert.equal(
        again.decimals > 0,
        p.unit ? again.decimals > 0 : p.decimals > 0,
      );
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
  const { files } = await open(alder);
  const { message } = await refused(422, "preview", {
    project: alder,
    sources: to("3.1deg")(files),
  });
  const { place, message: text } = located(message);
  assert.equal(place.file, file);
  assert.match(files[file].split("\n")[place.line - 1], /storey_height/);
  assert.match(text, /^level expects a name and length/);
  const ifc = await (
    await ok("export", { project: alder, sources: to("3.1m")(files) })
  ).text();
  assert.match(ifc, /=IFCBUILDINGSTOREY\(.*'Loft'.*6\.2\);/);
});
test("the language server answers for unsaved text", async () => {
  const { files } = await open(alder);
  const file = "lib/datums.slopifc";
  const ask = async (method, line, character) =>
    (
      await ok("ask", {
        project: alder,
        sources: files,
        question: { method, file, position: { line, character } },
      })
    ).json();
  const line = files[file]
    .split("\n")
    .findIndex((l) => l.startsWith("ground ="));
  assert.match(
    (await ask("hover", line, 11)).contents.value,
    /level\(name, elevation\)/,
  );
  assert((await ask("completion", line, 11)).some((o) => o.label === "level"));
  const help = await ask(
    "signatureHelp",
    line,
    files[file].split("\n")[line].length - 1,
  );
  assert.equal(help.signatures[0].activeParameter, 1);
});
test("a new model builds before it has a file", async () => {
  const { products } = await scene(fresh);
  const kinds = new Set(products.map((p) => p.kind));
  for (const kind of ["IfcWall", "IfcSlab", "IfcRoof", "IfcWindow"])
    assert(kinds.has(kind), kind);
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
  const { message } = await refused(422, "preview", {
    project: fresh,
    sources: { [fresh.entry]: files[fresh.entry].replace("40deg", "90deg") },
  });
  const failure = located(message);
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
  assert.equal(
    importAt('import "../b.slopifc" as b', "lib/a.slopifc"),
    "b.slopifc",
  );
  assert.equal(
    importAt('  import "./c/b.slopifc" as b', "lib/a.slopifc"),
    "lib/c/b.slopifc",
  );
  assert.equal(
    importAt('import "std:roofs" as r', "lib/a.slopifc"),
    "std:roofs",
  );
  assert.equal(importAt("roofs = 1m", "a.slopifc"), undefined);
});
test("saving writes the edited files and keeps their line endings", async () => {
  const { projects } = await (await ok("list", {})).json();
  assert.deepEqual(projects, [
    {
      entry: "frame.slopifc",
      files: 2,
      title: "Garden frame",
      about: "Two posts",
    },
  ]);
  const { files, stamps } = await open(mine);
  const was = files["frame.slopifc"];
  const text = was.replace("Two posts", "One post");
  await ok("save", {
    project: mine,
    files: { "frame.slopifc": { text, stamp: stamps["frame.slopifc"] } },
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
test("of two saves at the same time from the same text, one is refused", async () => {
  const { files, stamps } = await open(mine);
  const saves = await Promise.all(
    ["# one\n", "# two\n", "# three\n"].map((more) =>
      post("save", {
        project: mine,
        files: { [sizes]: { text: files[sizes] + more, stamp: stamps[sizes] } },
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
test("a tab removes only a draft that it wrote or loaded", () => {
  const drafts = new Map();
  const storage = {
    getItem: (k) => drafts.get(k) ?? null,
    setItem: (k, v) => drafts.set(k, v),
    removeItem: (k) => drafts.delete(k),
  };
  const tab = (text, draft = null) => ({
    sources: { a: text },
    was: { a: "disk" },
    stamps: { a: "1" },
    draft,
  });
  const one = tab("one"),
    two = tab("two");
  keepDraft(storage, "k", one);
  two.sources.a = "disk";
  keepDraft(storage, "k", two);
  assert.equal(JSON.parse(drafts.get("k")).a.text, "one");
  // A tab that shows that draft can undo it.
  dropDraft(storage, "k", tab("disk", drafts.get("k")));
  assert.equal(drafts.size, 0);
  keepDraft(storage, "k", one);
  one.sources.a = "disk";
  keepDraft(storage, "k", one);
  assert.equal(drafts.size, 0);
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
  await ok("preview", { project: mine, sources: p.sources });
  const files = { [sizes]: { text, stamp: p.stamps[sizes] } };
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
    await refused(403, "preview", { project: mine, sources: { [file]: "x" } });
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
