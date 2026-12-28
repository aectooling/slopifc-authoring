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
  redo,
  undo,
} from "@codemirror/commands";
import {
  autocompletion,
  closeBrackets,
  closeBracketsKeymap,
  completionKeymap,
} from "@codemirror/autocomplete";
import { dropDraft, keepDraft, merge } from "./drafts.js";
import {
  change,
  errorBlock,
  errorBox,
  located,
  numberBefore,
  setError,
} from "./errors.js";
import { importAt, useCopy } from "./library.js";
import { numbers } from "./numbers.js";
import { sliders } from "./sliders.js";
import { mount } from "../vscode/src/Model";
import { decode, madeAt, placeOf } from "../vscode/src/scene";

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
    body: JSON.stringify({ folder, ...body }),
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
// from: "examples", "folder" or "new". was, stamps, sources: see drafts.js.
// good: the text of the last model that built. states: one editor state per
// file, so each keeps its own undo history.
const projects = new Map();
let folder, // the user's folder, null without one
  library = {}, // the text of each "std:" library
  current, // the project in the editor
  shown, // the project to view
  drawn, // the project whose model is in the view
  editor;
const idOf = ({ from, entry }) => ({ from, entry });
const keyOf = ({ from, entry }) => from + "/" + entry;
const textOf = (p, file) => p.sources[file] ?? library[file];
const isDirty = (p) =>
  Object.keys(p.sources).some((f) => p.sources[f] !== p.was[f]);

const draftKey = (p) =>
  "slopifc " + (p.from === "folder" ? folder + "/" + p.entry : keyOf(p));
function keep(p) {
  try {
    keepDraft(localStorage, draftKey(p), p);
  } catch {
    note("The browser has no room left for unsaved text. Save your work.");
  }
}
async function load(id) {
  const key = keyOf(id);
  let p = projects.get(key);
  const draft = p ? null : localStorage.getItem(draftKey(id));
  const drafts = JSON.parse(draft ?? "{}");
  const found = await request("open", {
    project: idOf(id),
    also: Object.keys(p?.sources ?? drafts),
  });
  const { entry, start = entry, title } = found;
  p ??= {
    ...idOf(id),
    draft,
    active: start,
    was: {},
    stamps: {},
    sources: {},
    states: {},
  };
  merge(p, drafts, found);
  // Undo leads from the draft back to the text it started from.
  for (const [file, { text, was }] of Object.entries(drafts)) {
    const start = was ?? text;
    p.states[file] = stateOf(start).update({
      changes: change(start, text),
    }).state;
  }
  p.file = entry;
  p.title = title;
  projects.set(key, p);
  return p;
}

