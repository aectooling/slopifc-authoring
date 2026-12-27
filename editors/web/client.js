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
  controller,
  timer,
  revision = 0,
  ready = false,
  products = [];
const drafts = new Map();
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
  active = files.value = name;
  if (!editor)
    editor = new EditorView({
      state: state(sources[name]),
      parent: $("#editor"),
    });
  else editor.setState(state(sources[name]));
  editor.scrollDOM.scrollTop = 0;
  dirty();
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
function schedule(delay = 220) {
  controller?.abort();
  clearTimeout(timer);
  const current = ++revision;
  if (!ready) return;
  post("pending");
  timer = setTimeout(async () => {
    const start = performance.now();
    controller = new AbortController();
    try {
      const bytes = await (
        await request("preview", {}, controller.signal)
      ).arrayBuffer();
      if (current !== revision) return;
      const end = 4 + new DataView(bytes).getUint32(0, true);
      products = JSON.parse(
        new TextDecoder().decode(new Uint8Array(bytes, 4, end - 4)),
      ).products;
      post("scene", { data: bytes });
      $("#status").textContent =
        "Built in " +
        Math.round(performance.now() - start) +
        " ms · Ctrl+Space for suggestions";
    } catch (e) {
      if (current !== revision) return;
      post("error", { message: e.message });
      $("#status").textContent =
        "Fix the highlighted build error to refresh the model.";
    }
  }, delay);
}
function choose() {
  ready = false;
  products = [];
  id = picker.value;
  project = catalog[id];
  if (!drafts.has(id)) drafts.set(id, { ...project.sources });
  sources = drafts.get(id);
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
    schedule(0);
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
