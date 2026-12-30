import { test } from "node:test";
import assert from "node:assert/strict";
import { EditorState, Transaction } from "@codemirror/state";
import { respaced } from "./language.js";
import { history, undo, redo, undoDepth } from "@codemirror/commands";
import { followHistory, linkedEdit, linkedHistory } from "./linked-edits.js";

const main = "house.slopifc",
  dims = "params/寸法_étage.slopifc";
const before = { [main]: "wall |> constrain(...)", [dims]: "centre = 3.7m" };
const after = { [main]: "wall", [dims]: "centre = 4.25m" };
const stateOf = (doc) =>
  EditorState.create({ doc, extensions: [history(), linkedHistory] });
function project(active) {
  const p = {
    active,
    file: main,
    sources: { ...before },
    states: { [active]: stateOf(before[active]) },
  };
  const editor = {
    get state() {
      return p.states[p.active];
    },
    dispatch(tr) {
      p.warning = followHistory(p, [tr], (message) => (p.notice = message));
      if (p.warning) return;
      p.states[p.active] = tr.state;
      p.sources[p.active] = tr.state.doc.toString();
    },
  };
  linkedEdit(p, editor, after, stateOf);
  return { p, editor };
}

test("a cross-file unlock is a single step from either file, including after Save copy", () => {
  for (const active of [main, dims]) {
    const { p, editor } = project(active);
    assert.deepEqual(p.sources, after);
    assert.equal(undoDepth(editor.state), 1);
    p.active = active === main ? dims : main;
    assert.ok(undo(editor));
    assert.deepEqual(p.sources, before);
    p.active = active;
    assert.ok(redo(editor));
    assert.deepEqual(p.sources, after);
    p.file = "copy.slopifc";
    for (const items of [p.states, p.sources]) {
      items[p.file] = items[main];
      delete items[main];
    }
    p.active = dims;
    undo(editor);
    assert.deepEqual(p.sources, {
      [p.file]: before[main],
      [dims]: before[dims],
    });
  }
});

test("formatting the unopened file on Save keeps a paired undo and redo", () => {
  const { p, editor } = project(main);
  const formatted = "centre  =  4.25m\n";
  p.states[dims] = p.states[dims].update({
    changes: respaced(after[dims], formatted),
    annotations: Transaction.addToHistory.of(false),
    userEvent: "format",
  }).state;
  p.sources[dims] = formatted;
  assert.ok(undo(editor));
  assert.equal(p.warning, undefined);
  assert.deepEqual(p.sources, {
    [main]: before[main],
    [dims]: "centre  =  3.7m\n",
  });
  assert.ok(redo(editor));
  assert.deepEqual(p.sources, { [main]: after[main], [dims]: formatted });
});

test("undo after a disk refresh protects the new file and releases the old history", () => {
  for (const reopened of [false, true]) {
    const { p, editor } = project(main);
    p.sources[dims] = "centre = 4.8m";
    delete p.states[dims];
    if (reopened) p.states[dims] = stateOf(p.sources[dims]);
    assert.ok(undo(editor));
    assert.equal(p.warning, undefined);
    assert.ok(p.notice.includes(dims));
    assert.equal(p.sources[main], before[main]);
    assert.equal(p.sources[dims], "centre = 4.8m");
    assert.equal(undoDepth(editor.state), 0);
    assert.ok(redo(editor));
    assert.equal(p.sources[main], after[main]);
    assert.equal(p.sources[dims], "centre = 4.8m");
  }
});

test("a newer edit in a sibling file blocks both sides of undo until it is undone", () => {
  const { p, editor } = project(main);
  p.active = dims;
  editor.dispatch(
    editor.state.update({ changes: { from: 0, insert: "# site\n" } }),
  );
  p.active = main;
  undo(editor);
  assert.ok(p.warning.includes(dims));
  assert.deepEqual(p.sources, { ...after, [dims]: "# site\n" + after[dims] });
  assert.equal(undoDepth(editor.state), 1);
  p.active = dims;
  undo(editor);
  assert.deepEqual(p.sources, after);
  p.active = main;
  undo(editor);
  assert.deepEqual(p.sources, before);
  redo(editor);
  assert.deepEqual(p.sources, after);
  p.active = dims;
  redo(editor);
  assert.equal(p.sources[dims], "# site\n" + after[dims]);
});
