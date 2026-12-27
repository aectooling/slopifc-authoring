import {
  EditorView,
  highlightActiveLine,
  hoverTooltip,
  keymap,
} from "@codemirror/view";
import { EditorState } from "@codemirror/state";
import {
  HighlightStyle,
  StreamLanguage,
  bracketMatching,
  syntaxHighlighting,
} from "@codemirror/language";
import { tags } from "@lezer/highlight";
import {
  defaultKeymap,
  history,
  historyKeymap,
  indentWithTab,
} from "@codemirror/commands";
import {
  autocompletion,
  closeBrackets,
  closeBracketsKeymap,
  completionKeymap,
} from "@codemirror/autocomplete";
import { change, errorBlock, numberBefore, setError } from "./errors.js";
import { numbers } from "./numbers.js";

const $ = (selector) => document.querySelector(selector);
const element = (tag, props = {}, ...children) => {
  const dom = Object.assign(document.createElement(tag), props);
  dom.append(...children);
  return dom;
};
const short = (file) => file.replace(/^.*\/|\.slopifc$/g, "");

async function request(action, body = {}) {
  const response = await fetch("/" + action, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  }).catch(() => {
    throw Error("The playground has stopped. Start it again in the terminal.");
  });
  if (response.headers.get("Content-Type") !== "application/json")
    return response.arrayBuffer();
  const result = await response.json();
  if (!response.ok) throw Object.assign(Error(result.message), result);
  return result;
}

// ---- Projects ----
// from: "examples", "folder" or "new". was: the text on disk. sources: the text
// now. good: the text of the last model that built. states: one editor state
// per file, so each keeps its own undo history.
const projects = new Map();
let folder, // the user's folder, if one is open
  current, // the project in the editor
  shown, // the project in the view
  editor;
const idOf = ({ from, entry }) => ({ from, entry });
const keyOf = ({ from, entry }) => from + "/" + entry;
const isDirty = (p) => Object.keys(p.sources).some((f) => p.sources[f] !== p.was[f]);

// Unsaved text is kept in the browser until it is saved or undone.
const draftKey = (p) =>
  "slopifc " + (p.from === "folder" ? folder + "/" + p.entry : keyOf(p));
const draftOf = (p) => JSON.parse(localStorage.getItem(draftKey(p)) ?? "{}");
function keepDraft(p) {
  const files = {};
  for (const [file, text] of Object.entries(p.sources))
    if (text !== p.was[file]) files[file] = { text, was: p.was[file] };
  try {
    if (Object.keys(files).length)
      localStorage.setItem(draftKey(p), JSON.stringify(files));
    else localStorage.removeItem(draftKey(p));
  } catch {
    note("The browser has no room left for unsaved text. Save your work.");
  }
}
async function load(id) {
  const key = keyOf(id);
  const { entry, files } = await request("open", { project: idOf(id) });
  const known = projects.get(key);
  const p = known ?? { ...id, active: entry, was: {}, sources: {}, states: {} };
  const drafts = known ? {} : draftOf(p);
  for (const [file, text] of Object.entries(files)) {
    if (p.sources[file] === text || p.sources[file] !== p.was[file]) continue;
    p.was[file] = p.sources[file] = text;
    delete p.states[file];
    if (!drafts[file]) continue;
    // Undo leads from the draft back to the text on disk.
    const { was, text: draft } = drafts[file];
    p.was[file] = was;
    p.sources[file] = draft;
    p.states[file] = stateOf(was ?? text).update({
      changes: change(was ?? text, draft),
    }).state;
  }
  p.file = entry;
  projects.set(key, p);
  return p;
}

