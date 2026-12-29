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
