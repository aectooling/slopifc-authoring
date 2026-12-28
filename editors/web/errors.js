// The build error, drawn as a block under the line that was edited last.
import { Decoration, EditorView, WidgetType } from "@codemirror/view";
import { StateEffect, StateField } from "@codemirror/state";

export const setError = StateEffect.define();
class Block extends WidgetType {
  constructor(error) {
    super();
    this.error = error;
  }
  eq({ error }) {
    const key = ({ message, shown, seen, places }) =>
      [message, shown, seen, ...places.map((p) => p.text)].join("\n");
    return key(error) === key(this.error);
  }
  toDOM() {
    // The editor does not count a margin, so the box stands in a block with room.
    const dom = document.createElement("div");
    dom.className = "room";
    dom.append(errorBox(this.error));
    return dom;
  }
  ignoreEvent() {
    return true;
  }
}
export function errorBox({ message, shown, seen, places, back }) {
  const dom = document.createElement("div");
  dom.className = "err";
  dom.setAttribute("role", "alert");
  dom.append(message);
  const button = (text, action) => {
    const b = document.createElement("button");
    b.textContent = text;
    b.onclick = action;
    return b;
  };
  for (const { text, go } of places) dom.append("  ", button(text, go));
  if (back) {
    const more = document.createElement("div");
    more.append(
      ...(seen
        ? [
            `Showing the last model that worked${shown ? ", " + shown : ""}. `,
            button("Go back to it", back),
          ]
        : [button("Go back to the text that worked", back)]),
    );
    dom.append(more);
  }
  return dom;
}
export const errorBlock = StateField.define({
  create: () => Decoration.none,
  update(blocks, tr) {
    blocks = blocks.map(tr.changes);
    for (const { value } of tr.effects.filter((e) => e.is(setError))) {
      if (!value) return Decoration.none;
      const { at, above, ...error } = value;
      const line = tr.state.doc.lineAt(Math.min(at, tr.state.doc.length));
      return Decoration.set(
        Decoration.widget({
          widget: new Block(error),
          block: true,
          side: above ? -1 : 1,
        }).range(above ? line.from : line.to),
      );
    }
    return blocks;
  },
  provide: (field) => EditorView.decorations.from(field),
});

// A message from the compiler: "file:line:column: message", and at its end the
// place in a library, "(in std:name:line:column)", if that is where it arose.
// The compiler reports 1:1 when it does not know the place.
export function located(text) {
  const place = (file, line, column) =>
    file && (line > 1 || column > 1)
      ? { file: file.replaceAll("\\", "/"), line: +line, column: +column }
      : undefined;
  const [, message, ...library] = text.match(
    /^([^]*?)(?:\s*\(in (std:\w+):(\d+):(\d+)\))?$/,
  );
  const m = message.match(/^(std:\w+|.+?\.slopifc):(\d+):(\d+):? ([^]*)$/);
  return {
    message: m ? m[4] : message,
    place: m ? place(...m.slice(1, 4)) : undefined,
    library: place(...library),
  };
}

// The smallest single replacement that turns text a into text b.
export function change(a, b) {
  let from = 0,
    end = 0;
  const most = Math.min(a.length, b.length);
  while (from < most && a[from] === b[from]) from++;
  while (end < most - from && a.at(-1 - end) === b.at(-1 - end)) end++;
  return { from, to: a.length - end, insert: b.slice(from, b.length - end) };
}
// The number that changed, as it was in the text that worked.
export function numberBefore(good, now) {
  const { from, to } = change(good, now);
  for (const m of good.matchAll(/(?<![\w.])\d+(?:\.\d+)?[A-Za-z]*/g))
    if (m.index <= from && m.index + m[0].length >= to) return m[0];
}