// ---- Editor ----
const language = StreamLanguage.define({
  token(s) {
    if (s.eatSpace()) return null;
    if (s.match(/#.*/)) return "comment";
    if (s.match(/"(?:[^"\\]|\\.)*"?/)) return "string";
    if (s.match(/(?:import|as|if|then|else|do|end|and|or|not|true|false)\b/))
      return "keyword";
    if (s.match(/\w+/)) return null;
    s.next();
    return null;
  },
});
const colors = HighlightStyle.define([
  { tag: tags.comment, color: "var(--soft)" },
  { tag: [tags.keyword, tags.string], color: "var(--mid)" },
]);
async function ask(method, state, pos) {
  const p = current,
    file = p.active,
    line = state.doc.lineAt(pos);
  const position = { line: line.number - 1, character: pos - line.from };
  try {
    const answer = await request("ask", {
      project: idOf(p),
      sources: { ...p.sources, [file]: state.doc.toString() },
      question: { method, file, position },
    });
    if (p === current && file === p.active && editor.state.doc.eq(state.doc))
      return answer;
  } catch {}
  return null;
}
async function complete(context) {
  const prefix = context.matchBefore(/\w*/);
  const before = context.state.sliceDoc(context.pos - 1, context.pos);
  if (!context.explicit && !prefix.text && before !== ".") return null;
  const data = await ask("completion", context.state, context.pos);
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
    if (!word || /^\d/.test(view.state.sliceDoc(word.from, word.to))) return null;
    const answer = await ask("hover", view.state, pos);
    const value = answer?.contents?.value ?? answer?.contents;
    if (typeof value !== "string") return null;
    const textContent = value.replaceAll(/^`{3}\w*\n?/gm, "").replaceAll("`", "");
    return {
      pos: word.from,
      end: word.to,
      above: true,
      create: () => ({ dom: element("div", { className: "doc", textContent }) }),
    };
  },
  { hoverTime: 450 },
);
const extensions = [
  history(),
  highlightActiveLine(),
  language,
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
    if (update.docChanged) edited(update);
  }),
];
const stateOf = (doc) => EditorState.create({ doc, extensions });

function edited(update) {
  const p = current;
  update.changes.iterChanges((a, b, from, to) => {
    p.edited = { file: p.active, at: to };
  });
  if (!update.transactions.some((tr) => tr.isUserEvent("drag")))
    p.typedAt = Date.now();
  p.sources[p.active] = update.state.doc.toString();
  keepDraft(p);
  heading();
  build();
}
function openFile(file, line, column = 1) {
  const p = current;
  p.active = file;
  p.states[file] ??= stateOf(p.sources[file]);
  if (!editor) editor = new EditorView({ parent: $("#editor") });
  editor.setState(p.states[file]);
  if (line) {
    const l = editor.state.doc.line(Math.min(line, editor.state.doc.lines));
    // The compiler counts characters, the editor UTF-16 units.
    const before = Array.from(l.text).slice(0, column - 1).join("");
    const anchor = l.from + before.length;
    editor.dispatch({
      selection: { anchor },
      effects: EditorView.scrollIntoView(anchor, { y: "center" }),
    });
  } else editor.scrollDOM.scrollTop = 0;
  heading();
  showError();
  editor.focus();
  const at = keyOf(p) + (file === p.file ? "" : "," + file);
  window.history.replaceState(null, "", "#" + encodeURI(at));
}
const leaveFile = () => {
  if (current?.states[current.active]) current.states[current.active] = editor.state;
};
function goTo(file, line, column) {
  leaveFile();
  openFile(file, line, column);
}
function edit(p) {
  leaveFile();
  if (shown !== p) p.failure = null;
  current = shown = p;
  note();
  openFile(p.active);
  build();
}

// ---- Build ----
// One build at a time, always of the newest text.
let revision = 0,
  building = false;
