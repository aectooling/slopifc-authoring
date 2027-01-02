// Find, read and save .slopifc projects inside one folder.
import { createHash, randomUUID } from "node:crypto";
import {
  access,
  constants,
  lstat,
  mkdir,
  readFile,
  readdir,
  realpath,
  rename,
  rm,
  writeFile,
} from "node:fs/promises";
import { setTimeout } from "node:timers/promises";
import {
  basename,
  dirname,
  extname,
  isAbsolute,
  join,
  relative,
  resolve,
  sep,
} from "node:path";

import { importsOf } from "./imports.js";
import { parameters } from "./parameters.js";

export class Refused extends Error {
  constructor(message, status = 400, details = {}) {
    super(message);
    this.status = status;
    this.details = details;
  }
}
const slashes = (path) => path.replaceAll("\\", "/");
const exists = (path) =>
  lstat(path).then(
    () => true,
    () => false,
  );
export function inside(root, path) {
  const rel = relative(root, path);
  return rel !== "" && !isAbsolute(rel) && rel.split(sep)[0] !== "..";
}

const reserved =
  /^(?:con|prn|aux|nul|conin\$|conout\$|(?:com|lpt)[0-9¹²³])\s*(?:\.|$)/i;

// The real path of a source inside root. Links are resolved before the check,
// also for a file that does not exist yet. `skip` is a folder inside root that
// is not part of it: the examples, which stay as they are.
export async function locate(root, path, skip) {
  const outside = new Refused("That file is outside the open folder", 403);
  if (typeof path !== "string" || !/^[^:\0\\]+\.slopifc$/.test(path))
    throw outside;
  if (path.split("/").some((part) => reserved.test(part)))
    throw new Refused("Windows keeps that name for a device. Choose another.");
  let found = resolve(root, path),
    rest = "";
  if (!inside(root, found)) throw outside;
  while (!(await exists(found))) {
    rest = join(basename(found), rest);
    found = dirname(found);
  }
  const real = join(
    await realpath(found).catch(() => {
      throw outside;
    }),
    rest,
  );
  if (!inside(root, real)) throw outside;
  if (skip && inside(skip, real))
    throw new Refused("The examples are read-only.", 403);
  return real;
}

// `text` is what the editor shows. `stamp` stands for the exact bytes.
const bom = "\uFEFF";
const decoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });
const stampOf = (bytes) => createHash("sha256").update(bytes).digest("hex");
async function read(path) {
  const bytes = await readFile(path);
  let raw;
  try {
    raw = decoder.decode(bytes);
  } catch {
    throw new Refused(basename(path) + " is not UTF-8 text");
  }
  const text = raw.replace(bom, "").replaceAll("\r\n", "\n");
  return { bytes, raw, text, stamp: stampOf(bytes) };
}

