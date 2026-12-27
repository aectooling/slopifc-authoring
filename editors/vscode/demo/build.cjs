// Build a portable, self-contained replay with the installed native compiler.
// Input files stay untouched. Only relative source names travel to the replay.
const fs = require("node:fs"),
  path = require("node:path"),
  assert = require("node:assert/strict");
const { spawnSync } = require("node:child_process");
const { build } = require("esbuild");
const here = __dirname;
const root = path.resolve(here, "../../..");
const ext = path.dirname(here);
const examples = process.argv.includes("--examples");
const out = path.join(root, "out", examples ? "demo-examples" : "demo-050");
const cli = path.join(ext, "dist", "slopifc-authoring.exe");
const sourcePath = (file) => path.resolve(root, "examples", file + ".slopifc");
const source = (file) => fs.readFileSync(sourcePath(file), "utf8");
const house = "scratch/alder/house",
  datum = "scratch/alder/lib/datums",
  finish = "scratch/alder/lib/materials";
const text = source(datum);
const altered = text.replace("storey_height = 2.7m", "storey_height = 3.2m");
const brick = source(finish)
  .replace("161, 74, 54", "232, 205, 154")
  .replace('"Brick red"', '"Sand brick"')
  .replace('Colour: "Red"', 'Colour: "Sand"');
