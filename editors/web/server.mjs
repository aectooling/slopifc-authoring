import { createServer } from "node:http";
import { execFile } from "node:child_process";
import {
  mkdtempSync,
  readFileSync,
  existsSync,
  mkdirSync,
  writeFileSync,
  readdirSync,
} from "node:fs";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir, homedir } from "node:os";
import { join, dirname, resolve, relative } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { buildSync } from "esbuild";
import { rmSync } from "node:fs";
import withGrid from "../vscode/demo/alder-grid.cjs";
const here = dirname(fileURLToPath(import.meta.url));
const root = resolve(here, "../..");
const installed = join(
  homedir(),
  ".vscode/extensions/aectooling.slopifc-0.6.0/dist",
);
const dist = existsSync(join(installed, "slopifc-lsp.exe"))
  ? installed
  : join(here, "../vscode/dist");
const port = Number(process.env.SLOPIFC_PORT || 42741);
let address, origin;
const temp = mkdtempSync(join(tmpdir(), "slopifc-web-"));
process.on("exit", () => rmSync(temp, { recursive: true, force: true }));
const files = new Map();
const catalog = {};
function sample(id, title, folder, entry, focus, hint, libs = []) {
  const base = join(temp, id);
  const sources = {};
  for (const key of [entry, ...libs]) {
    let text = readFileSync(join(root, folder, key), "utf8").replaceAll(
      "\r\n",
      "\n",
    );
    if (id === "alder" && key === entry) text = withGrid(text);
    sources[key] = text;
    mkdirSync(dirname(join(base, key)), { recursive: true });
    writeFileSync(join(base, key), text);
  }
  catalog[id] = { title, entry, focus, hint, sources };
}
const alder = "examples/scratch/alder";
sample(
  "alder",
  "Alder Lane",
  alder,
  "house.slopifc",
  "lib/datums.slopifc",
  "Change storey_height from 2.7m to 3.1m.",
  readdirSync(join(root, alder, "lib"))
    .filter((n) => n.endsWith(".slopifc"))
    .map((n) => "lib/" + n),
);
for (const [id, name, hint] of [
  ["survey-frame", "Survey frame", "Change bay from 4m to 3m."],
  [
    "slanted",
    "Sloped profiles",
    "Try a wider section by changing both 120mm values.",
  ],
  ["bend", "Curved sweep", "Change the section from 40mm to 120mm."],
])
  sample(
    id,
    name,
    "examples/components",
    id + ".slopifc",
    id + ".slopifc",
    hint,
  );
