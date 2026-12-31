import { expectedStamp } from "./drafts.js";
import { importsOf } from "./imports.js";

// A project can still have text for files it no longer imports. Only check
// the entry, files we are about to write and their transitive imports.
function needed(entry, sources, edits = []) {
  const files = new Set([entry, ...edits]);
  for (const file of files)
    if (file in sources)
      for (const next of importsOf(sources[file], file)) files.add(next);
  return files;
}

export function saveFiles(p) {
  const edits = Object.keys(p.sources).filter((f) => p.sources[f] !== p.was[f]);
  const files = {};
  if (!edits.length) return files;
  for (const file of needed(p.file, p.sources, edits)) {
    if (!(file in p.sources)) continue;
    files[file] = { stamp: expectedStamp(p, file) };
    if (p.sources[file] !== p.was[file]) files[file].text = p.sources[file];
  }
  return files;
}

// Read a fresh snapshot without merging it into the editor or the export.
export async function preflight(p, sources, request) {
  if (p.from !== "folder") return;
  const files = [...needed(p.file, sources)];
  const expected = files.map((file) => ({
    file,
    stamp: expectedStamp(p, file, sources[file]),
    edited: file in sources && sources[file] !== p.was[file],
  }));
  const project = { from: p.from, entry: p.entry };
  let found;
  try {
    found = await request("open", { project, also: files });
  } catch (e) {
    throw Error(
      `Export stopped. Could not check ${p.entry}. ${e.message} Check the folder and try again.`,
    );
  }
  for (const { file, edited, stamp } of expected) {
    if (!(file in found.stamps))
      throw Error(
        `Export stopped. ${file} is missing or unreadable. ` +
          (edited
            ? "Restore it or save your draft, then try again."
            : "Restore it or fix the import, then reload and try again."),
      );
    if (found.stamps[file] !== stamp)
      throw Error(
        `Export stopped. ${file} changed on disk. ` +
          (edited
            ? "Save to choose which version to keep, then try again."
            : "Reload the page to review the changes, then try again."),
      );
  }
}
