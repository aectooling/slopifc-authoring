// The editor keeps a separate history for each source file. Releasing an
// opening can remove a rule in one and set its current centre in another.
// Give those transactions a common identity, retained by undo and redo.
import { StateEffect, StateField } from "@codemirror/state";
import {
  invertedEffects,
  isolateHistory,
  redo,
  undo,
} from "@codemirror/commands";
import { change } from "./errors.js";

const together = StateEffect.define();
// Reloading changed text from disk starts a new undo history for that file.
// Never let an old link overwrite that text, or block older local edits.
const generation = StateField.define({
  create: () => ({}),
  update: (id) => id,
});
const linkOf = (tr) => tr.effects.find((e) => e.is(together));
export const linkedHistory = [
  generation,
  invertedEffects.of((tr) => {
    const link = linkOf(tr);
    return link ? [link] : [];
  }),
];

function write(p, updates) {
  for (const [file, state] of updates) {
    p.states[file] = state;
    p.sources[file] = state.doc.toString();
  }
}

// The active file is one of the changed files. Update its siblings before
// dispatching it, so the editor sees one complete project and builds once.
export function linkedEdit(p, editor, texts, stateOf) {
  const files = Object.keys(texts);
  for (const file of files) p.states[file] ??= stateOf(p.sources[file]);
  // A saved copy can have a different entry filename.
  const link = together.of(
    files.map((file) => ({
      ref: file === p.file ? null : file,
      id: (file === p.active ? editor.state : p.states[file]).field(generation),
    })),
  );
  const spec = (file) => ({
    changes: change(p.sources[file], texts[file]),
    effects: [link],
    annotations: isolateHistory.of("full"),
  });
  const updates = files
    .filter((file) => file !== p.active)
    .map((file) => [file, p.states[file].update(spec(file)).state]);
  const main = editor.state.update(spec(p.active));
  write(p, updates);
  editor.dispatch(main);
}

// Only apply the history step when all participating files are at the same
// step. Asking CodeMirror for an undo transaction leaves its state untouched.
export function followHistory(p, transactions, notify) {
  const updates = new Map();
  const replaced = [];
  for (const tr of transactions) {
    const action = tr.isUserEvent("undo")
      ? undo
      : tr.isUserEvent("redo")
        ? redo
        : null;
    if (!action) continue;
    const link = linkOf(tr);
    if (!link) continue;
    for (const { ref, id } of link.value) {
      const file = ref ?? p.file;
      if (file === p.active) continue;
      const state = updates.get(file) ?? p.states[file];
      if (!state || state.field(generation, false) !== id) {
        replaced.push(file);
        continue;
      }
      let next;
      action({ state, dispatch: (transaction) => (next = transaction) });
      if (!next || linkOf(next)?.value !== link.value)
        return (
          "This change also affects " +
          file +
          ". Check the newer edits there first."
        );
      updates.set(file, next.state);
    }
  }
  write(p, updates);
  if (replaced.length)
    notify?.(
      "Kept the newer version on disk for " +
        replaced.join(", ") +
        ". Check the linked values.",
    );
}