// An entry ends in an expression. A library has only imports and bindings.
export function isEntry(text) {
  const code = text.replace(/"(?:[^"\\\n]|\\.)*"|#.*/g, (m) =>
    m[0] === "#" ? "" : '""',
  );
  let depth = 0,
    before = "",
    last = "";
  for (const line of code.split("\n").map((l) => l.trim())) {
    if (!line) continue;
    if (
      !depth &&
      !/^\|>/.test(line) &&
      !/(?:->|[-+*/=<>]|\b(?:and|or|not))$/.test(before)
    )
      last = line;
    for (const [m] of line.matchAll(/[([{]|[)\]}]|\bdo\b|\bend\b/g))
      depth += /[([{]|do/.test(m) ? 1 : -1;
    before = line;
  }
  return last !== "" && !/^(?:import\b|[A-Za-z_]\w*\s*=(?!=))/.test(last);
}
// The comment above the code names the project: "# Title. One line about it."
export function describe(text, path) {
  const first = text
    .split("\n")
    .find((l) => l.trim() && !/^\s*import\b/.test(l));
  const [, title, about = ""] =
    first?.match(/^\s*#+\s*(.+?)(?:\.\s+(.*?))?\.?\s*$/) ?? [];
  if (title) return { title, about };
  const name = basename(path, ".slopifc").replace(/[-_]+/g, " ");
  return { title: name[0].toUpperCase() + name.slice(1), about: "" };
}

// Prefer the entry. Among imports, explicit ranges signal design controls
// more reliably than the number of unbounded construction dimensions.
export function startOf(files, entry) {
  if (parameters(files[entry]).some((p) => p.digits)) return entry;
  let best = entry, ranges = 0, count = 0;
  for (const [file, text] of Object.entries(files)) {
    const numbers = parameters(text).filter((p) => p.digits);
    const bounded = numbers.filter((p) => p.limits).length;
    if (bounded > ranges || (bounded === ranges && numbers.length > count)) {
      best = file;
      ranges = bounded;
      count = numbers.length;
    }
  }
  return best;
}

// The entry and every local file it imports, by path from the entry's folder.
// `also` names files that the editor still has text for.
export async function open(root, entry, skip, also = [], recover = false) {
  const full = await locate(root, entry, skip),
    base = dirname(full);
  const files = {},
    stamps = {};
  const visit = async (file) => {
    if (Object.hasOwn(files, file) || Object.keys(files).length >= 128) return;
    const { text, stamp } = await read(await locate(base, file, skip));
    files[file] = text;
    stamps[file] = stamp;
    // A missing or outside import is the compiler's error to report.
    for (const next of importsOf(text, file)) await visit(next).catch(() => {});
  };
  const file = basename(full);
  try {
    await visit(file);
  } catch (e) {
    // Only a missing entry can be supplied by the editor's own draft.
    if (!recover || e.code !== "ENOENT") throw e;
  }
  for (const file of also) await visit(file).catch(() => {});
  if (!(file in files)) return { entry: file, title: file, files, stamps };
  return {
    entry: file,
    files,
    stamps,
    start: startOf(files, file),
    ...describe(files[file], full),
  };
}

export async function list(root, skip) {
  const found = [];
  let budget = 20000;
  const walk = async (folder) => {
    for (const item of await readdir(folder, { withFileTypes: true }).catch(
      () => [],
    )) {
      if (budget-- <= 0 || /^\.|^node_modules$/.test(item.name)) continue;
      const path = join(folder, item.name);
      if (path === skip) continue;
      if (item.isDirectory()) await walk(path);
      else if (item.isFile() && extname(path) === ".slopifc") {
        const source = await read(path).catch(() => null);
        if (!source || !isEntry(source.text)) continue;
        const entry = slashes(relative(root, path));
        const project = await open(root, entry).catch(() => null);
        if (!project) continue;
        const { files, title, about } = project;
        const at = entry.replace(/[^/]*$/, "");
        found.push({
          entry,
          files: Object.keys(files).map((file) => at + file),
          title,
          about,
        });
      }
    }
  };
  await walk(root);
  return found.sort((a, b) => a.entry.localeCompare(b.entry));
}

// Replace the files together. All of them are first written beside their
// targets, so a full disk or a missing right shows before any target changes.
async function writeAll(items) {
  const folders = [],
    staged = [],
    done = [];
  try {
    for (const { path, data } of items) {
      const made = await mkdir(dirname(path), { recursive: true });
      if (made) folders.unshift(made);
      const temporary = `${path}.${randomUUID()}.tmp`;
      staged.push(temporary);
      await writeFile(temporary, data, { flag: "wx" });
    }
    for (const [i, item] of items.entries()) {
      await replace(staged[i], item.path);
      done.push(item);
    }
  } catch (e) {
    const quietly = (work) => work.catch(() => {});
    for (const { path, old } of done)
      await quietly(old ? writeFile(path, old) : rm(path));
    for (const path of staged) await quietly(rm(path, { force: true }));
    for (const path of folders) await quietly(rm(path, { recursive: true }));
    throw e;
  }
}
// On Windows a scanner or an editor can hold a file for a moment.
async function replace(from, to) {
  for (let tries = 0; ; tries++)
    try {
      return await rename(from, to);
    } catch (e) {
      if (tries === 5 || !["EPERM", "EACCES", "EBUSY"].includes(e.code))
        throw e;
      await setTimeout(40);
    }
}

// Lines that were not edited keep their own ending. New ones take the first.
function withEndings(raw, text) {
  const old = raw.split("\n"),
    now = text.split("\n");
  const ending = old.length > 1 && old[0].endsWith("\r") ? "\r" : "";
  const same = (a, b) => a.replace(/\r$/, "") === b;
  const most = Math.min(old.length, now.length) - 1;
  let top = 0,
    end = 0;
  while (top < most && same(old[top], now[top])) top++;
  while (end < most - top && same(old.at(-1 - end), now.at(-1 - end))) end++;
  return now
    .map((line, i) => {
      const left = now.length - i;
      if (i < top) return old[i];
      if (left <= end) return old[old.length - left];
      return left > 1 ? line + ending : line;
    })
    .join("\n");
}

// Edited files carry { text, stamp }. Dependencies carry just { stamp }.
// Follow the proposed text so an omitted import can't bypass the check.
export async function save(root, entry, files, skip) {
  const full = await locate(root, entry, skip),
    base = dirname(full);
  const ready = [],
    stamps = {};
  const needed = new Set([...Object.keys(files), basename(full)]);
  for (const file of needed) {
    if (!Object.hasOwn(files, file))
      throw new Refused(
        `${file} wasn't loaded. Check the import and reload the page. Nothing was saved.`,
        409,
      );
    const { text, stamp } = files[file];
    if (
      (text !== undefined && typeof text !== "string") ||
      (typeof stamp !== "string" && !(stamp === null && text !== undefined))
    )
      throw new Refused("Invalid document");
    const path = await locate(base, file, skip);
    const disk = await read(path).catch((e) => {
      if (e.code === "ENOENT") return null;
      throw e;
    });
    if ((disk?.stamp ?? null) !== stamp)
      throw new Refused(
        `${file} ${!disk ? "was deleted on disk since you opened it" : stamp === null ? "already exists on disk" : "has changed on disk since you opened it"}, so nothing was saved.`,
        409,
        { file, disk: disk?.text ?? null, stamp: disk?.stamp ?? null },
      );
    for (const next of importsOf(text ?? disk.text, file)) needed.add(next);
    if (text === undefined) continue;
    if (disk) await access(path, constants.W_OK);
    const mark = disk?.raw.startsWith(bom) ? bom : "";
    const data = Buffer.from(
      disk ? mark + withEndings(disk.raw.slice(mark.length), text) : text,
    );
    stamps[file] = stampOf(data);
    ready.push({ path, data, old: disk?.bytes });
  }
  await writeAll(ready);
  return { stamps };
}

// A project of one file becomes name.slopifc, a larger one a folder.
export async function saveCopy(root, name, entry, files, skip) {
  if (
    typeof name !== "string" ||
    !/^[^<>:"/\\|?*\x00-\x1f.][^<>:"/\\|?*\x00-\x1f]*$/.test(name) ||
    /[. ]$/.test(name)
  )
    throw new Refused("Use a plain name, without / or :");
  const single = Object.keys(files).length === 1;
  const target = single ? name + ".slopifc" : name + "/" + entry;
  await locate(root, target, skip);
  if (await exists(join(root, single ? target : name)))
    throw new Refused(name + " already exists. Choose another name.", 409);
  const base = single ? root : join(root, name);
  const ready = [],
    stamps = {};
  for (const [file, text] of Object.entries(files)) {
    if (typeof text !== "string") throw new Refused("Invalid document");
    const data = Buffer.from(text);
    stamps[file] = stampOf(data);
    ready.push({
      path: await locate(base, single ? target : file, skip),
      data,
    });
  }
  await writeAll(ready);
  return { entry: target, stamps, ...describe(files[entry], target) };
}
