// Drag any number in the text to change it.
import {
  Decoration,
  EditorView,
  keymap,
  MatchDecorator,
  ViewPlugin,
} from "@codemirror/view";
import {
  Annotation,
  EditorSelection,
  Prec,
  StateEffect,
  StateField,
  Transaction,
} from "@codemirror/state";
import { isolateHistory, undo } from "@codemirror/commands";
import { parameters } from "./parameters.js";

// Comments, strings and names are matched first, so their digits are skipped.
const token = /#.*|"(?:[^"\\]|\\.)*"|[A-Za-z_]\w*|(\d+(?:\.\d+)?)([A-Za-z]*)/g;
const pixels = 16; // per step
const steps = { m: 0.1, mm: 10, cm: 1, deg: 1 };

const mark = Decoration.mark({ class: "num" });
const matcher = new MatchDecorator({
  regexp: token,
  decorate(add, from, to, match) {
    if (match[1]) add(from, to, mark);
  },
});
const underline = ViewPlugin.define(
  (view) => ({
    marks: matcher.createDeco(view),
    update(u) {
      this.marks = matcher.updateDeco(u, this.marks);
    },
  }),
  { decorations: (plugin) => plugin.marks },
);

const setHeld = StateEffect.define();
const held = StateField.define({
  create: () => Decoration.none,
  update(range, tr) {
    range = range.map(tr.changes);
    for (const { value } of tr.effects.filter((e) => e.is(setHeld)))
      range = value
        ? Decoration.set(
            Decoration.mark({ class: "held", inclusive: true }).range(
              value.from,
              value.to,
            ),
          )
        : Decoration.none;
    return range;
  },
  provide: (field) => EditorView.decorations.from(field),
});

// The number at a position, with its sign when the minus belongs to it.
function numberAt(state, pos) {
  const line = state.doc.lineAt(pos);
  for (const m of line.text.matchAll(token)) {
    const start = line.from + m.index;
    if (!m[1] || pos < start || pos > start + m[0].length) continue;
    const before = line.text.slice(0, m.index);
    const minus = /(^|[-+*/=<>(,:[{]|\b(?:and|or|not|if|then|else))\s*-$/.test(
      before,
    );
    // Limits written after the number hold here too, as in 20 in 4 .. 40.
    const { limits } =
      parameters(line.text).find(
        (p) => line.from + p.to === start + m[1].length,
      ) ?? {};
    const operand = /[\w)\]}]\s*[-+*/]\s*$/.test(before) && !minus;
    return {
      from: start - (minus ? 1 : 0),
      digits: start,
      end: start + m[1].length,
      to: start + m[0].length,
      value: Number(m[1]) * (minus ? -1 : 1),
      decimals: m[1].split(".")[1]?.length ?? 0,
      unit: m[2],
      // "x - -10mm" reads badly, so an operand stops at zero.
      least: limits?.low ?? (operand ? 0 : -Infinity),
      most: limits?.high ?? Infinity,
    };
  }
}
function stepped(number, count) {
  const step =
    steps[number.unit] ?? (number.decimals ? 10 ** -number.decimals : 1);
  const decimals = Math.max(number.decimals, step < 1 ? 1 : 0);
  const value = Math.min(
    number.most,
    Math.max(number.least, number.value + count * step),
  );
  let text = value.toFixed(decimals);
  while (
    text.includes(".") &&
    text.split(".")[1].length > number.decimals &&
    text.endsWith("0")
  )
    text = text.slice(0, -1);
  text = text.replace(/\.$/, "");
  return Number(text) === 0 ? text.replace("-", "") : text;
}

// On every change that a drag makes.
export const dragged = Annotation.define();
// Changes the text at `from` while something is dragged. All of it is one step
// of the history: the changes have one time, so each joins the one before.
export function hold(view, from, original) {
  let shown = original,
    changed = false;
  const time = Date.now();
  const put = (text) => {
    if (text === shown) return;
    const first = changed ? [] : [isolateHistory.of("before")];
    view.dispatch({
      changes: { from, to: from + shown.length, insert: text },
      annotations: [dragged.of(true), Transaction.time.of(time), ...first],
    });
    shown = text;
    changed = true;
  };
  const end = (cancelled) => {
    if (!changed) return;
    // Back where it started, there is nothing to keep.
    if (cancelled || shown === original) undo(view);
    view.dispatch({ annotations: isolateHistory.of("after") });
  };
  return { put, end };
}

function drag(view, down) {
  const pos = view.posAtCoords({ x: down.clientX, y: down.clientY }, false);
  const number = numberAt(view.state, pos);
  if (!number) return false;
  const { from } = number;
  const { put, end: letGo } = hold(
    view,
    from,
    view.state.sliceDoc(from, number.end),
  );
  let x = down.clientX,
    count = 0,
    moved = false;
  const move = (e) => {
    const n = Math.trunc((e.clientX - x) / pixels);
    if (!n) return;
    if (!moved) {
      moved = true;
      document.body.classList.add("dragging");
      view.dispatch({
        selection: { anchor: number.to },
        effects: setHeld.of(number),
      });
    }
    x += n * pixels;
    count += n * (e.shiftKey ? 10 : 1);
    put(stepped(number, count));
  };
  const end = (e) => {
    removeEventListener("pointermove", move);
    removeEventListener("pointerup", end);
    removeEventListener("pointercancel", end);
    document.body.classList.remove("dragging");
    view.focus();
    if (!moved) return view.dispatch({ selection: { anchor: pos } });
    letGo(e.type === "pointercancel");
    view.dispatch({ effects: setHeld.of(null) });
  };
  addEventListener("pointermove", move);
  addEventListener("pointerup", end);
  addEventListener("pointercancel", end);
  return true;
}
function step(count) {
  return (view) => {
    const number = numberAt(view.state, view.state.selection.main.head);
    if (!number) return false;
    view.dispatch({
      changes: {
        from: number.from,
        to: number.end,
        insert: stepped(number, count),
      },
      userEvent: "step",
    });
    return true;
  };
}
const onNumber = (e) => e.button === 0 && e.target.closest?.(".num");
export const numbers = [
  underline,
  held,
  EditorView.domEventHandlers({
    pointerdown: (e, view) => {
      if (onNumber(e)) drag(view, e);
    },
    // Keep the editor from selecting text while the number is dragged.
    mousedown: (e, view) => {
      if (!onNumber(e)) return false;
      e.preventDefault();
      if (e.detail === 2) {
        const n = numberAt(
          view.state,
          view.posAtCoords({ x: e.clientX, y: e.clientY }, false),
        );
        if (n) {
          // Runs after the pointerup that places the cursor.
          addEventListener(
            "pointerup",
            () =>
              view.dispatch({
                selection: EditorSelection.single(n.digits, n.end),
              }),
            { once: true },
          );
        }
      }
      return true;
    },
  }),
  Prec.high(
    keymap.of([
      { key: "Alt-ArrowUp", run: step(1), shift: step(10) },
      { key: "Alt-ArrowDown", run: step(-1), shift: step(-10) },
    ]),
  ),
];