// ---- Editor ----
const language = StreamLanguage.define({
  token(s) {
    if (s.eatSpace()) return null;
    if (s.match(/#.*/)) return "comment";
    if (s.match(/"(?:[^"\\]|\\.)*"?/)) return "string";
    if (
      s.match(
        /(?:import|as|if|then|else|do|end|and|or|not|true|false|in(?=\s+-?\d))\b/,
      )
    )
      return "keyword";
    if (s.match(/\w+/)) return null;
    if (s.match(/->|\|>/)) return "operator";
    s.next();
    return null;
  },
});
const colors = HighlightStyle.define([
  { tag: tags.comment, color: "var(--soft)" },
  { tag: [tags.keyword, tags.string], color: "var(--mid)" },
  { tag: tags.operator, whiteSpace: "nowrap" }, // no line break inside ->
]);
async function ask(method, state, pos) {
  if (current.active in library) return null;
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
    if (!word || /^\d/.test(view.state.sliceDoc(word.from, word.to)))
      return null;
    const answer = await ask("hover", view.state, pos);
    const value = answer?.contents?.value ?? answer?.contents;
    if (typeof value !== "string") return null;
    const textContent = value
      .replaceAll(/^`{3}\w*\n?/gm, "")
      .replaceAll("`", "");
    return {
      pos: word.from,
      end: word.to,
      above: true,
      create: () => ({
        dom: element("div", { className: "doc", textContent }),
      }),
    };
  },
  { hoverTime: 450 },
);
const reading = [
  history(),
  highlightActiveLine(),
  language,
  syntaxHighlighting(colors),
  bracketMatching(),
  EditorView.lineWrapping,
  hover,
  errorBlock,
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
  EditorView.domEventHandlers({
    mousedown(e, view) {
      const file = (e.ctrlKey || e.metaKey) && importUnder(e, view);
      if (!file) return false;
      e.preventDefault();
      goTo(file);
      return true;
    },
  }),
  EditorView.updateListener.of((update) => {
    if (update.docChanged) edited(update);
    else if (update.selectionSet) highlight();
    if (update.docChanged || update.selectionSet) askSignature();
  }),
];
const writing = [
  closeBrackets(),
  numbers,
  autocompletion({ override: [complete], activateOnTypingDelay: 300 }),
];
const stateOf = (doc) =>
  EditorState.create({ doc, extensions: [writing, reading] });
const fixedStateOf = (doc) =>
  EditorState.create({
    doc,
    extensions: [reading, EditorState.readOnly.of(true)],
  });
// The file that the import under the mouse leads to, if it can be shown.
function importUnder(e, view) {
  const pos = view.posAtCoords({ x: e.clientX, y: e.clientY });
  if (pos === null) return;
  const file = importAt(view.state.doc.lineAt(pos).text, current.active);
  if (file && textOf(current, file) !== undefined) return file;
}

function edited(update) {
  const p = current;
  update.changes.iterChanges((a, b, from, to) => {
    p.edited = { file: p.active, at: to };
  });
  if (!update.transactions.some((tr) => tr.isUserEvent("drag")))
    p.typedAt = Date.now();
  p.sources[p.active] = update.state.doc.toString();
  keep(p);
  heading();
  look();
  build();
}
function openFile(file, line, column = 1) {
  const p = current;
  p.active = file;
  if (line) coding = true;
  p.states[file] ??=
    file in library ? fixedStateOf(library[file]) : stateOf(p.sources[file]);
  if (!editor) editor = new EditorView({ parent: $("#editor") });
  editor.setState(p.states[file]);
  if (line) {
    const l = editor.state.doc.line(Math.min(line, editor.state.doc.lines));
    // The compiler counts characters, the editor UTF-16 units.
    const before = Array.from(l.text)
      .slice(0, column - 1)
      .join("");
    const anchor = l.from + before.length;
    editor.dispatch({
      selection: { anchor },
      effects: EditorView.scrollIntoView(anchor, { y: "center" }),
    });
  } else editor.scrollDOM.scrollTop = 0;
  heading();
  look();
  showError();
  highlight();
  askSignature();
  editor.focus();
  const at = keyOf(p) + (file === p.file ? "" : "," + file);
  window.history.replaceState(null, "", "#" + encodeURI(at));
}

// ---- Sliders or code ----
const panel = sliders($("#sliders"), () => editor);
let coding = localStorage.getItem("slopifc view") === "code",
  sliding = false; // the sliders are in view
function look() {
  const some = !(current.active in library) && panel.update(current.active) > 0;
  $("#views").hidden = !some;
  sliding = some && !coding;
  $("#sliders").hidden = !sliding;
  $("#editor").hidden = sliding;
  $("#sliding").setAttribute("aria-pressed", sliding);
  $("#coding").setAttribute("aria-pressed", !sliding);
  foot();
}
function choose(code) {
  coding = code;
  localStorage.setItem("slopifc view", code ? "code" : "sliders");
  look();
  showError();
  highlight();
  if (!code) return;
  // At the number that was changed last.
  const { head } = editor.state.selection.main;
  editor.dispatch({
    effects: EditorView.scrollIntoView(head, { y: "center" }),
  });
  editor.focus();
}
$("#sliding").onclick = () => choose(false);
$("#coding").onclick = () => choose(true);
addEventListener("keydown", (e) => {
  if (!sliding || menu || !(e.ctrlKey || e.metaKey) || e.target.closest("form"))
    return;
  const key = e.key.toLowerCase();
  if (key !== "z" && key !== "y") return;
  e.preventDefault();
  (key === "y" || e.shiftKey ? redo : undo)(editor);
});
$("#sliders").addEventListener("pointerover", (e) => {
  hinted = e.target.closest(".row");
  foot();
});
$("#sliders").addEventListener("pointerleave", () => {
  hinted = null;
  foot();
});

const leaveFile = () => {
  if (current?.states[current.active])
    current.states[current.active] = editor.state;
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
      if (p === shown && p !== drawn) clearView();
      p.failure = {
        ...located(e.message),
        since: p.failure?.since ?? Date.now(),
      };
      if (p === shown) showError();
    }
  }
  building = false;
}
let errorTimer;
// Wait for a pause, so that a half-typed number is not an error.
function showError() {
  clearTimeout(errorTimer);
  const p = shown;
  if (p.failure) {
    const wait = Math.max(p.typedAt ?? 0, p.failure.since) + 500 - Date.now();
    if (wait > 0) return (errorTimer = setTimeout(showError, wait));
    if (p === drawn) show({ stale: true });
    if (menu) about(p.failure.message);
  }
  if (p !== current) return;
  const error = p.failure ? errorHere(p) : null;
  editor.dispatch({ effects: setError.of(error) });
  panel.error(error && errorBox(error), error?.at);
}
function errorHere({ failure, active, sources, good, edited }) {
  const { message, place, library: behind } = failure;
  const { doc } = editor.state;
  const known = (at) => at && textOf(current, at.file) !== undefined && at;
  const edit = edited && {
    file: edited.file,
    line: sources[edited.file].slice(0, edited.at).split("\n").length,
  };
  // Under the edit, or else at the first of these places that is in view.
  let places = [known(place) || edit, known(behind)].filter(Boolean);
  let at = 0,
    above = false;
  const here = places.find((p) => p.file === active);
  if (edited?.file === active) {
    at = Math.min(edited.at, doc.length);
    places = places.filter((p) => p.file !== active || p.line !== edit.line);
  } else if (here) {
    at = doc.line(Math.min(here.line, doc.lines)).from;
    places = places.filter((p) => p !== here);
    if (!places.length && edit) places = [edit];
  } else above = true;
  return {
    at,
    above,
    message,
    places: places.map(({ file, line, column }) => ({
      text: `${short(file)}, line ${line}`,
      go: () => goTo(file, line, column),
    })),
    seen: drawn === current,
    shown:
      good && edited && numberBefore(good[edited.file], sources[edited.file]),
    back: good && goBack,
  };
}
function goBack() {
  const { good, sources, active } = current;
  for (const file of Object.keys(good)) {
    if (good[file] === sources[file]) continue;
    if (file === active)
      editor.dispatch({ changes: change(sources[file], good[file]) });
    else rewrite(current, file, good[file]);
  }
  keep(current);
  heading();
  build();
}
// Change a file that is not the one in the editor. It can still be undone.
function rewrite({ sources, states }, file, text) {
  const changes = change(sources[file], text);
  states[file] = (states[file] ?? stateOf(sources[file])).update({
    changes,
  }).state;
  sources[file] = text;
}

