// The `std:` libraries that come with the compiler. They are read-only, and a
// project can take a copy to change.

// The file that an import line leads to, seen from the file it is in.
export function importAt(line, from) {
  const path = line.match(/^\s*import\s+"([^"\\]+)"/)?.[1];
  if (!path || path.startsWith("std:")) return path;
  const parts = from.split("/").slice(0, -1);
  for (const part of path.split("/"))
    if (part === "..") parts.pop();
    else if (part !== ".") parts.push(part);
  return parts.join("/");
}
// The text of `from` with its import of a library led to the copy beside the
// project's entry.
export const useCopy = (text, from, library, copy) =>
  text.replace(/^(\s*import\s+")([^"\\]+)(?=")/gm, (all, before, path) =>
    path === library
      ? before + ("../".repeat(from.split("/").length - 1) || "./") + copy
      : all,
  );
