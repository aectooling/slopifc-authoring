// The files of the project that a text imports, by path from the entry's folder,
// as `file` is. Not the "std:" libraries, nor what no project can hold.
export function importsOf(text, file) {
  const found = [];
  for (const [, quoted] of text.matchAll(
    /^\s*import\s+("(?:[^"\\\n]|\\.)*")/gm,
  )) {
    let path;
    try {
      path = JSON.parse(quoted);
    } catch {
      continue;
    }
    if (!/^[^/:\\][^:\\]*\.slopifc$/.test(path)) continue;
    const parts = file.split("/").slice(0, -1);
    for (const part of path.split("/")) {
      if (part === ".." && parts.length && parts.at(-1) !== "..") parts.pop();
      else if (part && part !== ".") parts.push(part);
    }
    found.push(parts.join("/"));
  }
  return found;
}

// Build and export can ask for the same imports at once. Share the read,
// keeping each caller's unsaved text as it was when the request started.
export async function withImports(p, open, added) {
  const sources = { ...p.sources };
  if (p.from === "new") return sources;
  const also = Object.entries(sources)
    .flatMap(([file, text]) => importsOf(text, file))
    .filter((file) => !(file in sources));
  if (!also.length) {
    p.missing = undefined;
    return sources;
  }
  const { from, entry } = p;
  const key = JSON.stringify([from, entry, also]);
  if (p.missing?.key !== key)
    p.missing = { key, read: open({ from, entry }, also).catch(() => null) };
  const found = await p.missing.read;
  if (!found || from !== p.from || entry !== p.entry) return sources;
  let changed = false;
  for (const [file, text] of Object.entries(found.files)) {
    if (file in sources) continue;
    if (!(file in p.sources)) {
      p.sources[file] = p.was[file] = text;
      p.stamps[file] = found.stamps[file];
      changed = true;
    }
    sources[file] = p.sources[file];
  }
  if (changed) added();
  return sources;
}
