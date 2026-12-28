import { createServer } from "node:http";
import { execFile } from "node:child_process";
import {
  existsSync,
  readdirSync,
  readFileSync,
  realpathSync,
  statSync,
} from "node:fs";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { basename, dirname, join, relative, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { buildSync } from "esbuild";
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
const root = realpathSync.native(resolve(here, "../.."));
const suffix = process.platform === "win32" ? ".exe" : "";
const tools = [join(root, "zig-out/bin"), join(here, "../vscode/dist")].find(
  (d) => existsSync(join(d, "slopifc-lsp" + suffix)),
);
const chosen =
  process.argv[2] && resolve(process.env.INIT_CWD ?? "", process.argv[2]);
function stopWith(message) {
  console.error(message);
  process.exit(1);
}
if (!tools) stopWith("Build the compiler first: zig build -Dsdk=PATH");
if (chosen && !statSync(chosen, { throwIfNoEntry: false })?.isDirectory())
  stopWith("There is no folder " + chosen);

const examples = realpathSync.native(join(root, "examples"));
let folder = chosen ? realpathSync.native(chosen) : null;
if (folder && (folder === examples || inside(examples, folder))) {
  console.log("The examples are read-only. Start with another folder to save.");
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
const place = ({ from }) => {
  if (from === "examples") return examples;
  if (from === "folder" && folder) return folder;
  throw new Refused("Unknown project");
};
// A folder that contains the examples does not own them.
const skipOf = ({ from }) => (from === "examples" ? undefined : examples);
// A new model has no file yet. The compiler reads it from memory.
const isNew = ({ from }) => from === "new";
const entryOf = (project) =>
  isNew(project)
    ? join(folder ?? root, "untitled.slopifc")
    : locate(place(project), project.entry, skipOf(project));

function native(command, args, stdin, signal) {
  return new Promise((ok, fail) => {
    const options = {
      windowsHide: true,
      signal,
      cwd: root,
      timeout: 12000,
      encoding: "buffer",
      maxBuffer: 128 << 20,
    };
    const proc = execFile(
      join(tools, command + suffix),
      args,
      options,
      (err, out, stderr) => {
        if (err)
          fail(
            new Refused(
              stderr?.toString().trim() || "The compiler did not answer.",
              422,
            ),
          );
        else ok(out);
      },
    );
    proc.stdin.on("error", () => {});
    proc.stdin.end(stdin);
  });
}
// One short-lived language server per question keeps browser tabs independent.
async function ask(base, entry, overlays, { method, file, position }, signal) {
  if (!["completion", "hover", "signatureHelp"].includes(method))
    throw new Refused("Unknown request");
  const uri = (path) => pathToFileURL(path).href;
  const path = await locate(base, file),
    active = overlays.find((o) => o.path === path);
  if (
    !active ||
    ![position?.line, position?.character].every(
      (n) => Number.isInteger(n) && n >= 0 && n <= 1 << 20,
    )
  )
    throw new Refused("Invalid cursor");
  let input = "";
  const send = (method, params, id) => {
    const body = JSON.stringify({ jsonrpc: "2.0", method, params, id });
    input += `Content-Length: ${Buffer.byteLength(body)}\r\n\r\n${body}`;
  };
  send(
    "initialize",
    { processId: process.pid, rootUri: uri(base), capabilities: {} },
    1,
  );
  send("initialized", {});
  for (const { path, source } of overlays)
    if (
      path === entry ||
      path === active.path ||
      source !== (await readFile(path, "utf8").catch(() => null))
    )
      send("textDocument/didOpen", {
        textDocument: {
          uri: uri(path),
          languageId: "slopifc",
          version: 1,
          text: source,
        },
      });
  send(
    "textDocument/" + method,
    { textDocument: { uri: uri(active.path) }, position },
    2,
  );
  send("shutdown", null, 3);
  send("exit", null);
  const bytes = await native("slopifc-lsp", [], input, signal);
  for (let at = 0; at < bytes.length; ) {
    const end = bytes.indexOf("\r\n\r\n", at);
    if (end < 0) break;
    at =
      end +
      4 +
      Number(
        bytes.toString("ascii", at, end).match(/Content-Length:\s*(\d+)/i)?.[1],
      );
    const reply = JSON.parse(bytes.toString("utf8", end + 4, at));
    if (reply.id === 2) return reply.result ?? null;
  }
  throw new Refused("No language server reply.", 422);
}
async function build(base, entry, overlays, signal) {
  const scene = await native(
    "slopifc-authoring",
    ["preview", entry],
    JSON.stringify(overlays),
    signal,
  );
  const end = 4 + scene.readUInt32LE(0);
  const head = JSON.parse(scene.subarray(4, end));
  const known = new Map(
    overlays.map(({ path }) => [
      path,
      relative(base, path).replaceAll("\\", "/"),
    ]),
  );
  for (const p of head.products)
    for (const at of ["source", "caller"]) {
      const path = p[at]?.path;
      if (known.has(path)) p[at].path = known.get(path);
      else if (!(path in library)) p[at] = null;
    }
  const json = Buffer.from(JSON.stringify(head));
  const prefix = Buffer.alloc(4 + Math.ceil(json.length / 4) * 4, 32);
  prefix.writeUInt32LE(prefix.length - 4);
  json.copy(prefix, 4);
  return Buffer.concat([prefix, scene.subarray(end)]);
}
async function ifc(entry, overlays, signal) {
  const folder = await mkdtemp(join(tmpdir(), "slopifc-export-"));
  try {
    const target = join(folder, "ifc");
    await native(
      "slopifc-authoring",
      ["build-buffers", entry, "-o", target],
      JSON.stringify(overlays),
      signal,
    );
    return await readFile(join(target, "model.ifc"));
  } finally {
    await rm(folder, { recursive: true, force: true });
  }
}

// One save after another, so that each sees what the last one wrote.
let saving = Promise.resolve();
const inTurn = (work) => {
  const turn = saving.then(work);
  saving = turn.catch(() => {});
  return turn;
};

// Every request but the page itself. `project` is { from, entry }.
const actions = {
  "/list": async () => ({
    folder,
    library,
    projects: folder ? await list(folder, examples) : [],
    examples: await list(examples),
  }),
  "/open": async ({ project, also }) =>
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
        ),
  "/save": async ({ project, files, name }) => {
    if (!folder)
      throw new Refused(
        "Start the playground with your folder to save in it.",
        409,
      );
    if (project.from === "folder")
      return inTurn(() => save(folder, project.entry, files, examples));
    const entry = basename(await entryOf(project));
    return inTurn(() => saveCopy(folder, name, entry, files, examples));
  },
};
for (const route of ["/preview", "/ask", "/export"])
  actions[route] = async ({ project, sources, question }, signal) => {
    const entry = await entryOf(project),
      base = dirname(entry);
    const overlays = [];
    for (const [file, source] of Object.entries(sources)) {
      if (typeof source !== "string" || source.length > 1 << 20)
        throw new Refused("Invalid document");
      const path = await locate(base, file, skipOf(project));
      overlays.push({ path, source });
    }
    try {
      if (route === "/ask")
        return await ask(base, entry, overlays, question, signal);
      return await (route === "/preview"
        ? build(base, entry, overlays, signal)
        : ifc(entry, overlays, signal));
    } catch (e) {
      e.message = e.message
        .replaceAll(base + "\\", "")
        .replaceAll(base + "/", "")
        .slice(0, 1500);
      throw e;
    }
  };

const mime = {
  html: "text/html",
  css: "text/css",
  js: "text/javascript",
  ico: "image/x-icon",
  woff2: "font/woff2",
};
const pages = new Map([["/favicon.ico", [mime.ico, ""]]]);
const page = (name, data, path = "/" + name) =>
  pages.set(path, [mime[name.split(".").at(-1)], data]);
for (const { path, contents } of buildSync({
  entryPoints: { app: join(here, "client.js") },
  outdir: here,
  bundle: true,
  write: false,
  minify: true,
  jsx: "automatic",
  define: { "process.env.NODE_ENV": '"production"' },
  legalComments: "inline",
}).outputFiles)
  page(basename(path), contents);
for (const font of [
  "host-grotesk-latin-wght-normal.woff2",
  "fragment-mono-latin-400-normal.woff2",
])
  page(font, readFileSync(join(here, "fonts", font)));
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
        "default-src 'self'; style-src 'self' 'unsafe-inline'; frame-ancestors 'self'; base-uri 'none'; object-src 'none'",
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
  const abort = new AbortController();
  res.on("close", () => abort.abort());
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
    const result = await actions[req.url](
      { project: {}, sources: {}, files: {}, ...body },
      abort.signal,
    );
    if (Buffer.isBuffer(result)) send(200, "application/octet-stream", result);
    else reply(200, result);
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