async function build() {
  revision++;
  if (building) return;
  building = true;
  let done;
  while (done !== revision) {
    done = revision;
    const p = shown,
      sources = { ...p.sources };
    try {
      const bytes = await request("preview", { project: idOf(p), sources });
      p.good = sources;
      p.failure = null;
      if (p === shown) draw(p, bytes);
    } catch (e) {
      p.failure = { ...located(e.message), since: p.failure?.since ?? Date.now() };
      if (p === shown) showError();
    }
  }
  building = false;
}
function located(text) {
  const m = text.match(/^(.+?\.slopifc):(\d+):(\d+) ([^]*)$/);
  if (!m) return { message: text };
  const [, file, line, column, message] = m;
  return { message, file: file.replaceAll("\\", "/"), line: +line, column: +column };
}
let errorTimer;
// Wait for a pause, so that a half-typed number is not an error.
function showError() {
  clearTimeout(errorTimer);
  const p = shown;
  if (p.failure) {
    const wait = Math.max(p.typedAt ?? 0, p.failure.since) + 500 - Date.now();
    if (wait > 0) return (errorTimer = setTimeout(showError, wait));
    drawFailure(p);
  }
  if (p === current)
    editor.dispatch({ effects: setError.of(p.failure ? errorHere(p) : null) });
}
function errorHere({ failure, active, sources, good, edited }) {
  const { message, file, line, column } = failure;
  const { doc } = editor.state;
  const start = (n) => doc.line(Math.min(n, doc.lines)).from;
  // The compiler reports 1:1 when it does not know the place.
  const known = file in sources && (line > 1 || column > 1);
  const from = edited?.file ?? (known ? file : active);
  const above = from !== active;
  const at = above ? 0 : Math.min(edited?.at ?? (known ? start(line) : 0), doc.length);
  let target;
  if (known && (above || file !== active || start(line) !== doc.lineAt(at).from))
    target = [file, line, column];
  else if (above) target = [from, sources[from].slice(0, edited?.at ?? 0).split("\n").length];
  return {
    at,
    above,
    message,
    place: target && `${short(target[0])}, line ${target[1]}`,
    go: () => goTo(...target),
    shown: good && numberBefore(good[from], sources[from]),
    back: good && goBack,
  };
}
function goBack() {
  const { good, sources, states, active } = current;
  for (const file of Object.keys(good)) {
    if (good[file] === sources[file]) continue;
    const changes = change(sources[file], good[file]);
    if (file === active) editor.dispatch({ changes });
    else {
      states[file] = (states[file] ?? stateOf(sources[file])).update({ changes }).state;
      sources[file] = good[file];
    }
  }
  keepDraft(current);
  heading();
  build();
}

// ---- Save ----
function note(...content) {
  const at = $("#note");
  at.replaceChildren(...content);
  at.hidden = !content.length;
}
const link = (textContent, onclick) => element("button", { textContent, onclick });
function heading() {
  const p = current;
  $("#save").textContent =
    p.from === "new" ? "Save" : !isDirty(p) ? "" : p.from === "folder" ? "Save" : "Save copy";
}
async function save() {
  const p = current;
  note();
  if (p.from !== "folder") return folder ? askName(p) : note(
    "Start the playground with your folder to save in it.",
    element("div", { textContent: "npm start --prefix editors/web -- C:/work/models" }),
  );
  const files = {};
  for (const [file, text] of Object.entries(p.sources))
    if (text !== p.was[file]) files[file] = { text, was: p.was[file] };
  if (!Object.keys(files).length) return;
  try {
    await request("save", { project: idOf(p), files });
    for (const file of Object.keys(files)) p.was[file] = files[file].text;
    keepDraft(p);
    heading();
  } catch (e) {
    if (!("disk" in e)) return note(e.message);
    const mine = link("Overwrite it", () => {
      p.was[e.file] = e.disk;
      keepDraft(p);
      save();
    });
    const theirs = link("Use the one on disk", () => {
      if (p !== current) return note();
      note();
      p.was[e.file] = e.disk;
      goTo(e.file);
      editor.dispatch({ changes: change(p.sources[e.file], e.disk) });
    });
    note(e.message, element("div", {}, mine, ...(e.disk === null ? [] : [" ", theirs])));
  }
}
function askName(p) {
  const files = Object.keys(p.sources);
  const parts = p.entry.replace(/\.slopifc$/, "").split("/");
  const name = p.from === "new" ? "untitled" : files.length > 1 ? (parts.at(-2) ?? parts[0]) : parts.at(-1);
  const input = element("input", { value: name, spellcheck: false, ariaLabel: "Name" });
  const problem = element("div");
  const form = element("form", {}, "Save in " + folder + " as ", input, link("Save"), problem);
  form.onsubmit = async (e) => {
    e.preventDefault();
    const sources = { ...p.sources };
    try {
      const { entry } = await request("save", { project: idOf(p), name: input.value.trim(), files: sources });
      adopt(p, entry, sources);
      note();
    } catch (e) {
      problem.textContent = e.message;
      input.select();
    }
  };
  form.onkeydown = (e) => {
    if (e.key !== "Escape") return;
    note();
    editor.focus();
  };
  note(form);
  input.select();
}
// The copy takes over the text and its undo history. The example is as it was.
function adopt(p, entry, saved) {
  projects.delete(keyOf(p));
  localStorage.removeItem(draftKey(p));
  leaveFile();
  p.from = "folder";
  p.entry = entry;
  p.was = saved;
  const file = entry.split("/").at(-1),
    old = p.file;
  if (file !== old) {
    for (const part of [p.was, p.sources, p.states, p.good ?? {}]) {
      if (!(old in part)) continue;
      part[file] = part[old];
      delete part[old];
    }
    if (p.active === old) p.active = file;
    if (p.edited?.file === old) p.edited.file = file;
    p.file = file;
  }
  projects.set(keyOf(p), p);
  keepDraft(p);
  openFile(p.active);
  build();
  listProjects();
}
addEventListener("keydown", (e) => {
  if (!(e.ctrlKey || e.metaKey) || e.key.toLowerCase() !== "s") return;
  e.preventDefault();
  if (current) save();
});
$("#save").onclick = save;