const app = buildSync({
  entryPoints: [join(here, "client.js")],
  bundle: true,
  write: false,
  minify: true,
  legalComments: "inline",
}).outputFiles[0].contents;
for (const name of [
  "index.html",
  "style.css",
  "view.html",
  "bridge.js",
  "viewer.css",
  "viewer.js",
]) {
  const mime = { html: "text/html", css: "text/css", js: "text/javascript" }[
    name.split(".")[1]
  ];
  files.set(name === "index.html" ? "/" : "/" + name, [
    mime,
    readFileSync(join(name.startsWith("viewer.") ? dist : here, name)),
  ]);
}
files.set("/app.js", ["text/javascript", app]);
files.set("/samples", ["application/json", JSON.stringify(catalog)]);
function native(command, args, stdin, signal) {
  return new Promise((ok, fail) => {
    const proc = execFile(
      join(dist, command + ".exe"),
      args,
      {
        windowsHide: true,
        signal,
        cwd: temp,
        timeout: 12000,
        encoding: "buffer",
        maxBuffer: 64 << 20,
      },
      (err, out, stderr) => {
        if (err)
          fail(
            Error(
              stderr?.toString().trim() ||
                "Native worker unavailable or timed out.",
            ),
          );
        else ok(out);
      },
    );
    proc.stdin.on("error", () => {});
    proc.stdin.end(stdin);
  });
}
// A self-contained stdio exchange keeps browser tabs' unsaved documents independent.
async function language(
  base,
  entry,
  overlays,
  method,
  active,
  position,
  signal,
) {
  const uri = (file) => pathToFileURL(file).href;
  const messages = [];
  const send = (method, params, id) => {
    const body = JSON.stringify({ jsonrpc: "2.0", method, params, id });
    messages.push(
      "Content-Length: " + Buffer.byteLength(body) + "\r\n\r\n" + body,
    );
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
      path === active ||
      source !== readFileSync(path, "utf8")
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
    { textDocument: { uri: uri(active) }, position },
    2,
  );
  send("shutdown", null, 3);
  send("exit", null);
  const bytes = await native("slopifc-lsp", [], messages.join(""), signal);
  let offset = 0;
  while (offset < bytes.length) {
    const end = bytes.indexOf("\r\n\r\n", offset);
    if (end < 0) break;
    const len = Number(
      bytes
        .toString("ascii", offset, end)
        .match(/Content-Length:\s*(\d+)/i)?.[1],
    );
    offset = end + 4 + len;
    const response = JSON.parse(bytes.toString("utf8", end + 4, offset));
    if (response.id === 2) return JSON.stringify(response.result ?? null);
  }
  throw Error("No language server reply.");
}
let running = 0;
const server = createServer(async (req, res) => {
  const send = (code, type, data) => {
    res.writeHead(code, {
      "Content-Type": type,
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
      "Content-Security-Policy":
        "default-src 'self'; style-src 'self' 'unsafe-inline'; frame-ancestors 'self'; base-uri 'none'; object-src 'none'",
    });
    res.end(data);
  };
  const error = (code, message) =>
    send(code, "text/plain; charset=utf-8", message);
  if (req.headers.host !== address) return error(403, "Local requests only");
  const route = req.url.split("?")[0];
  if (req.method === "GET" && files.has(route))
    return send(200, ...files.get(route));
  if (
    req.method !== "POST" ||
    !["/preview", "/completion", "/hover", "/export"].includes(req.url)
  )
    return error(404, "Not found");
  if (
    req.headers.origin !== origin ||
    req.headers["content-type"] !== "application/json"
  )
    return error(403, "Use this local editor");
  if (running >= 6) return error(429, "Too many active requests");
  running++;
  const abort = new AbortController();
  res.on("close", () => abort.abort());
  let base;
  try {
    let size = 0;
    const chunks = [];
    for await (const b of req) {
      size += b.length;
      if (size > 2 << 20) return error(413, "Project too large");
      chunks.push(b);
    }
    const {
      sample: id,
      sources,
      file,
      position,
    } = JSON.parse(Buffer.concat(chunks));
    if (!Object.hasOwn(catalog, id)) return error(400, "Unknown example");
    const project = catalog[id];
    base = join(temp, id);
    const entry = join(base, project.entry);
    const overlays = Object.keys(project.sources).map((key) => {
      const source = sources[key];
      if (typeof source !== "string" || source.length > 1 << 20)
        throw Error("Invalid document");
      return { path: join(base, key), source };
    });
    if (req.url === "/completion" || req.url === "/hover") {
      if (
        !Object.hasOwn(project.sources, file) ||
        ![position.line, position.character].every(
          (n) => Number.isInteger(n) && n >= 0 && n <= 1 << 20,
        )
      )
        return error(400, "Invalid cursor");
      return send(
        200,
        "application/json",
        await language(
          base,
          entry,
          overlays,
          req.url.slice(1),
          join(base, file),
          position,
          abort.signal,
        ),
      );
    }
    if (req.url === "/export") {
      const folder = await mkdtemp(join(temp, "download-"));
      try {
        const destination = join(folder, "ifc");
        await native(
          "slopifc-authoring",
          ["build-buffers", entry, "-o", destination],
          JSON.stringify(overlays),
          abort.signal,
        );
        return send(
          200,
          "application/octet-stream",
          await readFile(join(destination, "model.ifc")),
        );
      } finally {
        await rm(folder, { recursive: true, force: true });
      }
    }
    const scene = await native(
      "slopifc-authoring",
      ["preview", entry],
      JSON.stringify(overlays),
      abort.signal,
    );
    const end = 4 + scene.readUInt32LE(0);
    const head = JSON.parse(scene.subarray(4, end));
    for (const p of head.products)
      if (p.source) {
        const key = relative(base, p.source.path).replaceAll("\\", "/");
        if (Object.hasOwn(project.sources, key)) p.source.path = key;
        else p.source = null;
      }
    const json = Buffer.from(JSON.stringify(head));
    const prefix = Buffer.alloc(4 + Math.ceil(json.length / 4) * 4, 32);
    prefix.writeUInt32LE(prefix.length - 4);
    json.copy(prefix, 4);
    send(
      200,
      "application/octet-stream",
      Buffer.concat([prefix, scene.subarray(end)]),
    );
  } catch (e) {
    if (!res.destroyed)
      error(
        422,
        String(e.message)
          .replaceAll((base ?? temp) + "\\", "")
          .slice(0, 1500),
      );
  } finally {
    running--;
  }
});
server.listen(port, "127.0.0.1", () => {
  address = "127.0.0.1:" + server.address().port;
  origin = "http://" + address;
  console.log("slopifc playground " + origin + " using " + dist);
  process.send?.(origin);
});
function stop() {
  server.close();
  server.closeAllConnections();
}
for (const sig of ["SIGINT", "SIGTERM", "disconnect"]) process.on(sig, stop);
