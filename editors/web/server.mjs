import { createServer } from "node:http";
import {
  existsSync,
  readdirSync,
  readFileSync,
  realpathSync,
  statSync,
} from "node:fs";
import { basename, dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { issuedFiles } from "./issued.mjs";
import {
  inside,
  list,
  locate,
  open,
  Refused,
  save,
  saveCopy,
} from "./projects.js";

const here = dirname(fileURLToPath(import.meta.url));
// package.mjs sets import.meta.portable when bundling this server.
const root = realpathSync.native(
  import.meta.portable ? here : resolve(here, "../.."),
);
const tools = join(root, import.meta.portable ? "wasm" : "zig-out/bin");
const chosen =
  process.argv[2] && resolve(process.env.INIT_CWD ?? "", process.argv[2]);
function stopWith(message) {
  console.error(message);
  process.exit(1);
}
if (import.meta.portable && parseInt(process.versions.node, 10) < 22)
  stopWith("This playground needs Node.js 22 or later. Found " + process.version);
if (
  !["slopifc-compiler.wasm", "slopifc-lsp.wasm"].every((file) =>
    existsSync(join(tools, file)),
  )
)
  stopWith(
    import.meta.portable
      ? "Missing WebAssembly files. Unpack the whole playground folder."
      : "Build the compiler first: zig build playground -Dsdk=PATH",
  );
if (chosen && !statSync(chosen, { throwIfNoEntry: false })?.isDirectory())
  stopWith("There is no folder " + chosen);

const examples = realpathSync.native(join(root, "examples"));
const readOnly = import.meta.portable ? root : examples;
let folder = chosen ? realpathSync.native(chosen) : null;
if (folder && (folder === readOnly || inside(readOnly, folder))) {
  console.log(
    import.meta.portable
      ? "The playground package is read-only. Choose a project folder outside it to save."
      : "The examples are read-only. Start with another folder to save.",
  );
  folder = null;
}
const starter = `import "std:roofs" as roofs
import "std:windows" as windows

length = 6m
depth = 4m
height = 2.6m
thick = 300mm
pitch = 40deg

brick = material("Brick", appearance: rgb(176, 122, 98))
slate = material("Slate", appearance: rgb(92, 98, 104))

ground = level("Ground", 0m)
plan = rect(length, depth)
base = rect(length + thick, depth + thick) |> move(-thick / 2, -thick / 2)
window = windows.window(length / 3, 1.2m, panes: 3)
roof = roofs.gable(plan, ground + height, pitch,
  overhang: 2 * thick, material: slate)

assemble(
  roof: roof,
  floor: base |> slab(200mm, top: ground, material: "Concrete"),
  walls: plan |> walls(thick, from: ground, to: roof, material: brick)
    |> host(south: {window: window |> at(length / 2)}))
`;
// The text of the libraries inside the compiler, for reading and copying.
const library = {};
for (const name of readdirSync(join(root, "lib/std")))
  library["std:" + basename(name, ".slopifc")] = readFileSync(
    join(root, "lib/std", name),
    "utf8",
  ).replaceAll("\r\n", "\n");
// Where each example stands in the navigation.
const catalogue = JSON.parse(
  readFileSync(join(examples, "library.json"), "utf8"),
);
const place = ({ from }) => {
  if (from === "examples") return examples;
  if (from === "folder" && folder) return folder;
  throw new Refused("Unknown project");
};
// Opening a parent folder must still leave the packaged files alone.
const skipOf = ({ from }) => (from === "examples" ? undefined : readOnly);
// A new model has no file yet.
const isNew = ({ from }) => from === "new";
const entryOf = (project) =>
  isNew(project)
    ? join(folder ?? root, "untitled.slopifc")
    : locate(place(project), project.entry, skipOf(project));

// One save after another, so that each sees what the last one wrote.
let saving = Promise.resolve();
const inTurn = (work) => {
  const turn = saving.then(work);
  saving = turn.catch(() => {});
  return turn;
};

// Every request but the page itself. `project` is { from, entry }.
const issued = issuedFiles(root);
const actions = {
  "/list": async () => ({
    folder,
    reedBankIssue: issued.size > 0,
    library,
    catalogue,
    projects: folder ? await list(folder, readOnly) : [],
    examples: await list(examples),
  }),
  "/open": async ({ project, also, recover }) =>
    isNew(project)
      ? {
          title: "Untitled",
          entry: "untitled.slopifc",
          files: { "untitled.slopifc": starter },
        }
      : open(
          place(project),
          project.entry,
          skipOf(project),
          Array.isArray(also) ? also : [],
          project.from === "folder" && recover === true,
        ),
  "/save": async ({ project, files, name }) => {
    if (!folder)
      throw new Refused(
        "Start the playground with your folder to save in it.",
        409,
      );
    if (project.from === "folder")
      return inTurn(() => save(folder, project.entry, files, readOnly));
    const entry = basename(await entryOf(project));
    return inTurn(() => saveCopy(folder, name, entry, files, readOnly));
  },
};
const mime = {
  html: "text/html",
  css: "text/css",
  js: "text/javascript",
  ico: "image/x-icon",
  woff2: "font/woff2",
  wasm: "application/wasm",
  pdf: "application/pdf",
  csv: "text/csv;charset=utf-8",
};
const pages = new Map([["/favicon.ico", [mime.ico, ""]]]);
const page = (name, data, path = "/" + name) =>
  pages.set(path, [mime[name.split(".").at(-1)], data]);
for (const [path, data] of issued) page(path, data);
if (import.meta.portable) {
  for (const name of ["app.js", "app.css", "worker.js"])
    page(name, readFileSync(join(here, name)));
} else {
  const { buildClient } = await import("./build.mjs");
  for (const { path, contents } of buildClient().outputFiles)
    page(basename(path), contents);
}
for (const font of [
  "host-grotesk-latin-wght-normal.woff2",
  "fragment-mono-latin-400-normal.woff2",
])
  page(font, readFileSync(join(here, "fonts", font)));
page("language.wasm", readFileSync(join(tools, "slopifc-lsp.wasm")));
page("compiler.wasm", readFileSync(join(tools, "slopifc-compiler.wasm")));
page("style.css", readFileSync(join(here, "style.css")));
page("index.html", readFileSync(join(here, "index.html")), "/");

let running = 0,
  address,
  origin;
const server = createServer(async (req, res) => {
  const send = (code, type, data) => {
    if (res.destroyed) return;
    res.writeHead(code, {
      "Content-Type": type,
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
      "Content-Security-Policy":
        "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self' 'unsafe-inline'; frame-ancestors 'self'; base-uri 'none'; object-src 'none'",
    });
    res.end(data);
  };
  const reply = (code, value) =>
    send(code, "application/json", JSON.stringify(value));
  if (req.headers.host !== address)
    return reply(403, { message: "Local requests only" });
  const path = req.url.split("?")[0];
  if (req.method === "GET" && pages.has(path))
    return send(200, ...pages.get(path));
  if (req.method !== "POST" || !Object.hasOwn(actions, req.url))
    return reply(404, { message: "Not found" });
  if (
    req.headers.origin !== origin ||
    req.headers["content-type"] !== "application/json"
  )
    return reply(403, { message: "Use this local editor" });
  if (running >= 6) return reply(429, { message: "Too many active requests" });
  running++;
  try {
    let size = 0;
    const chunks = [];
    for await (const b of req) {
      size += b.length;
      if (size > 8 << 20) throw new Refused("Project too large", 413);
      chunks.push(b);
    }
    const body = JSON.parse(Buffer.concat(chunks));
    // A page from an earlier start can have another folder in mind.
    if (("folder" in body || req.url === "/save") && body.folder !== folder)
      throw new Refused(
        "The playground was started again with another folder. Reload this page.",
        409,
      );
    reply(200, await actions[req.url]({ project: {}, files: {}, ...body }));
  } catch (e) {
    const known = e instanceof Refused;
    if (!known && !e.code) console.error(e);
    const message = known
      ? e.message
      : e.code === "ENOENT"
        ? "That file is no longer there"
        : "Could not do that: " + (e.code ?? "invalid request");
    reply(known ? e.status : 400, { message, ...e.details });
  } finally {
    running--;
  }
});
server.on("error", (error) => {
  if (error.code === "EADDRINUSE")
    stopWith(
      "The local port is already in use. Close the other playground window or set SLOPIFC_PORT to another port and try again.",
    );
  throw error;
});
server.listen(Number(process.env.SLOPIFC_PORT || 42741), "127.0.0.1", () => {
  address = "127.0.0.1:" + server.address().port;
  origin = "http://" + address;
  console.log("slopifc playground " + origin + (folder ? "  " + folder : ""));
  process.send?.(origin);
});
function stop() {
  server.close();
  server.closeAllConnections();
}
for (const sig of ["SIGINT", "SIGTERM", "disconnect"]) process.on(sig, stop);