$("#export").onclick = async () => {
  const p = shown;
  try {
    const bytes = await request("export", { project: idOf(p), sources: p.sources });
    const href = URL.createObjectURL(new Blob([bytes]));
    element("a", { href, download: short(p.entry) + ".ifc" }).click();
    setTimeout(() => URL.revokeObjectURL(href), 30000);
  } catch (e) {
    note(located(e.message).message);
  }
};
// ---- View ----
const frame = $("#view");
const post = (type, values = {}) =>
  frame.contentWindow.postMessage({ type, revision, ...values }, location.origin);
function draw(p, data) {
  p.products = JSON.parse(
    new TextDecoder().decode(new Uint8Array(data, 4, new DataView(data).getUint32(0, true))),
  ).products;
  post("scene", { data });
  showError();
}
function drawFailure(p) {
  post("error", { message: p.failure.message });
}
addEventListener("message", ({ origin, source, data: m }) => {
  if (origin !== location.origin || source !== frame.contentWindow) return;
  if (m.type === "ready") start().catch((e) => note(e.message));
  if (m.type === "source") {
    const at = current.products.find((p) => p.guid === m.guid)?.source;
    if (at) goTo(at.path, at.line, at.column);
  }
});

// ---- Choose ----
const picker = $("#project"),
  fileMenu = $("#file");
async function listProjects() {
  const found = await request("list");
  folder = found.folder;
  const group = (label, from, rows) =>
    element("optgroup", { label }, ...rows.map((r) => new Option(r.title, from + "/" + r.entry)));
  picker.replaceChildren(
    new Option("New", "new/untitled.slopifc"),
    ...(folder ? [group(folder, "folder", found.projects)] : []),
    group("Examples", "examples", found.examples),
  );
  if (current) picker.value = keyOf(current);
  return found;
}
const parse = (key) => {
  const [, from, entry] = key.match(/^([^/]+)\/(.*)$/);
  return { from, entry };
};
async function choose(key, file) {
  const p = await load(parse(key));
  if (file in p.sources) p.active = file;
  picker.value = key;
  fileMenu.replaceChildren(...Object.keys(p.sources).map((f) => new Option(short(f), f)));
  fileMenu.value = p.active;
  edit(p);
}
picker.onchange = () => choose(picker.value);
fileMenu.onchange = () => goTo(fileMenu.value);
async function start() {
  const { examples } = await listProjects();
  const [key, file] = decodeURI(location.hash.slice(1)).split(",");
  const first = "examples/" + examples[0].entry;
  await choose(key || first, file).catch(() => choose(first));
}
frame.src = "/view.html";
