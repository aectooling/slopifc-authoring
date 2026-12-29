// The slopifc language server in this page. It sees the text of the project as
// open documents, and only when there is a question or a pause.
import { kinds } from "./wasm.js";
import { Decoration, EditorView } from "@codemirror/view";
import {
  EditorState,
  RangeSetBuilder,
  StateEffect,
  StateField,
} from "@codemirror/state";
import { change } from "./errors.js";

const root = "file:///";
const std = /^(?:slopifc-std:|file:\/\/\/std)\/(\w+)\.slopifc$/;

// `findings` is called with a file and what is wrong in its text.
export function languageServer(start, findings) {
  let worker, sent, waiting;
  let last = 0;
  // Each project has a folder of its own, so that late news of the one before
  // is not taken for this one.
  const uriOf = (id, file) =>
    file.startsWith("std:")
      ? `${root}std/${file.slice(4)}.slopifc`
      : `${root}${id}/${file.split("/").map(encodeURIComponent).join("/")}`;
  const fileOf = (uri) => {
    const [, name] = uri.match(std) ?? [];
    if (name) return "std:" + name;
    return decodeURIComponent(uri.slice(root.length).replace(/^\d+\//, ""));
  };
  const send = (method, params, id) =>
    worker.postMessage({ jsonrpc: "2.0", id, method, params });
  function request(method, params) {
    return new Promise((ok, fail) => {
      waiting.set(++last, { ok, fail });
      send(method, params, last);
    });
  }
  function begin() {
    sent = new Map();
    waiting = new Map();
    worker = start();
    worker.onmessage = ({ data }) => {
      for (const { id, method, params, result, error } of data) {
        if (method) {
          const doc = sent.get(params.uri);
          if (doc) findings(fileOf(params.uri), doc.text, params.diagnostics);
          continue;
        }
        const { ok, fail } = waiting.get(id) ?? {};
        waiting.delete(id);
        if (error) fail?.(Error(error.message));
        else ok?.(result);
      }
    };
    // The next question starts a new one.
    worker.onerror = () => {
      worker.terminate();
      worker = null;
      for (const { fail } of waiting.values())
        fail(Error("The language server has stopped."));
    };
    request("initialize", { rootUri: root }).catch(() => {});
  }
  function sync(id, sources) {
    if (!worker) begin();
    const now = new Map(
      Object.entries(sources).map(([file, text]) => [uriOf(id, file), text]),
    );
    for (const uri of sent.keys()) {
      if (now.has(uri)) continue;
      sent.delete(uri);
      send("textDocument/didClose", { textDocument: { uri } });
    }
    // The entry is the first file. It comes last here, when all it needs is
    // there, so the project is checked once.
    for (const [uri, text] of [...now].reverse()) {
      const doc = sent.get(uri);
      if (doc?.text === text) continue;
      const version = (doc?.version ?? 0) + 1;
      sent.set(uri, { text, version });
      if (doc)
        send("textDocument/didChange", {
          textDocument: { uri, version },
          contentChanges: [{ text }],
        });
      else
        send("textDocument/didOpen", { textDocument: { uri, version, text } });
    }
  }
  return {
    fileOf,
    ask(method, { id, sources, file, position }, more) {
      sync(id, sources);
      return request("textDocument/" + method, {
        textDocument: { uri: uriOf(id, file) },
        position,
        ...more,
      });
    },
  };
}

// ---- Places ----
// The server counts lines and UTF-16 units from 0, the editor only units.
export function offsetOf(text, { line, character }) {
  let from = 0;
  while (line-- > 0) from = text.indexOf("\n", from) + 1;
  return from + character;
}
export const changesOf = (text, edits) =>
  edits.map(({ range, newText }) => ({
    from: offsetOf(text, range.start),
    to: offsetOf(text, range.end),
    insert: newText,
  }));
export const applied = (text, changes) =>
  [...changes]
    .sort((a, b) => b.from - a.from)
    .reduce(
      (t, { from, to, insert }) => t.slice(0, from) + insert + t.slice(to),
      text,
    );

// The formatter only changes the space between the characters. Kept as single
// changes, the cursor and the marks stay where they are.
export function respaced(a, b) {
  const gap = /\s*/y;
  const at = (text, from) => {
    gap.lastIndex = from;
    return gap.exec(text)[0];
  };
  const changes = [];
  for (let i = 0, j = 0; i < a.length || j < b.length; i++, j++) {
    const old = at(a, i),
      now = at(b, j);
    if (old !== now) {
      const { from, to, insert } = change(old, now);
      changes.push({ from: i + from, to: i + to, insert });
    }
    i += old.length;
    j += now.length;
  }
  return changes;
}

// ---- Marks in the text ----
const classes = Object.fromEntries(
  kinds.map((kind) => [kind, Decoration.mark({ class: "t-" + kind })]),
);
export function colours(server) {
  const paint = (doc) => {
    const marks = new RangeSetBuilder();
    for (const { from, to, kind } of server.colors(doc.toString()))
      marks.add(from, to, classes[kind]);
    return marks.finish();
  };
  return [
    StateField.define({
      create: ({ doc }) => paint(doc),
      update: (marks, tr) => (tr.docChanged ? paint(tr.newDoc) : marks),
      provide: (field) => EditorView.decorations.from(field),
    }),
    EditorState.languageData.of(() => [{ commentTokens: { line: "#" } }]),
  ];
}

export const setFindings = StateEffect.define();
export const findingMarks = StateField.define({
  create: () => Decoration.none,
  update(marks, tr) {
    marks = marks.map(tr.changes);
    for (const { value } of tr.effects.filter((e) => e.is(setFindings))) {
      const text = tr.newDoc.toString();
      marks = Decoration.set(
        value
          .map(({ range, severity, message }) => ({
            from: offsetOf(text, range.start),
            to: offsetOf(text, range.end),
            value: Decoration.mark({
              class: severity === 1 ? "wrong" : "unused",
              message,
            }),
          }))
          .filter(({ from, to }) => from < to),
        true,
      );
    }
    return marks;
  },
  provide: (field) => EditorView.decorations.from(field),
});
export function messagesAt(state, pos) {
  const messages = [];
  state.field(findingMarks).between(pos, pos, (from, to, { spec }) => {
    messages.push(spec.message);
  });
  return messages;
}
