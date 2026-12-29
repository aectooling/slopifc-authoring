// Unsaved text, kept in the browser until it is saved or undone. A project `p`
// has, by file, `sources` (the text now), `was` (the text on disk, null if the
// file is gone) and `stamps` (the server's mark for that text).

export function keepDraft(storage, key, p) {
  const files = {};
  for (const [file, text] of Object.entries(p.sources))
    if (text !== p.was[file])
      files[file] = { text, was: p.was[file], stamp: p.stamps[file] };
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

// Take what is on disk now, except where there is unsaved text.
export function merge(p, drafts, { files, stamps = {} }) {
  for (const [file, text] of Object.entries(files)) {
    if (p.sources[file] !== p.was[file]) continue;
    p.stamps[file] = stamps[file];
    if (p.sources[file] === text) continue;
    p.was[file] = p.sources[file] = text;
    delete p.states[file];
  }
  // A draft from before there were stamps has none, and "" matches no file.
  for (const [file, { text, was, stamp = "" }] of Object.entries(drafts)) {
    p.was[file] = was;
    p.stamps[file] = stamp;
    p.sources[file] = text;
  }
  // Unsaved text of a file that is gone is all there is left of it.
  for (const file of Object.keys(p.sources)) {
    if (file in files) continue;
    if (p.sources[file] !== p.was[file]) p.was[file] = p.stamps[file] = null;
    else
      for (const part of [p.sources, p.was, p.stamps, p.states])
        delete part[file];
  }
}
