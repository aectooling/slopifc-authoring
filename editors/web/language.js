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
  let worker, sent, waiting, legend;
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
          // Not what was wrong in an earlier text.
          if (doc && (params.version ?? doc.version) === doc.version)
            findings(fileOf(params.uri), doc.text, params.diagnostics);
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
    request("initialize", { rootUri: root }).then(
      ({ capabilities }) =>
        (legend = capabilities.semanticTokensProvider.legend),
      () => {},
    );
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
  function ask(method, { id, sources, file, position }, more) {
    sync(id, sources);
    return request("textDocument/" + method, {
      textDocument: { uri: uriOf(id, file) },
      position,
      ...more,
    });
  }
  // Each name in a file with its classes: what it is to the language, where it
  // comes from and what its value is.
  async function names(at) {
    const { data } = await ask("semanticTokens/full", at);
    const { tokenTypes, tokenModifiers } = legend;
    const starts = [0];
    for (const { index } of at.sources[at.file].matchAll(/\n/g))
      starts.push(index + 1);
    const found = [];
    let line = 0,
      character = 0;
    for (let i = 0; i < data.length; i += 5) {
      const [down, right, length, type, modifiers] = data.slice(i, i + 5);
      if (down) character = 0;
      line += down;
      character += right;
      const from = starts[line] + character;
      const is = tokenModifiers.filter((_, bit) => (modifiers >> bit) & 1);
      found.push({
        from,
        to: from + length,
        class: ["n-" + tokenTypes[type], ...is.map((m) => "is-" + m)].join(" "),
      });
    }
    return found;
  }
  return { fileOf, ask, names };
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

// The names, coloured by the language server. Until it answers, the marks move
// along with the text and a name that is typed on keeps its colour.
export const setNames = StateEffect.define();
export const nameMarks = StateField.define({
  create: () => Decoration.none,
  update(marks, tr) {
    marks = marks.map(tr.changes);
    for (const { value } of tr.effects.filter((e) => e.is(setNames)))
      marks = Decoration.set(
        value.map(({ from, to, class: name }) =>
          Decoration.mark({ class: name, inclusiveEnd: true }).range(from, to),
        ),
      );
    return marks;
  },
  provide: (field) => EditorView.decorations.from(field),
});

export const setFindings = StateEffect.define();
export const findingMarks = StateField.define({
  create: () => Decoration.none,
  update(marks, tr) {
    marks = marks.map(tr.changes);
    for (const { value } of tr.effects.filter((e) => e.is(setFindings))) {
      const text = tr.newDoc.toString();
      marks = Decoration.set(
        value
          .map(({ range, severity, code, message }) => ({
            from: offsetOf(text, range.start),
            to: offsetOf(text, range.end),
            value: Decoration.mark({
              class:
                severity === 1
                  ? "wrong"
                  : code === "W_UNUSED"
                    ? "unused"
                    : "doubt",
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
