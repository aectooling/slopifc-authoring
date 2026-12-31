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

export function keepDraft(storage, key, p) {
  const files = {};
  for (const [file, text] of Object.entries(p.sources))
    if (text !== p.was[file])
      files[file] = { text, was: p.was[file], stamp: expectedStamp(p, file) };
  if (!Object.keys(files).length) return dropDraft(storage, key, p);
  const draft = JSON.stringify(files);
  storage.setItem(key, draft);
  p.draft = draft;
}
// Another tab can have its own draft of the same project. Leave that alone.
export function dropDraft(storage, key, p) {
  if (storage.getItem(key) === p.draft) storage.removeItem(key);
  p.draft = null;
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
