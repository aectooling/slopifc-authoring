import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { fork } from "node:child_process";
import { once } from "node:events";
import {
  mkdir,
  mkdtemp,
  readFile,
  rm,
  symlink,
  writeFile,
} from "node:fs/promises";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, isEntry } from "./projects.js";
import { change, numberBefore } from "./errors.js";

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
  server = fork(new URL("./server.mjs", import.meta.url), [folder], {
    env: { ...process.env, SLOPIFC_PORT: "0" },
    windowsHide: true,
  });
  [origin] = await once(server, "message", {
    signal: AbortSignal.timeout(10000),
  });
});
after(async () => {
  if (server?.connected) {
    const end = once(server, "exit");
    server.disconnect();
    await end;
  }
  await rm(outside, { recursive: true, force: true });
});

const post = (action, body, headers = {}) =>
  fetch(origin + "/" + action, {
    method: "POST",
    headers: { "Content-Type": "application/json", Origin: origin, ...headers },
    body: JSON.stringify(body),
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
const alder = { from: "examples", entry: "scratch/alder/house.slopifc" };
const onDisk = (file) => readFile(join(folder, file), "utf8");

test("every example found in the folder builds, and points into its own files", async () => {
  const { examples } = await (await ok("list", {})).json();
  assert(examples.length > 5);
  for (const { entry, title } of examples) {
    assert(title);
    const project = { from: "examples", entry };
    const { files } = await open(project);
    const { products } = await scene(project);
    assert(products.length > 0, entry);
    for (const { source } of products)
      if (source) assert(source.path in files, entry);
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
  assert.match(message, /^lib[\\/]datums\.slopifc:\d+:\d+ .*length/);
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
  assert.match(
    (await ask("hover", 2, 11)).contents.value,
    /level\(name, elevation\)/,
  );
  assert((await ask("completion", 2, 11)).some((o) => o.label === "level"));
  const line = files[file]
    .split("\n")
    .findIndex((l) => l.startsWith("ground ="));
  const help = await ask(
    "signatureHelp",
    line,
    files[file].split("\n")[line].length - 1,
  );
  assert.equal(help.signatures[0].activeParameter, 1);
});
test("a new model builds before it has a file", async () => {
  const { products } = await scene({ from: "new", entry: "untitled.slopifc" });
  assert.equal(products.length, 2);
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
  const { files } = await open(mine);
  const was = files["frame.slopifc"];
  const text = was.replace("Two posts", "One post");
  await ok("save", {
    project: mine,
    files: { "frame.slopifc": { text, was } },
  });
  assert.equal(await onDisk("frame.slopifc"), text.replaceAll("\n", "\r\n"));
  assert.equal((await open(mine)).files["frame.slopifc"], text);
});
test("a file that changed on disk is not overwritten, nor is any other", async () => {
  const { files } = await open(mine);
  const edit = (f) => ({ text: files[f] + "# mine\n", was: files[f] });
  await writeFile(join(folder, "lib/sizes.slopifc"), "height = 4m\n");
  const before = await onDisk("frame.slopifc");
  const both = {
    "frame.slopifc": edit("frame.slopifc"),
    "lib/sizes.slopifc": edit("lib/sizes.slopifc"),
  };
  const conflict = await refused(409, "save", { project: mine, files: both });
  assert.equal(conflict.file, "lib/sizes.slopifc");
  assert.equal(conflict.disk, "height = 4m\n");
  assert.equal(await onDisk("lib/sizes.slopifc"), "height = 4m\n");
  assert.equal(await onDisk("frame.slopifc"), before);
  both["lib/sizes.slopifc"].was = conflict.disk;
  await ok("save", { project: mine, files: both });
  assert.match(await onDisk("lib/sizes.slopifc"), /# mine/);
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
  const fresh = { from: "new", entry: "untitled.slopifc" };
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
      files: { [file]: { text: "x", was: "width = 1m\n" } },
    });
    await refused(403, "save", {
      project: mine,
      files: { [file]: { text: "x", was: null } },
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