// ---- Save ----
function note(...content) {
  const at = $("#note");
  at.replaceChildren(...content);
  at.hidden = !content.length;
}
const link = (textContent, onclick) =>
  element("button", { textContent, onclick });
function heading() {
  const p = current;
  const several = Object.keys(p.sources).length + librariesOf(p).length > 1;
  $("#project").textContent = p.title;
  $("#file").textContent = short(p.active);
  $("#file").hidden = $("#slash").hidden = !several;
  $("#save").textContent =
    p.active in library
      ? "Save copy"
      : p.from === "new"
        ? "Save"
        : !isDirty(p)
          ? ""
          : p.from === "folder"
            ? "Save"
            : "Save copy";
}
const librariesOf = (p) =>
  Object.keys(library).filter((name) =>
    Object.values(p.sources).some((text) => text.includes(`"${name}"`)),
  );
// The project's own copy of the library in the editor, which it uses from now.
function copyLibrary() {
  const p = current,
    name = p.active,
    base = name.replace("std:", "");
  let file = base + ".slopifc";
  for (let n = 2; file in p.sources; n++) file = `${base}-${n}.slopifc`;
  for (const [importer, text] of Object.entries(p.sources)) {
    const next = useCopy(text, importer, name, file);
    if (next !== text) rewrite(p, importer, next);
  }
  p.sources[file] = library[name];
  p.was[file] = p.stamps[file] = null;
  keep(p);
  goTo(file);
  build();
  save(p);
}
let saving = Promise.resolve();
const save = (p = current) => (saving = saving.then(() => saveNow(p)));
async function saveNow(p) {
  note();
  if (p.from !== "folder")
    return folder
      ? askName(p)
      : note(
          "Start the playground with your folder to save in it.",
          element("div", {
            textContent: "npm start --prefix editors/web -- C:/work/models",
          }),
        );
  const files = {};
  for (const [file, text] of Object.entries(p.sources))
    if (text !== p.was[file]) files[file] = { text, stamp: p.stamps[file] };
  if (!Object.keys(files).length) return;
  try {
    const { stamps } = await request("save", { project: idOf(p), files });
    for (const file of Object.keys(files)) p.was[file] = files[file].text;
    Object.assign(p.stamps, stamps);
    keep(p);
    heading();
  } catch (e) {
    if (!("disk" in e)) return note(e.message);
    const mine = link("Overwrite it", () => {
      p.was[e.file] = e.disk;
      p.stamps[e.file] = e.stamp;
      keep(p);
      save(p);
    });
    const theirs = link("Use the one on disk", () => {
      if (p !== current) return note();
      note();
      p.was[e.file] = e.disk;
      p.stamps[e.file] = e.stamp;
      keep(p);
      goTo(e.file);
      editor.dispatch({ changes: change(p.sources[e.file], e.disk) });
    });
    note(
      e.message,
      element("div", {}, mine, ...(e.disk === null ? [] : [" ", theirs])),
    );
  }
}
function askName(p) {
  const files = Object.keys(p.sources);
  const parts = p.entry.replace(/\.slopifc$/, "").split("/");
  const name =
    p.from === "new"
      ? "untitled"
      : files.length > 1
        ? (parts.at(-2) ?? parts[0])
        : parts.at(-1);
  const input = element("input", {
    value: name,
    spellcheck: false,
    ariaLabel: "Name",
  });
  const problem = element("div");
  const form = element(
    "form",
    {},
    "Save in " + folder + " as ",
    input,
    link("Save"),
    problem,
  );
  form.onsubmit = async (e) => {
    e.preventDefault();
    const sources = { ...p.sources };
    try {
      const copy = await request("save", {
        project: idOf(p),
        name: input.value.trim(),
        files: sources,
      });
      adopt(p, copy, sources);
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
function adopt(p, { entry, title, stamps }, saved) {
  projects.delete(keyOf(p));
  dropDraft(localStorage, draftKey(p), p);
  leaveFile();
  if (p.from === "new") p.title = title;
  p.from = "folder";
  p.entry = entry;
  p.was = saved;
  p.stamps = stamps;
  const file = entry.split("/").at(-1),
    old = p.file;
  if (file !== old) {
    for (const part of [p.was, p.stamps, p.sources, p.states, p.good ?? {}]) {
      if (!(old in part)) continue;
      part[file] = part[old];
      delete part[old];
    }
    if (p.active === old) p.active = file;
    if (p.edited?.file === old) p.edited.file = file;
    p.file = file;
  }
  projects.set(keyOf(p), p);
  keep(p);
  openFile(p.active);
  build();
}
addEventListener("keydown", (e) => {
  if (!(e.ctrlKey || e.metaKey) || e.key.toLowerCase() !== "s") return;
  e.preventDefault();
  if (current && !menu) save();
});
$("#save").onclick = () => (current.active in library ? copyLibrary() : save());

$("#export").onclick = async () => {
  const p = shown;
  try {
    const bytes = await request("export", {
      project: idOf(p),
      sources: p.sources,
    });
    const href = URL.createObjectURL(new Blob([bytes]));
    element("a", { href, download: short(p.entry) + ".ifc" }).click();
    setTimeout(() => URL.revokeObjectURL(href), 30000);
  } catch (e) {
    note(located(e.message).message);
  }
};
// ---- View ----
const show = mount($("#model"), {
  model: "",
  stale: false,
  selected: [],
  pick(product) {
    show({ selected: product ? [product.guid] : [] });
    if (product && !sliding) goToProduct(product, placeOf(product));
  },
  library: (product) => goToProduct(product, product.source),
});
function goToProduct({ guid }, place) {
  if (menu || !place || !isBuilt(current, place.path)) return;
  goTo(place.path, place.line, place.column);
  highlight(guid);
}
// Places from the compiler hold only for the text it has seen.
const isBuilt = (p, file) =>
  p === shown &&
  !!p.good &&
  (file in library || (file in p.sources && p.good[file] === p.sources[file]));
// Show what the line at the cursor makes. While an edit is being built, what is
// highlighted stays.
function highlight(first) {
  const p = current;
  if (!p || menu || sliding || !isBuilt(p, p.active)) return;
  const { head } = editor.state.selection.main;
  const line = editor.state.doc.lineAt(head);
  const column = Array.from(line.text.slice(0, head - line.from)).length + 1;
  const at = { path: p.active, line: line.number, column };
  show({ selected: madeAt(p.products, at, first) });
}

// The footer names the parameters of the call at the cursor.
let signature = [],
  signatureTimer,
  over = "", // "number" or "import" under the mouse
  hinted; // the row under the mouse
function askSignature() {
  clearTimeout(signatureTimer);
  signatureTimer = setTimeout(async () => {
    const { state } = editor;
    const help = await ask("signatureHelp", state, state.selection.main.head);
    if (
      !editor.state.doc.eq(state.doc) ||
      !editor.state.selection.eq(state.selection)
    )
      return;
    const found = help?.signatures?.[help.activeSignature ?? 0];
    signature = found
      ? withActive(found, help.activeParameter ?? found.activeParameter)
      : [];
    foot();
  }, 120);
}
function withActive({ label, parameters = [] }, active) {
  let from = label.indexOf("(") + 1;
  for (const [i, { label: name }] of parameters.entries()) {
    const at = label.indexOf(name, from);
    if (at < 0) break;
    from = at + name.length;
    if (i === active)
      return [
        label.slice(0, at),
        element("b", { textContent: name }),
        label.slice(from),
      ];
  }
  return [label];
}
function foot() {
  const content = menu
    ? [menu.hint]
    : sliding
      ? [panel.hint(hinted)]
      : over === "number" || document.body.classList.contains("dragging")
        ? ["drag to change  ·  Shift ×10  ·  double-click to type"]
        : over === "import"
          ? ["Ctrl+click to open"]
          : current?.active in library
            ? ["read-only  ·  Save copy to change it"]
            : signature;
  $("#foot").replaceChildren(...content);
}
$("#editor").addEventListener("pointerover", (e) => {
  over = e.target.closest(".num")
    ? "number"
    : editor && importUnder(e, editor)
      ? "import"
      : "";
  foot();
});
$("#editor").addEventListener("pointerleave", () => {
  over = "";
  foot();
});
function draw(p, bytes) {
  const scene = decode(bytes);
  p.products = scene.products;
  drawn = p;
  show({ scene, model: keyOf(p), stale: false });
  if (p !== current || menu) show({ selected: [] });
  highlight();
  showError();
}
// Another project's model must not stand in for one that does not build.
function clearView() {
  drawn = undefined;
  show({ scene: undefined, stale: false, selected: [] });
}

// ---- Open ----
// One list for projects and for the files of a project. `look` runs on the row
// the keyboard or the mouse is at, `pick` on the one that is opened.
let menu;
function openMenu({ title, groups, at, look, pick, close }) {
  const rows = [];
  const list = $("#list");
  list.replaceChildren(
    ...groups.flatMap(({ label, items }) => [
      ...(label ? [element("h2", { textContent: label })] : []),
      ...items.map((item) => {
        const row = element(
          "button",
          { role: "option", tabIndex: -1 },
          element("span", { textContent: item.title }),
        );
        if (item.path) row.append(element("small", { textContent: item.path }));
        const index = rows.push({ ...item, row }) - 1;
        row.onclick = () => pick(item);
        // Scrolling under a still mouse is not a choice.
        row.onpointermove = (e) => (e.movementX || e.movementY) && go(index);
        return row;
      }),
    ]),
  );
  function go(index) {
    if (index === menu.index || !rows[index]) return;
    rows[menu.index]?.row.setAttribute("aria-selected", "false");
    menu.index = index;
    const { row, ...item } = rows[index];
    row.setAttribute("aria-selected", "true");
    row.scrollIntoView({ block: "nearest" });
    look?.(item);
  }
  const hint = (look ? "↑ ↓ look" : "↑ ↓ move") + "  ·  Enter open";
  menu = { hint, close, go, open: () => pick(rows[menu.index]) };
  note();
  $("#title").textContent = title;
  foot();
  document.body.classList.add("choosing");
  list.focus();
  go(
    Math.max(
      0,
      rows.findIndex((r) => r.key === at),
    ),
  );
}
function closeMenu() {
  menu = null;
  foot();
  document.body.classList.remove("choosing");
  about("");
}
addEventListener("keydown", (e) => {
  if (!menu) return;
  const move = { ArrowUp: -1, ArrowDown: 1, Home: -Infinity, End: Infinity }[
    e.key
  ];
  if (move)
    menu.go(
      Math.min(
        Math.max(0, menu.index + move),
        $("#list").querySelectorAll("button").length - 1,
      ),
    );
  else if (e.key === "Enter") menu.open();
  else if (e.key === "Escape") menu.close();
  else return;
  e.preventDefault();
});
const about = (text) => ($("#about").textContent = text);

async function openProjects(found) {
  found ??= await request("list");
  const items = (from, list) =>
    list.map(({ entry, title, about }) => {
      const p = { from, entry };
      const path = entry.replace(/\.slopifc$/, "");
      const unsaved = localStorage.getItem(draftKey(p)) ? "unsaved · " : "";
      // The examples are grouped by folder. That first folder says little here.
      const shown = from === "examples" ? path.replace(/^[^/]+\//, "") : path;
      return { ...p, key: keyOf(p), title, about, path: unsaved + shown };
    });
  // The fullest example comes first.
  const examples = found.examples.sort((a, b) => b.files - a.files);
  const blank = { from: "new", entry: "untitled.slopifc" };
  const unsaved = localStorage.getItem(draftKey(blank)) ? "unsaved" : "";
  const first = { key: keyOf(blank), title: "New", about: "", path: unsaved };
  const groups = [
    { items: [{ ...blank, ...first }] },
    ...(folder
      ? [{ label: folder, items: items("folder", found.projects) }]
      : []),
    { label: "Examples", items: items("examples", examples) },
  ];
  let latest;
  openMenu({
    title: "Open",
    groups,
    at: current ? keyOf(current) : groups.at(-1).items[0]?.key,
    async look(item) {
      latest = item;
      const p = await load(item).catch((e) => about(e.message));
      if (!p || latest !== item || !menu) return;
      about(item.about);
      shown = p;
      build();
    },
    async pick(item) {
      latest = null;
      try {
        const p = await load(item);
        closeMenu();
        edit(p);
      } catch (e) {
        about(e.message);
      }
    },
    close() {
      if (!current) return menu.open();
      latest = null;
      closeMenu();
      edit(current);
    },
  });
}
function openFiles() {
  const close = () => {
    closeMenu();
    editor.focus();
  };
  const libraries = librariesOf(current).map((key) => ({ key, title: key }));
  openMenu({
    title: current.title,
    groups: [
      {
        items: Object.keys(current.sources).map((key) => ({
          key,
          title: short(key),
          path:
            current.stamps[key] === null
              ? "not on disk"
              : key.includes("/")
                ? key.replace(/\/[^/]*$/, "")
                : "",
        })),
      },
      ...(libraries.length ? [{ label: "Libraries", items: libraries }] : []),
    ],
    at: current.active,
    pick({ key }) {
      closeMenu();
      goTo(key);
    },
    close,
  });
}
$("#project").onclick = () => openProjects().catch((e) => note(e.message));
$("#file").onclick = openFiles;
$("#close").onclick = () => menu.close();

async function start() {
  const [key, file] = decodeURI(location.hash.slice(1)).split(",");
  const [, from, entry] = key.match(/^(\w+)\/(.+)$/) ?? [];
  const found = await request("list");
  ({ folder, library } = found);
  const p = from && (await load({ from, entry }).catch(() => null));
  if (!p) return openProjects(found);
  if (textOf(p, file) !== undefined) p.active = file;
  edit(p);
}
start().catch((e) => note(e.message));
