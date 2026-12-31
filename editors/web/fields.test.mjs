import { test } from "node:test";
import assert from "node:assert/strict";
import { EditorState } from "@codemirror/state";
import { history, undoDepth } from "@codemirror/commands";
import { fields } from "./fields.js";

// Moving the keyboard to the next box blurs the previous one first.
function card(t, doc) {
  const nodes = [];
  function createElement(tag) {
    const node = {
      tag,
      style: {},
      append() {},
      select() {},
      focus() {
        if (page.activeElement === this) return;
        page.activeElement?.onblur?.();
        page.activeElement = this;
        this.onfocus?.();
      },
      replaceChildren(...children) {
        this.children = children;
      },
      prepend(...children) {
        this.children.unshift(...children);
      },
    };
    nodes.push(node);
    return node;
  }
  const { document } = globalThis;
  const page = { createElement };
  globalThis.document = page;
  t.after(() => (globalThis.document = document));
  const editor = {
    state: EditorState.create({ doc, extensions: history() }),
    dispatch(spec) {
      this.state = this.state.update(spec).state;
      panel.update("model");
    },
  };
  const panel = fields(
    createElement(),
    () => editor,
    () => {},
  );
  panel.update("model");
  const message = nodes.find((node) => node.className === "msg");
  const box = (label) => nodes.find((node) => node.ariaLabel === label);
  return {
    editor,
    message,
    page,
    box,
    type(label, value) {
      const input = box(label);
      input.focus();
      input.value = value;
      input.oninput();
      return input;
    },
    save(rejection) {
      if (panel.commit(rejection)) return editor.state.doc.toString();
    },
  };
}

test("clicking Save or exporting after an invalid blur preserves the rejected value", (t) => {
  const { message, type, save, page } = card(t, "width = 6m in 3m .. 12m");
  for (const value of ["20", "4/"]) {
    const input = type("width", value);
    for (const reason of ["Not saved. ", "Not exported. "]) {
      page.createElement("button").focus();
      assert.equal(save(reason), undefined);
      assert.equal(page.activeElement, input);
      assert.equal(input.value, value);
      assert.equal(message.children[0], reason);
    }
  }
});

test("save commits the visible number before blur, once", (t) => {
  const { editor, type, save } = card(t, "height = 3m");
  type("height", "4");
  assert.equal(save(), "height = 4m");
  const input = type("height", "+250mm");
  assert.equal(save(), "height = 4.25m");
  input.onblur();
  assert.equal(editor.state.doc.toString(), "height = 4.25m");
  assert.equal(undoDepth(editor.state), 2);
});

test("save applies arithmetic in either limit and accepts clearing a limit", (t) => {
  const { type, save } = card(t, "height = 3m in 1m .. 5m");
  type("height, least", "*2");
  assert.equal(save(), "height = 3m in 2m .. 5m");
  type("height, most", "8/2");
  assert.equal(save(), "height = 3m in 2m .. 4m");
  type("height, least", "");
  assert.equal(save(), "height = 3m");
});

test("an invalid box keeps focus and its text until corrected before save", (t) => {
  const doc = "height = 3m in 1m .. 5m";
  const { editor, message, page, type, save } = card(t, doc);
  for (const [label, value, reason] of [
    ["height", "4/", /Type a number or a sum/],
    ["height", "6", /over 5m/],
    ["height, least", "4", /between min and max/],
    ["height, most", "2", /between min and max/],
  ]) {
    const input = type(label, value);
    assert.equal(save(), undefined);
    assert.equal(page.activeElement, input);
    assert.equal(input.value, value);
    assert.equal(editor.state.doc.toString(), doc);
    assert.match(message.children.join(""), /Not saved/);
    assert.match(message.children.join(""), reason);
    input.onkeydown({ key: "Escape", preventDefault() {} });
  }
  type("height, most", "6");
  assert.equal(save(), "height = 3m in 1m .. 6m");
  assert.deepEqual(message.children, []);
});

test("Tab through unchanged limits keeps Allow it reachable and blocks stale saves", (t) => {
  const doc = "height = 6m in 3m .. 12m";
  const { editor, message, page, box, type, save } = card(t, doc);
  const value = type("height", "20");
  value.onkeydown({ key: "Enter" });
  const low = box("height, least");
  const high = box("height, most");
  low.focus();
  const allow = message.children.at(-1);
  assert.equal(allow.tag, "button");
  assert.equal(allow.textContent, "Allow it");
  high.focus();
  allow.focus();
  assert.match(message.children.join(""), /20m is over 12m/);
  assert.equal(message.children.at(-1), allow);
  assert.equal(save(), undefined);
  assert.equal(page.activeElement, value);
  assert.equal(value.value, "20");
  assert.equal(editor.state.doc.toString(), doc);
  low.focus();
  high.focus();
  assert.equal(save(), undefined);
  assert.equal(page.activeElement, value);
  low.focus();
  high.focus();
  const button = message.children.at(-1);
  button.focus();
  button.onclick();
  assert.equal(save(), "height = 20m in 3m .. 20m");
  assert.deepEqual(message.children, []);
});

test("saving after Shift+Tab cannot hide a rejected edit on a later card", (t) => {
  const doc = "width = 4m\nheight = 6m in 3m .. 12m";
  const { editor, page, type, save } = card(t, doc);
  const height = type("height", "20");
  const width = type("width", "5");
  assert.equal(save(), undefined);
  assert.equal(editor.state.doc.toString(), doc);
  assert.equal(height.value, "20");
  assert.equal(width.value, "5");
  assert.equal(page.activeElement, width);
});
