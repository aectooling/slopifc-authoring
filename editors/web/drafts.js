// Unsaved text, kept in the browser until it is saved or undone. A project `p`
// has, by file, `sources` (the text now), `was` (the text on disk, null if the
// file is gone) and `stamps` (the server's mark for that text).
import { change } from "./errors.js";

// A draft based on an older disk version must still get a conflict on Save,
// even after another edit or reload. No disk stamp matches the empty string.
export const expectedStamp = (p, file, text = p.sources[file]) =>
  p.conflicts?.has(file) && text !== p.was[file] ? "" : p.stamps[file];

// After undo to disk, typing starts a new branch. Redo still brings back
// the old draft and its obligation to ask before overwriting.
export function recordEdit(p, file, update) {
  if (
    p.sources[file] === p.was[file] &&
    !update.transactions.some(
      (tr) => tr.isUserEvent("redo") || tr.isUserEvent("undo"),
    )
  )
    p.conflicts.delete(file);
  p.sources[file] = update.state.doc.toString();
}

// Both explicit choices are relative to the version in the conflict prompt.
// A further disk change will still fail the next check.
export function acceptDisk(p, { file, disk, stamp }) {
  p.conflicts.delete(file);
  p.was[file] = disk;
  p.stamps[file] = stamp;
}

// A conflicting edit stays in this tab across reloads. The shared draft is
// still the one a fresh tab will open.
export function readDraft(storage, key, tab) {
  return tab?.getItem(key) ?? storage.getItem(key);
}

export const isRecoveryCopy = (p, file) =>
  file === p.file &&
  p.was[file] === null &&
  p.sources[file] === p.recoveredEntry;

export function keepDraft(storage, key, p, tab, expected = p.draft) {
  const files = {};
  for (const [file, text] of Object.entries(p.sources))
    if (text !== p.was[file])
      files[file] = { text, was: p.was[file], stamp: expectedStamp(p, file) };
  if (!Object.keys(files).length) return dropDraft(storage, key, p, tab);
  // Keep one snapshot with an import-only draft, under the same tab guard.
  // It isn't an edit, even if we edit the import again while the entry is gone.
  const entry = p.sources[p.file];
  if (
    p.from === "folder" &&
    typeof entry === "string" &&
    (!files[p.file] || isRecoveryCopy(p, p.file))
  )
    files[p.file] = { fallback: entry };
  return writeDraft(storage, key, p, tab, expected, JSON.stringify(files));
}
export function dropDraft(storage, key, p, tab) {
  return writeDraft(storage, key, p, tab, p.draft, null);
}

// Compare the whole snapshot, including stamps, immediately before either
// mutation. Even a confirmed replacement only applies to the version shown.
function writeDraft(storage, key, p, tab, expected, draft) {
  const shared = storage.getItem(key);
  const matches = shared === expected || shared === draft;
  if (matches && shared !== draft) {
    if (draft === null) storage.removeItem(key);
    else storage.setItem(key, draft);
  }
  if (!matches && draft !== null) tab?.setItem(key, draft);
  else tab?.removeItem(key);
  p.draft = draft;
  return matches;
}

// Unpack the recovery copy before merge. A real entry always wins over a
// snapshot. Older drafts may have only the edits to the imported files.
export function recoverEntry(p, drafts, { entry, files, stamps }) {
  const fallback = drafts[entry]?.fallback;
  if (fallback !== undefined) delete drafts[entry];
  if (entry in files) {
    if (isRecoveryCopy(p, entry))
      drafts[entry] = { text: files[entry], stamp: stamps[entry] };
    p.recoveredEntry = undefined;
  } else if (!drafts[entry] && p.sources[entry] === p.was[entry]) {
    const text = fallback ?? p.sources[entry];
    if (typeof text !== "string") return false;
    p.recoveredEntry = text;
    drafts[entry] = { text, was: null, stamp: null };
  }
  return true;
}

// Refresh the disk baseline for Options and Undo, keeping drafts (including
// edits in a project we left open) separate from permission to overwrite.
export function merge(p, drafts, { files, stamps = {} }, stateOf) {
  p.conflicts ??= new Set();
  for (const file of Object.keys({ ...p.sources, ...files, ...drafts })) {
    const draft = drafts[file];
    const disk = files[file] ?? null;
    const edited = p.sources[file] !== p.was[file];
    const text = draft?.text ?? (edited ? p.sources[file] : disk);
    const stamp = draft ? draft.stamp : expectedStamp(p, file);
    if (disk !== null && text !== disk && stamp !== stamps[file])
      p.conflicts.add(file);
    else if (draft || disk !== p.was[file] || disk === null)
      p.conflicts.delete(file);
    if (text === null) {
      for (const part of [p.sources, p.was, p.stamps, p.states])
        delete part[file];
      continue;
    }
    if (disk !== null && (draft || disk !== p.was[file])) {
      delete p.states[file];
      if (stateOf && text !== disk)
        p.states[file] = stateOf(disk).update({
          changes: change(disk, text),
        }).state;
    }
    p.sources[file] = text;
    p.was[file] = disk;
    p.stamps[file] = disk === null ? null : stamps[file];
  }
}
