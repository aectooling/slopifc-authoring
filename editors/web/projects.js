// Find, read and save .slopifc projects inside one folder.
import {
  lstat,
  mkdir,
  readFile,
  readdir,
  realpath,
  writeFile,
} from "node:fs/promises";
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

// The real path of a source inside root. Links are resolved before the check,
// also for a file that does not exist yet.
export async function locate(root, path) {
  const outside = new Refused("That file is outside the open folder", 403);
  if (typeof path !== "string" || !/^[^:\0\\]+\.slopifc$/.test(path))
    throw outside;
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
  return real;
}

const decoder = new TextDecoder("utf-8", { fatal: true });
async function read(path) {
  try {
    return decoder.decode(await readFile(path));
  } catch (e) {
    if (e.code) throw e;
    throw new Refused(basename(path) + " is not UTF-8 text");
  }
}
const lines = (text) => text.replaceAll("\r\n", "\n");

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

// The entry and every local file it imports, by path from the entry's folder.
export async function open(root, entry) {
  const full = await locate(root, entry),
    base = dirname(full);
  const files = {};
  const visit = async (file) => {
    if (Object.hasOwn(files, file) || Object.keys(files).length >= 128) return;
    files[file] = lines(await read(await locate(base, file)));
    for (const [, path] of files[file].matchAll(
      /^\s*import\s+"([^":\\]+\.slopifc)"/gm,
    )) {
      const next = slashes(relative(base, resolve(base, dirname(file), path)));
      // A missing or outside import is the compiler's error to report.
      await visit(next).catch(() => {});
    }
  };
  await visit(basename(full));
  return {
    entry: basename(full),
    files,
    ...describe(files[basename(full)], full),
  };
}

export async function list(root) {
  const found = [];
  let budget = 20000;
  const walk = async (folder) => {
    for (const item of await readdir(folder, { withFileTypes: true }).catch(
      () => [],
    )) {
      if (budget-- <= 0 || /^\.|^node_modules$/.test(item.name)) continue;
      const path = join(folder, item.name);
      if (item.isDirectory()) await walk(path);
      else if (item.isFile() && extname(path) === ".slopifc") {
        const text = await read(path).then(lines, () => "");
        if (!isEntry(text)) continue;
        const entry = slashes(relative(root, path));
        const { files, title, about } = await open(root, entry);
        found.push({ entry, files: Object.keys(files).length, title, about });
      }
    }
  };
  await walk(root);
  return found.sort((a, b) => a.entry.localeCompare(b.entry));
}

// `files` maps a path from the entry's folder to { text, was }, where `was` is
// the text the editor started from, or null for a file that is gone. Nothing is
// written if any file has changed since.
export async function save(root, entry, files) {
  const base = dirname(await locate(root, entry));
  const ready = [];
  for (const [file, { text, was }] of Object.entries(files)) {
    if (typeof text !== "string" || (typeof was !== "string" && was !== null))
      throw new Refused("Invalid document");
    const path = await locate(base, file);
    const disk = await read(path).catch((e) => {
      if (e.code === "ENOENT") return null;
      throw e;
    });
    const now = disk === null ? null : lines(disk);
    if (now !== was)
      throw new Refused(
        `${basename(file, ".slopifc")} ${disk === null ? "was deleted" : "has changed"} on disk since you opened it, so nothing was saved.`,
        409,
        { file, disk: now },
      );
    ready.push([
      path,
      disk?.includes("\r\n") ? text.replaceAll("\n", "\r\n") : text,
    ]);
  }
  for (const [path, text] of ready) await writeFile(path, text);
}

// A project of one file becomes name.slopifc, a larger one a folder.
export async function saveCopy(root, name, entry, files) {
  if (
    typeof name !== "string" ||
    !/^[^<>:"/\\|?*\x00-\x1f.][^<>:"/\\|?*\x00-\x1f]*$/.test(name) ||
    /[. ]$/.test(name)
  )
    throw new Refused("Use a plain name, without / or :");
  const single = Object.keys(files).length === 1;
  const taken = new Refused(
    name + " already exists. Choose another name.",
    409,
  );
  const target = single ? name + ".slopifc" : name + "/" + entry;
  await locate(root, target);
  if (await exists(join(root, single ? target : name))) throw taken;
  const base = single ? root : join(root, name);
  const ready = [];
  for (const [file, text] of Object.entries(files)) {
    if (typeof text !== "string") throw new Refused("Invalid document");
    ready.push([await locate(base, single ? target : file), text]);
  }
  for (const [path, text] of ready) {
    await mkdir(dirname(path), { recursive: true });
    await writeFile(path, text, { flag: "wx" });
  }
  return { entry: target, ...describe(files[entry], target) };
}
