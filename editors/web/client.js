import {
  EditorView,
  lineNumbers,
  highlightActiveLine,
  keymap,
  hoverTooltip,
} from "@codemirror/view";
import { EditorState } from "@codemirror/state";
import {
  StreamLanguage,
  HighlightStyle,
  syntaxHighlighting,
  bracketMatching,
} from "@codemirror/language";
import { tags } from "@lezer/highlight";
import {
  history,
  historyKeymap,
  defaultKeymap,
  indentWithTab,
} from "@codemirror/commands";
import {
  autocompletion,
  completionKeymap,
  closeBrackets,
  closeBracketsKeymap,
} from "@codemirror/autocomplete";
import { change, errorBlock, numberBefore, setError } from "./errors.js";
import { numbers } from "./numbers.js";

const $ = (selector) => document.querySelector(selector);
const picker = $("#sample"),
  files = $("#file"),
  frame = $("#view"),
  reset = $("#reset"),
  download = $("#download");
const language = StreamLanguage.define({
  token(s) {
    if (s.eatSpace()) return null;
    if (s.match(/#.*/)) return "comment";
    if (s.match(/"(?:[^"\\]|\\.)*"?/)) return "string";
    if (s.match(/[0-9]+(?:\.[0-9]+)?[a-zA-Z]*/)) return "number";
    if (s.match(/(?:import|as|if|then|else|true|false)\b/)) return "keyword";
    if (s.match(/[a-zA-Z_]\w*(?=\()/)) return "typeName";
    if (s.match(/[a-zA-Z_]\w*/)) return "variableName";
    s.next();
    return null;
  },
});
const colors = HighlightStyle.define([
  { tag: tags.comment, color: "#8eacbc" },
  { tag: tags.keyword, color: "#ddaafb" },
  { tag: tags.string, color: "#f3ca8c" },
  { tag: tags.number, color: "#80edd6" },
  { tag: tags.typeName, color: "#88cafa" },
]);
const theme = EditorView.theme(
  {
    "&": { backgroundColor: "#101d27", color: "#e1eaf1" },
    ".cm-gutters": {
      backgroundColor: "#101d27",
      color: "#688395",
      border: "none",
      minWidth: "35px",
    },
    ".cm-activeLine": { backgroundColor: "#192f3e" },
    ".cm-cursor": { borderLeftColor: "#8cf2cf" },
    ".cm-content": { caretColor: "#8cf2cf" },
    ".cm-content ::selection, .cm-content::selection": {
      backgroundColor: "#355c71",
    },
  },
  { dark: true },
);
let catalog,
  project,
  sources,
  active,
  id,
  editor,
  states, // one editor state per file, each with its own undo history
  building = false,
  revision = 0,
  ready = false,
  products = [],
  good, // the sources of the last model that built
  edited, // { file, at } of the last edit
  typedAt = 0,
  failure, // { message, file, line, column, since }
  errorTimer;
const drafts = new Map(),
  histories = new Map();
async function request(method, details = {}, signal) {
  const response = await fetch("/" + method, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ sample: id, file: active, sources, ...details }),
    signal,
  });
  if (!response.ok) throw Error(await response.text());
  return response;
}
async function languageAt(method, state, pos) {
  const line = state.doc.lineAt(pos);
  const position = { line: line.number - 1, character: pos - line.from };
  const v = revision,
    file = active;
  try {
    const result = await (await request(method, { position })).json();
    if (v === revision && file === active) return result;
  } catch {}
  return null;
}
async function complete(context) {
  const prefix = context.matchBefore(/\w*/);
  if (
    !context.explicit &&
    !prefix.text &&
    context.state.sliceDoc(context.pos - 1, context.pos) !== "."
  )
    return null;
  const data = await languageAt("completion", context.state, context.pos);
  if (!data || context.aborted) return null;
  return {
    from: prefix.from,
    options: (data.items ?? data).map((item) => ({
      label: item.label,
      detail: item.detail,
      info: item.documentation?.value ?? item.documentation,
      apply: item.insertText ?? item.label,
    })),
    validFor: /^\w*$/,
  };
}
const hover = hoverTooltip(
  async (view, pos) => {
    const word = view.state.wordAt(pos);
    if (!word) return null;
    const result = await languageAt("hover", view.state, pos);
    const value = result?.contents?.value ?? result?.contents;
    if (typeof value !== "string") return null;
    return {
      pos: word.from,
      end: word.to,
      above: true,
      create() {
        const dom = document.createElement("div");
        dom.className = "doc";
        dom.textContent = value
          .replaceAll(/^\x60{3}\w*\n?/gm, "")
          .replaceAll("\x60", "");
        return { dom };
      },
    };
  },
  { hoverTime: 450 },
);
function state(text) {
  return EditorState.create({
    doc: text,
    extensions: [
      lineNumbers(),
      history(),
      highlightActiveLine(),
      language,
      theme,
      syntaxHighlighting(colors),
      bracketMatching(),
      closeBrackets(),
      EditorView.lineWrapping,
      hover,
      errorBlock,
      numbers,
      autocompletion({ override: [complete], activateOnTypingDelay: 300 }),
      keymap.of([
        ...completionKeymap,
        ...closeBracketsKeymap,
        ...defaultKeymap,
        ...historyKeymap,
        indentWithTab,
      ]),
      EditorView.contentAttributes.of({
        "aria-label": "slopifc source",
        spellcheck: "false",
      }),
      EditorView.updateListener.of((update) => {
        if (!update.docChanged) return;
        update.changes.iterChanges((a, b, c, to) => {
          edited = { file: active, at: to };
        });
        typedAt = Date.now();
        sources[active] = update.state.doc.toString();
        dirty();
        schedule();
      }),
    ],
  });
}
function dirty() {
  reset.disabled = sources[active] === project.sources[active];
  for (const option of files.options)
    option.textContent =
      option.value +
      (sources[option.value] === project.sources[option.value] ? "" : " •");
}
function openFile(name, line, column) {
  if (name !== active || !states[name]) {
    if (states[active]) states[active] = editor.state;
    states[name] ??= state(sources[name]);
    active = files.value = name;
    if (editor) editor.setState(states[name]);
    else editor = new EditorView({ state: states[name], parent: $("#editor") });
    editor.scrollDOM.scrollTop = 0;
  }
  dirty();
  showError();
  if (line) {
    const l = editor.state.doc.line(Math.min(line, editor.state.doc.lines));
    const anchor =
      l.from +
      Array.from(l.text)
        .slice(0, column - 1)
        .join("").length;
    editor.dispatch({
      selection: { anchor },
      effects: EditorView.scrollIntoView(anchor, { y: "center" }),
    });
    editor.focus();
  }
}
function post(type, values = {}) {
  frame.contentWindow.postMessage(
    { type, revision, ...values },
    location.origin,
  );
}
// Wait for a pause, so that a half-typed number is not an error.
function showError() {
  clearTimeout(errorTimer);
  if (failure) {
    const wait = Math.max(typedAt, failure.since) + 500 - Date.now();
    if (wait > 0) {
      errorTimer = setTimeout(showError, wait);
      return;
    }
  }
  if (failure) post("error", { message: failure.message });
  editor.dispatch({ effects: setError.of(failure ? errorHere() : null) });
}
function errorHere() {
  const { message, file, line, column } = failure;
  // The compiler reports 1:1 when it does not know the place.
  const known = file in sources && (line > 1 || column > 1);
  const here = edited ?? (known ? { file } : { file: active, at: 0 });
  const above = here.file !== active;
  const start = (n) => editor.state.doc.line(Math.min(n, editor.state.doc.lines)).from;
  const at = above ? 0 : (here.at ?? start(line));
  const same =
    known && file === active && !above && start(line) === editor.state.doc.lineAt(Math.min(at, editor.state.doc.length)).from;
  const target =
    known && !same
      ? [file, line, column]
      : above
        ? [here.file, sources[here.file].slice(0, here.at).split("\n").length, 1]
        : null;
  return {
    at,
    above,
    message,
    place: target && target[0].replace(/^.*\/|\.slopifc$/g, "") + " line " + target[1],
    go: target && (() => openFile(...target)),
    shown: good && here.file && numberBefore(good[here.file], sources[here.file]),
    back: good && goBack,
  };
}
function goBack() {
  for (const file of Object.keys(good)) {
    if (good[file] === sources[file]) continue;
    if (file === active) editor.dispatch({ changes: change(sources[file], good[file]) });
    else {
      const changes = change(sources[file], good[file]);
      states[file] = states[file].update({ changes }).state;
      sources[file] = good[file];
    }
  }
  schedule();
}
// One build at a time, always of the newest text.
async function schedule() {
  revision++;
  if (!ready || building) return;
  building = true;
  let current;
  while (current !== revision) {
    current = revision;
    const built = { ...sources },
      from = id;
    let scene, error;
    try {
      scene = await (await request("preview")).arrayBuffer();
    } catch (e) {
      error = e;
    }
    // A picture of slightly older text is still worth showing during a drag.
    if (from !== id) continue;
    if (scene) {
      const end = 4 + new DataView(scene).getUint32(0, true);
      products = JSON.parse(
        new TextDecoder().decode(new Uint8Array(scene, 4, end - 4)),
      ).products;
      post("scene", { data: scene });
      good = built;
      failure = null;
    } else failure = located(error.message);
    showError();
  }
  building = false;
}
function located(text) {
  const m = text.match(/^(.+?\.slopifc):(\d+):(\d+) ([^]*)$/);
  return {
    message: m ? m[4] : text,
    file: m?.[1].replaceAll("\\", "/"),
    line: Number(m?.[2]),
    column: Number(m?.[3]),
    since: failure?.since ?? Date.now(),
  };
}
function choose() {
  ready = false;
  products = [];
  good = edited = failure = null;
  id = picker.value;
  project = catalog[id];
  if (!drafts.has(id)) drafts.set(id, { ...project.sources });
  sources = drafts.get(id);
  if (states?.[active]) states[active] = editor.state;
  if (!histories.has(id)) histories.set(id, {});
  states = histories.get(id);
  active = undefined;
  files.replaceChildren(...Object.keys(sources).map((n) => new Option(n, n)));
  $("#hint").textContent = project.hint;
  openFile(project.focus);
  schedule();
  frame.src = "/view.html?sample=" + id;
}
window.addEventListener("message", (e) => {
  if (e.origin !== location.origin || e.source !== frame.contentWindow) return;
  const m = e.data;
  if (m.type === "ready") {
    ready = true;
    schedule();
  }
  if (m.type === "source" && m.revision === revision) {
    const p = products.find((p) => p.guid === m.guid)?.source;
    if (p && Object.hasOwn(sources, p.path)) openFile(p.path, p.line, p.column);
  }
});
picker.onchange = choose;
files.onchange = () => openFile(files.value);
reset.onclick = () =>
  editor.dispatch({
    changes: {
      from: 0,
      to: editor.state.doc.length,
      insert: project.sources[active],
    },
  });
download.onclick = async () => {
  const name = id;
  download.disabled = true;
  try {
    const a = document.createElement("a");
    const url = URL.createObjectURL(await (await request("export")).blob());
    a.href = url;
    a.download = name + ".ifc";
    a.click();
    setTimeout(() => URL.revokeObjectURL(url), 30000);
  } catch (e) {
    window.alert(e.message);
  } finally {
    download.disabled = false;
  }
};
async function start() {
  catalog = await (await fetch("/samples")).json();
  picker.replaceChildren(
    ...Object.entries(catalog).map(([key, p]) => new Option(p.title, key)),
  );
  choose();
}
start().catch((e) => ($("#status").textContent = e.message));
