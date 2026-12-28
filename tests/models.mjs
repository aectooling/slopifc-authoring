// Run after zig build: node tests/models.mjs [name ...]
// Previews every model in examples/models and examples/fundamentals as it is, then once for each edit in tests/models/*.json:
// {"pagoda": [["storeys = 5", "storeys = 3"]]}. An edit must change the model without an error.
import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { availableParallelism } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../", import.meta.url));
const compiler = process.env.SLOPIFC_WORKER ?? join(root, "zig-out/bin/slopifc-authoring" +
  (process.platform === "win32" ? ".exe" : ""));
const examples = join(root, "examples"), tables = join(root, "tests/models");
const list = (folder, end) => existsSync(folder) ? readdirSync(folder).filter(f => f.endsWith(end)) : [];
const edits = {};
for (const file of list(tables, ".json"))
  for (const [name, rows] of Object.entries(JSON.parse(readFileSync(join(tables, file), "utf8")))) {
    if (edits[name]) throw Error(`${name} is listed twice`);
    edits[name] = rows;
  }
const namesIn = folder => list(join(examples, folder), ".slopifc").map(f => f.slice(0, -8));
const names = [...namesIn("models"), ...namesIn("fundamentals").map(name => "fundamentals/" + name)];
for (const name of Object.keys(edits)) if (!names.includes(name)) throw Error(`No model ${name}`);

function preview(path, source) {
  return new Promise((resolve, reject) => {
    const child = execFile(compiler, ["preview", path], { encoding: "buffer", maxBuffer: 1 << 30, windowsHide: true },
      (error, out, err) => error ? reject(Error(String(err).trim() || error.message)) :
        resolve(createHash("sha256").update(out).digest("hex")));
    child.stdin.end(JSON.stringify([{ path, source }]));
  });
}
const only = process.argv.slice(2), jobs = [];
for (const name of names.filter(n => !only.length || only.includes(n))) {
  const path = join(examples, name.includes("/") ? "" : "models", name + ".slopifc"), text = readFileSync(path, "utf8");
  const base = {};
  base.done = new Promise(resolve => { base.resolve = resolve; });
  jobs.push({ name, run: async () => {
    try { base.resolve(await preview(path, text)); } catch (e) { base.resolve(null); throw e; }
    if (!edits[name]?.length) throw Error("has no edits in tests/models");
  } });
  for (const [from, to] of edits[name] ?? []) jobs.push({ name: `${name}: ${from} -> ${to}`, run: async () => {
    if (text.split(from).length !== 2) throw Error("the text to edit must occur once");
    const hash = await preview(path, text.replace(from, () => to));
    if (hash === await base.done) throw Error("the edit changed nothing");
  } });
}
let next = 0, failed = 0;
await Promise.all(Array.from({ length: Math.min(6, availableParallelism()) }, async () => {
  while (next < jobs.length) {
    const job = jobs[next++];
    try { await job.run(); } catch (e) { failed++; console.log(`FAIL ${job.name}\n  ${e.message.split("\n")[0]}`); }
  }
}));
console.log(`${jobs.length - failed} of ${jobs.length} passed`);
process.exitCode = failed ? 1 : 0;
