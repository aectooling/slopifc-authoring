// The `std:` libraries that come with the compiler. They are read-only, and a
// project can take a copy to change.

// The text of `from` with its import of a library led to the copy beside the
// project's entry.
export const useCopy = (text, from, library, copy) =>
  text.replace(/^(\s*import\s+")([^"\\]+)(?=")/gm, (all, before, path) =>
    path === library
      ? before + ("../".repeat(from.split("/").length - 1) || "./") + copy
      : all,
  );