const height = { [datum]: altered };
const colour = { ...height, [finish]: brick };
const invalid = { ...colour, [datum]: altered.replace("3.2m", "3.2deg") };
const runs = {};
fs.mkdirSync(out, { recursive: true });
function invoke(entry, files, cmd = "preview", extra = []) {
  const input = JSON.stringify(
    Object.entries(files).map(([key, source]) => ({
      path: sourcePath(key),
      source,
    })),
  );
  const result = spawnSync(cli, [cmd, sourcePath(entry), ...extra], {
    input,
    windowsHide: true,
    maxBuffer: 128 << 20,
  });
  if (result.error) throw result.error;
  return result;
}
function frame(id, entry, files = {}) {
  const result = invoke(entry, files);
  assert.equal(result.status, 0, result.stderr.toString());
  const data = result.stdout,
    n = data.readUInt32LE(0);
  const header = JSON.parse(data.subarray(4, n + 4));
  const ids = header.products.map((p) => p.guid).sort();
  const absolute = path.resolve(root, "examples");
  const sources = {};
  for (const p of header.products) {
    if (!p.source) continue;
    const file = path.relative(absolute, p.source.path).replaceAll("\\", "/");
    assert(!file.startsWith(".."));
    const name = file.slice(0, -8);
    const snippet = (files[name] ?? source(name)).split(/\r?\n/);
    const i = p.source.line - 1;
    sources[p.guid] = {
      file,
      line: p.source.line,
      lines: snippet.slice(Math.max(0, i - 1), i + 2),
      start: Math.max(0, i - 1) + 1,
    };
    p.source.path = file;
  }
  const json = Buffer.from(JSON.stringify(header));
  const prefix = Buffer.alloc(4 + Math.ceil(json.length / 4) * 4, 32);
  prefix.writeUInt32LE(prefix.length - 4);
  json.copy(prefix, 4);
  runs[id] = {
    ids,
    sources,
    bytes: Buffer.concat([prefix, data.subarray(n + 4)]).toString("base64"),
  };
  console.log(
    id,
    header.products.length,
    "products",
    header.fallbacks,
    "opening fallbacks",
  );
  assert.equal(header.fallbacks, 0);
  return { header, data };
}
function alder() {
  frame("original", house);
  frame("height", house, height);
  frame("colour", house, colour);
  frame("brace", "components/slanted");
  const bend = source("components/bend").replace(
    'material: "Steel"',
    'material: material("Steel") |> appearance(rgb(24, 104, 126))',
  );
  frame("bend", "components/bend", { "components/bend": bend });
  for (const key of ["height", "colour"])
    assert.deepEqual(runs[key].ids, runs.original.ids);
  const error = invoke(house, invalid);
  assert.notEqual(error.status, 0);
  const message = error.stderr
    .toString()
    .trim()
    .replaceAll("\\", "/")
    .split("/")
    .at(-1);
  assert.match(message, /length/);
  const folder = fs.mkdtempSync(path.join(out, "generation-"));
  const dest = path.join(folder, "alder");
  const saved = invoke(house, colour, "build-buffers", ["-o", dest]);
  assert.equal(saved.status, 0, saved.stderr.toString());
  const manifest = JSON.parse(
    fs.readFileSync(path.join(dest, "manifest.json")),
  );
  const exported = new Set(manifest.identities.map((x) => x.GlobalId));
  assert.ok(runs.colour.ids.every((id) => exported.has(id)));
  const { createHash } = require("node:crypto");
  const ifc = fs.readFileSync(path.join(dest, "model.ifc"));
  assert.equal(
    createHash("sha256").update(ifc).digest("hex"),
    manifest.ifc_sha256,
  );
  // Ship editable copies of exactly the inputs behind the final scenes.
  const copy = path.join(folder, "source");
  const library = path.join(copy, "alder", "lib");
  fs.mkdirSync(library, { recursive: true });
  fs.writeFileSync(path.join(copy, "alder", "house.slopifc"), source(house));
  for (const name of fs.readdirSync(path.dirname(sourcePath(datum)))) {
    if (!name.endsWith(".slopifc")) continue;
    const key = "scratch/alder/lib/" + name.slice(0, -8);
    fs.writeFileSync(path.join(library, name), colour[key] ?? source(key));
  }
  for (const [name, body, entity] of [
    ["slanted", source("components/slanted"), "IFCEXTRUDEDAREASOLID"],
    ["bend", bend, "IFCREVOLVEDAREASOLID"],
  ]) {
    fs.writeFileSync(path.join(copy, name + ".slopifc"), body);
    const dest = path.join(folder, name);
    const result = invoke(
      "components/" + name,
      { ["components/" + name]: body },
      "build-buffers",
      ["-o", dest],
    );
    assert.equal(result.status, 0, result.stderr.toString());
    assert(
      fs.readFileSync(path.join(dest, "model.ifc"), "utf8").includes(entity),
    );
  }
  const payload = {
    runs,
    message,
    exported: exported.size,
    digest: manifest.ifc_sha256,
    lines: {
      datum: text.split(/\r?\n/).slice(3, 6),
      brick: source(finish).split(/\r?\n/),
      brace: source("components/slanted").split(/\r?\n/),
      bend: source("components/bend").split(/\r?\n/),
    },
  };
  return { payload, dest };
}
async function main() {
  const { payload, dest } = examples
    ? require("./examples.cjs")({ source, frame, runs, invoke, out })
    : alder();
  // Demo-only access to OrbitControls. Leave the shipped viewport, materials,
  // decoder, picking and on-error retention in the webview unchanged.
  const bundle = await build({
    entryPoints: [path.join(ext, "src/viewer.tsx")],
    write: false,
    outdir: out,
    platform: "browser",
    bundle: true,
    jsx: "automatic",
    minify: true,
    target: "chrome120",
    define: { "process.env.NODE_ENV": '"production"' },
    plugins: [
      {
        name: "camera",
        setup(b) {
          b.onLoad({ filter: /Viewport\.tsx$/ }, ({ path }) => {
            const contents = fs
              .readFileSync(path, "utf8")
              .replace(
                "orbit.current = control;",
                "orbit.current = control; window.poseControl = {control,camera,gl,invalidate};",
              )
              .replace("<Canvas", "<Canvas resize={{offsetSize:true}}");
            assert(
              contents.includes("window.poseControl") &&
                contents.includes("offsetSize:true"),
            );
            return { contents, loader: "tsx" };
          });
        },
      },
    ],
  });
  const js = bundle.outputFiles.find((x) => x.path.endsWith(".js")).text;
  const css = bundle.outputFiles.find((x) => x.path.endsWith(".css")).text;
  const get = (name) => fs.readFileSync(path.join(here, name), "utf8");
  const html = get("template.html")
    .replace("/*STYLE*/", () => css + "\n" + get("style.css"))
    .replace("/*PAYLOAD*/", () =>
      JSON.stringify(payload).replaceAll("<", "\\u003c"),
    )
    .replace(
      "/*DIRECTOR*/",
      () => get("director.js") + (examples ? "\n" + get("examples.js") : ""),
    )
    .replace("/*VIEWER*/", () => js.replaceAll("</script", "<\\/script"))
    .replace("/*NOTICES*/", () =>
      fs
        .readFileSync(path.join(ext, "dist/ThirdPartyNotices.txt"), "utf8")
        .replaceAll("<", "&lt;"),
    );
  assert(
    !html
      .toLowerCase()
      .replaceAll("\\", "/")
      .includes(root.toLowerCase().replaceAll("\\", "/")),
  );
  fs.writeFileSync(path.join(out, "slopifc-replay.html"), html);
  fs.writeFileSync(path.join(out, "generation.txt"), dest);
  console.log(dest);
}
main().catch((e) => {
  console.error(String(e.stack || e).slice(0, 500));
  process.exitCode = 1;
});
