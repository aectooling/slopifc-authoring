import {
  EditorView,
  highlightActiveLine,
  highlightActiveLineGutter,
  hoverTooltip,
  keymap,
  lineNumbers,
} from "@codemirror/view";
import { EditorState, Transaction } from "@codemirror/state";
import { bracketMatching } from "@codemirror/language";
import {
  defaultKeymap,
  history,
  historyKeymap,
  indentWithTab,
  isolateHistory,
  redo,
  undo,
} from "@codemirror/commands";
import {
  autocompletion,
  closeBrackets,
  closeBracketsKeymap,
  completionKeymap,
} from "@codemirror/autocomplete";
import { compiling } from "./compile.js";
import { fileFor, starterWithIdentity } from "./delivery.js";
import { alternatives } from "./alternatives.js";
import { studyPanel } from "./study-panel.js";
import "./study.css";
import { constraints } from "./constraints.js";
import {
  draftRecovery,
  editedParameter,
  nearby,
  shortfall,
  keepClearance,
} from "./recovery.js";
import { element } from "./dom.js";
import {
  acceptDisk,
  dropDraft,
  isRecoveryCopy,
  keepDraft,
  merge,
  recordEdit,
  readDraft,
  recoverEntry,
} from "./drafts.js";
import { preflight, saveFiles } from "./folder.js";
import { handling } from "./handles.js";
import { followHistory, linkedEdit, linkedHistory } from "./linked-edits.js";
import { solvedCentres } from "./measured.js";
import {
  distanceRange,
  forFile,
  resultButton,
  showHints,
  solvedHints,
} from "./solved.js";
import { withImports } from "./imports.js";
import {
  change,
  errorBlock,
  errorBox,
  located,
  numberBefore,
  setError,
} from "./errors.js";
import {
  applied,
  changesOf,
  colours,
  findingMarks,
  languageServer,
  messagesAt,
  nameMarks,
  offsetOf,
  respaced,
  setFindings,
  setNames,
} from "./language.js";
import { useCopy } from "./library.js";
import { linkTo, navigation, placeIn, remember } from "./navigation.js";
import { dragged, numbers, point } from "./numbers.js";
import { setStep, steps } from "./snap.js";
import { fields } from "./fields.js";
import { wasm } from "./wasm.js";
import { letGo } from "../vscode/src/gesture.mts";
import { mount } from "../vscode/src/Model";
import { decode, header, madeAt, placeOf } from "../vscode/src/scene";

const $ = (selector) => document.querySelector(selector);
const short = (file) => file.replace(/^.*\/|\.slopifc$/g, "");

async function request(action, body = {}) {
  const response = await fetch("/" + action, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ folder, ...body }),
  }).catch(() => {
    throw Error("The playground has stopped. Start it again in the terminal.");
  });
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
  drawn, // the project whose model is in the view
  editor,
  text, // formats and colours text at once
  server, // answers questions, see language.js
  compile; // makes models, see compile.js
const idOf = ({ from, entry }) => ({ from, entry });
const keyOf = ({ from, entry }) => from + "/" + entry;
const textOf = (p, file) => p.sources[file] ?? library[file];
const isDirty = (p) =>
  Object.keys(p.sources).some((f) => p.sources[f] !== p.was[f]);

const draftKey = (p) =>
  "slopifc " + (p.from === "folder" ? folder + "/" + p.entry : keyOf(p));
function keep(p, expected = p.draft) {
  if (p === current) downloadStatus();
  try {
    keepDraft(localStorage, draftKey(p), p, sessionStorage, expected);
  } catch {
    note("The browser has no room left for unsaved text. Save your work.");
  }
  if (p === current) draftWarning(p);
}
// Independent of transient messages about builds and saves.
function draftWarning(p) {
  const box = $("#draft-warning");
  const key = draftKey(p);
  const other = localStorage.getItem(key);
  box.hidden = other === p.draft;
  if (box.hidden) return;
  const reload = other ? "Open other draft" : "Reload saved text";
  box.replaceChildren(
    other
      ? "Another tab has a different draft. "
      : "Another tab cleared the shared draft. ",
    ...(isDirty(p)
      ? [
          "Save or choose a draft before closing this tab. ",
          link("Keep this draft", () => {
            if (p !== current) return;
            if (
              other &&
              !confirm("Replace the other tab’s draft in this browser?")
            )
              return;
            keep(p, other);
          }),
          " ",
        ]
      : []),
    link(reload, () => {
      if (p !== current) return;
      if (
        isDirty(p) &&
        !confirm(reload + " and discard this tab’s edits to " + p.title + "?")
      )
        return;
      if (localStorage.getItem(key) !== other) return draftWarning(p);
      sessionStorage.removeItem(key);
      location.reload();
    }),
  );
}
addEventListener("storage", ({ storageArea, key }) => {
  if (storageArea !== localStorage) return;
  for (const p of projects.values()) {
    const name = draftKey(p);
    if (key !== null && key !== name) continue;
    if (p === current) draftWarning(p);
    // Two first edits can race, even when both tabs checked before writing.
    if (p.draft && localStorage.getItem(name) !== p.draft) {
      try {
        sessionStorage.setItem(name, p.draft);
      } catch {
        note("The browser has no room left for unsaved text. Save your work.");
      }
    }
  }
});
async function load(id) {
  const key = keyOf(id);
  let p = projects.get(key);
  const draft = p
    ? null
    : readDraft(localStorage, draftKey(id), sessionStorage);
  const drafts = JSON.parse(draft ?? "{}");
  const found = await request("open", {
    project: idOf(id),
    also: Object.keys(p?.sources ?? drafts),
    recover: p ? isDirty(p) : Object.keys(drafts).length > 0,
  });
  const { entry, start = entry, title, about } = found;
  if (id.from === "new") {
    found.files[entry] = starterWithIdentity(
      found.files[entry],
      p?.was[entry] ??
        drafts[entry]?.was ??
        sessionStorage.getItem("slopifc starter"),
    );
    sessionStorage.setItem("slopifc starter", found.files[entry]);
  }
  p ??= {
    ...idOf(id),
    id: projects.size + 1,
    findings: {},
    draft,
    active: start,
    was: {},
    stamps: {},
    sources: {},
    states: {},
  };
  if (p.from === "folder" && !recoverEntry(p, drafts, found))
    return { orphaned: drafts };
  p.file = entry;
  merge(p, drafts, found, stateOf);
  // The same edit may already have reached disk from another project.
  if (Object.keys(drafts).some((f) => p.sources[f] === p.was[f])) keep(p);
  p.missing = undefined;
  // The model that worked is no way back if it needs a file that is gone.
  const gone = (file) => !(file in p.sources);
  if (Object.keys(p.good ?? {}).some(gone)) p.good = null;
  if (p.edited && gone(p.edited.file)) p.edited = null;
  p.title = title;
  p.about = about;
  projects.set(key, p);
  return p;
}

// ---- Editor ----
const placeAt = (doc, pos) => {
  const line = doc.lineAt(pos);
  return { line: line.number - 1, character: pos - line.from };
};
// Nothing, if the text has changed since the question.
async function ask(method, { doc }, pos, more) {
  const p = current,
    file = p.active;
  const at = {
    id: p.id,
    sources: { ...p.sources, [file]: doc.toString() },
    file,
    position: placeAt(doc, pos),
  };
  const answer = await (method === "names"
    ? server.names(at)
    : server.ask(method, at, more));
  return p === current && file === p.active && editor.state.doc.eq(doc)
    ? answer
    : null;
}
async function complete(context) {
  const prefix = context.matchBefore(/\w*/);
  const before = context.state.sliceDoc(context.pos - 1, context.pos);
  if (!context.explicit && !prefix.text && before !== ".") return null;
  const items = await ask("completion", context.state, context.pos).catch(
    () => null,
  );
  if (!items || context.aborted) return null;
  // A unit replaces the whole number, as in 210G to 210GPa.
  const whole = items[0]?.textEdit?.range.start;
  return {
    from: whole ? offsetOf(context.state.doc.toString(), whole) : prefix.from,
    options: items.map((item) => ({
      label: item.label,
      detail: item.detail,
      info: item.documentation,
      apply: item.textEdit?.newText ?? item.insertText,
    })),
    validFor: whole ? undefined : /^\w*$/,
  };
}
const hover = hoverTooltip(
  async (view, pos) => {
    const word = view.state.wordAt(pos);
    const messages = messagesAt(view.state, pos);
    if (word && !/^\d/.test(view.state.sliceDoc(word.from, word.to))) {
      const answer = await ask("hover", view.state, pos).catch(() => null);
      // The path of a file starts with the folder that the server knows it by.
      const known = /^\/\w+\/(?=.+\.slopifc$)/m;
      if (answer) messages.push(answer.contents.value.replace(known, ""));
    }
    if (!messages.length) return null;
    const textContent = messages.join("\n\n");
    return {
      pos: word?.from ?? pos,
      end: word?.to ?? pos,
      above: true,
      create: () => ({
        dom: element("div", { className: "doc", textContent }),
      }),
    };
  },
  { hoverTime: 450 },
);
const reading = () => [
  EditorView.darkTheme.of(true),
  history(),
  lineNumbers(),
  highlightActiveLine(),
  highlightActiveLineGutter(),
  nameMarks, // before the colours, which it overrides
  colours(text),
  findingMarks,
  bracketMatching(),
  hover,
  errorBlock,
  keymap.of([
    { key: "F12", run: does(goToDefinition) },
    { key: "Shift-F12", run: does(showUses) },
    { key: "F2", run: does(rename) },
    { key: "Shift-Alt-f", run: does(() => format(current)) },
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
      if (e.button !== 0 || !(e.ctrlKey || e.metaKey)) return false;
      const pos = view.posAtCoords({ x: e.clientX, y: e.clientY });
      if (pos === null) return false;
      e.preventDefault();
      goToDefinition(pos);
      return true;
    },
  }),
  EditorView.updateListener.of((update) => {
    if (update.docChanged) edited(update);
    else if (update.selectionSet) {
      handles.cursor();
      handles.light();
      highlight();
    }
    if (update.docChanged || update.selectionSet) askSignature();
    if (update.docChanged) askNames();
  }),
];
const does = (command) => () => {
  command();
  return true;
};
const writing = [
  linkedHistory,
  closeBrackets(),
  numbers,
  solvedHints,
  autocompletion({ override: [complete], activateOnTypingDelay: 300 }),
];
const stateOf = (doc) =>
  EditorState.create({ doc, extensions: [writing, reading()] });
const fixedStateOf = (doc) =>
  EditorState.create({
    doc,
    extensions: [reading(), EditorState.readOnly.of(true)],
  });

function edited(update) {
  const p = current;
  if (!update.transactions.some((tr) => tr.isUserEvent("format")))
    update.changes.iterChanges((a, b, from, to) => {
      p.edited = { file: p.active, at: to };
    });
  const drag = (tr) => tr.isUserEvent("drag") || tr.annotation(dragged);
  if (!update.transactions.some(drag)) p.typedAt = Date.now();
  recordEdit(p, p.active, update);
  panel.solved([]);
  keep(p);
  heading();
  look();
  buildSoon();
  handles.edited();
}
function openFile(file, line, column = 1, distance, focus = true) {
  const p = current;
  p.active = file;
  if (line) coding = true;
  p.states[file] ??=
    file in library ? fixedStateOf(library[file]) : stateOf(p.sources[file]);
  const firstOpen = !editor;
  if (firstOpen)
    editor = new EditorView({
      parent: $("#editor"),
      dispatchTransactions(transactions, view) {
        const blocked = followHistory(current, transactions, note);
        if (blocked) return note(blocked);
        view.update(transactions);
      },
    });
  editor.setState(p.states[file]);
  if (line) {
    const l = editor.state.doc.line(Math.min(line, editor.state.doc.lines));
    // The compiler counts characters, the editor UTF-16 units.
    const before = Array.from(l.text)
      .slice(0, column - 1)
      .join("");
    const anchor = l.from + before.length;
    const range = distanceRange(editor.state.doc, distance);
    editor.dispatch({
      selection: range ? { anchor: range.from, head: range.to } : { anchor },
      effects: EditorView.scrollIntoView(range?.end ?? anchor, { y: "center" }),
    });
  } else editor.scrollDOM.scrollTo(0, 0);
  heading();
  look();
  showResults();
  showError();
  showFindings();
  highlight();
  askSignature();
  askNames(0);
  // Leave the keyboard in the model after a dimension edit, and avoid
  // selecting a number for replacement on initial page load.
  if (focus && !nav.keeps() && !(firstOpen && typing)) backTo();
  const at = linkTo(keyOf(p), file === p.file ? undefined : file);
  if (at !== location.hash)
    window.history[arriving ? "replaceState" : "pushState"](null, "", at);
  remember("slopifc last", at);
}

// ---- Numbers or code ----
const panel = fields(
  $("#fields"),
  () => editor,
  () => handles.light(),
);
let solution;
function showResults(preview, checked) {
  const p = current;
  if (!p || !editor || p.active in library) return;
  const fresh =
    solution?.project === p &&
    Object.keys(p.sources).every(
      (file) => p.sources[file] === solution.sources[file],
    );
  const rows = fresh
    ? forFile(editor.state.doc, p.active, solution.rows, preview, checked)
    : [];
  showHints(editor, rows, goTo);
  panel.solved(rows, (calc) =>
    resultButton(calc, () => {
      choose(true);
      showHints(editor, rows, goTo, calc);
      editor.dispatch({
        effects: EditorView.scrollIntoView(calc.at, { y: "center" }),
      });
    }),
  );
}
let coding = localStorage.getItem("slopifc view") === "code",
  typing = false; // the numbers are in view
function look() {
  const some =
    !(current.active in library) &&
    panel.update(keyOf(current) + "," + current.active) > 0;
  $("#views").hidden = !some;
  typing = some && !coding;
  $("#fields").hidden = !typing;
  $("#editor").hidden = typing;
  $("#numbers").setAttribute("aria-pressed", typing);
  $("#coding").setAttribute("aria-pressed", !typing);
  foot();
}
function choose(code) {
  coding = code;
  localStorage.setItem("slopifc view", code ? "code" : "numbers");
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
$("#numbers").onclick = () => choose(false);
$("#coding").onclick = () => choose(true);
// Undo from the cards and the model too, but not from a box of the page's own.
addEventListener("keydown", (e) => {
  const key = e.key.toLowerCase();
  if (!(e.ctrlKey || e.metaKey) || (key !== "z" && key !== "y")) return;
  const box = e.target.closest("input, select");
  if (!editor || menu || e.defaultPrevented) return;
  if (box && !box.closest("#fields")) return;
  e.preventDefault();
  (key === "y" || e.shiftKey ? redo : undo)(editor);
});

// The steps of a dragged number, for every model.
try {
  const kept = JSON.parse(localStorage.getItem("slopifc snap")) ?? {};
  for (const unit in steps) setStep(unit, kept[unit]);
} catch {}
for (const unit in steps) {
  const input = element("input", {
    ariaLabel: "Snap in " + unit,
    autocomplete: "off",
  });
  const fill = () => {
    input.value = steps[unit];
    input.style.width = input.value.length + 1 + "ch";
  };
  input.onfocus = () => input.select();
  input.onchange = () => {
    setStep(unit, input.value);
    localStorage.setItem("slopifc snap", JSON.stringify(steps));
    fill();
  };
  input.onkeydown = (e) => {
    if (e.key === "Enter") input.blur();
  };
  fill();
  $("#snap").append(element("label", {}, input, unit));
}

// The line between the text and the model can be dragged.
const splitAt = (x) => x && document.body.style.setProperty("--split", x);
splitAt(localStorage.getItem("slopifc split"));
$("#split").onpointerdown = (e) => {
  e.target.setPointerCapture(e.pointerId);
  e.preventDefault();
};
$("#split").onpointermove = (e) => {
  if (!e.target.hasPointerCapture(e.pointerId)) return;
  const { left, width } = $("#work").getBoundingClientRect();
  const x = ((e.clientX - left) / width) * 100 + "%";
  splitAt(x);
  localStorage.setItem("slopifc split", x);
};

// Puts the keyboard back in the text, or on the first card.
const backTo = () => (typing ? $("#p-0")?.focus() : editor?.focus());
const leaveFile = () => {
  // Not if it has changed on disk.
  if (!current?.states[current.active]) return;
  // What is typed on a card belongs to this file.
  const { activeElement: at } = document;
  if (at?.closest("#fields")) at.blur();
  current.states[current.active] = editor.state;
};
function swapTo(...place) {
  leaveFile();
  openFile(...place);
}
function goTo(...place) {
  letGo();
  swapTo(...place);
}
function edit(p) {
  if (current !== p) p.failure = null;
  downloadStatus();
  current = p;
  draftWarning(p);
  rules.update(p);
  refreshOptions(true);
  note();
  if (p.from === "folder" && p.was[p.file] === null)
    note(
      p.file + " is missing on disk. Opened the draft. Save to recreate it.",
    );
  $("#about").textContent = p.about ?? "";
  handles.pick();
  openFile(p.active);
  build();
}

// ---- Build ----
// One build at a time, always of the newest text.
let revision = 0,
  building = false,
  built = {}, // the text of the newest build
  buildTimer;
// The text now, with the files that it has come to import since the project was
// opened.
function sourcesOf(p) {
  return withImports(
    p,
    (project, also) =>
      request("open", { project, also, recover: p.was[p.file] === null }),
    () => {
      if (p !== current) return;
      heading();
      askNames(0);
    },
  );
}
async function build(checked) {
  clearTimeout(buildTimer);
  buildTimer = null;
  revision++;
  if (building) return;
  building = true;
  let done;
  while (done !== revision) {
    done = revision;
    const p = current;
    const sources = await sourcesOf(p);
    built = sources;
    try {
      // A checked dimension already has a complete preview. Reuse it only
      // if the editor still contains every file exactly as it was checked.
      const exact =
        checked?.project?.entry === p.file &&
        Object.keys(sources).length ===
          Object.keys(checked.project.sources).length &&
        Object.entries(sources).every(
          ([file, text]) => text === checked.project.sources[file],
        );
      const accepted = exact ? checked : undefined;
      const bytes = accepted
        ? accepted.bytes
        : await compile("redraw", { entry: p.file, sources });
      checked = undefined;
      p.good = sources;
      p.failure = null;
      if (p === current) draw(p, bytes, accepted);
    } catch (e) {
      if (p === current && p !== drawn) clearView();
      p.failure = {
        ...located(e.message),
        since: p.failure?.since ?? Date.now(),
        input: editedParameter(p.good, sources),
        sources,
      };
      if (p === current) {
        rules.update(p);
        studies.update();
        showError();
        refreshOptions();
      }
    }
  }
  building = false;
}
// While a number is dragged or typed, wait for a pause.
function buildSoon() {
  refreshOptions(true);
  clearTimeout(buildTimer);
  buildTimer = setTimeout(buildEdited, 200);
}
function buildEdited() {
  buildTimer = null;
  const { sources } = current;
  if (Object.keys(sources).some((f) => sources[f] !== built[f])) build();
  else refreshOptions();
}
// The mouse can move on before the number does.
addEventListener("pointermove", (e) => buildTimer && e.buttons && buildSoon());
// Letting go is the end of a drag, so there is nothing to wait for.
addEventListener("pointerup", () => buildTimer && buildEdited());
let errorTimer;
async function suggest(p, failure) {
  const { input, sources } = failure;
  if (failure.tried) return;
  failure.tried = true;
  const live = () =>
    p === current &&
    p.failure === failure &&
    Object.keys(p.sources).length === Object.keys(sources).length &&
    Object.keys(p.sources).every((f) => sources[f] === p.sources[f]);
  if (!p.good) {
    const project = idOf(p);
    const read = (also) =>
      request("open", { project, also, recover: p.was[p.file] === null });
    const recovery = await draftRecovery(p, read, (trial) =>
      compile("preview", trial),
    ).catch(() => null);
    if (!recovery || !live()) return;
    const { label, hint, edits, stamps } = recovery;
    const files = Object.keys(edits);
    failure.suggestion = {
      label,
      hint,
      async use() {
        // A save or another editor can change the baseline while the error
        // is on screen. Never mark an old preview as the current disk text.
        const disk =
          project.from === "new"
            ? { stamps: p.stamps }
            : await read(files).catch(() => null);
        if (!live() || keyOf(project) !== keyOf(p)) return;
        if (!disk || files.some((f) => disk.stamps[f] !== stamps[f])) {
          failure.suggestion = undefined;
          failure.tried = false;
          showError();
          return note("Could not verify the original files. Kept your edits.");
        }
        letGo();
        if (!(p.active in edits)) goTo(files[0]);
        if (!live()) return;
        for (const file of files) {
          // Undo may bring back a draft based on an older disk version.
          if (p.stamps[file] !== stamps[file]) p.conflicts.add(file);
          p.was[file] = edits[file];
          p.stamps[file] = stamps[file];
        }
        linkedEdit(p, editor, edits, stateOf);
        build();
      },
    };
    showError();
    return;
  }
  if (!input || "on" in input) return;
  const replace = (value) =>
    sources[input.file].slice(0, input.from) +
    value +
    sources[input.file].slice(input.to);
  const valid = async (value) => {
    try {
      await compile("preview", {
        entry: p.file,
        sources: { ...sources, [input.file]: replace(value) },
      });
      return true;
    } catch {
      return false;
    }
  };
  // Let the first message appear immediately. Stop probing if typing resumes.
  setTimeout(async () => {
    const need = shortfall(failure.message);
    if (need) {
      const proposal = await keepClearance(
        {
          source: sources[input.file],
          input,
          need,
          previous: p.minimums,
        },
        async (text) =>
          header(
            await compile("preview", {
              entry: p.file,
              sources: { ...sources, [input.file]: text },
            }),
          ),
        live,
      );
      if (!live()) return;
      if (proposal) {
        failure.suggestion = {
          label:
            "Keep " +
            input.name +
            " · " +
            proposal.name +
            " " +
            proposal.before +
            " → " +
            proposal.after +
            " · tested",
          use() {
            if (live()) applySource(p, input.file, proposal.text);
          },
        };
        showError();
        return;
      }
      // Avoid offering a lower minimum as the way to meet that minimum.
      if (
        p.minimums?.some(
          (r) =>
            r.first === need.first &&
            r.second === need.second &&
            r.axis === need.axis &&
            r.distance < need.minimum - 1e-8,
        )
      )
        return;
    }
    const value = await nearby(input, valid, live);
    if (!value || !live()) return;
    failure.suggestion = {
      label: "Try " + value + input.unit + " · tested",
      use() {
        if (live()) applySource(p, input.file, replace(value));
      },
    };
    showError();
  }, 250);
}
// Wait for a pause, so that a half-typed number is not an error.
function showError() {
  clearTimeout(errorTimer);
  const p = current;
  if (p.failure) {
    const wait = Math.max(p.typedAt ?? 0, p.failure.since) + 500 - Date.now();
    if (wait > 0) return (errorTimer = setTimeout(showError, wait));
    if (p === drawn) show({ stale: true });
    suggest(p, p.failure);
  }
  const error = p.failure ? errorHere(p) : null;
  editor.dispatch({ effects: setError.of(error) });
  panel.error(error && errorBox(error), error?.at);
}
function errorHere({ failure, active, sources, good, edited }) {
  const {
    message,
    place,
    caller,
    library: behind,
    input,
    suggestion,
  } = failure;
  const { doc } = editor.state;
  const known = (at) => at && textOf(current, at.file) !== undefined && at;
  const edit = edited && {
    file: edited.file,
    line: sources[edited.file].slice(0, edited.at).split("\n").length,
  };
  // Under the edit, or else at the first of these places that is in view.
  let places = [known(caller), known(place) || edit, known(behind)].filter(
    Boolean,
  );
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
  const location = known(caller) || known(place);
  const snippet =
    location &&
    textOf(current, location.file).split("\n")[location.line - 1]?.trim();
  return {
    at,
    above,
    message,
    edit:
      input &&
      input.name +
        " · " +
        input.was +
        input.unit +
        " → " +
        input.is +
        input.unit,
    suggestion,
    excerpt:
      snippet &&
      snippet.length <= 160 &&
      !snippet.startsWith(input?.name + " =")
        ? snippet
        : undefined,
    places: places.map(({ file, line, column }) => ({
      text: `${short(file)}, line ${line}`,
      go: () => goTo(file, line, column),
    })),
    seen: drawn === current,
    shown:
      !input &&
      good?.[edited?.file] !== undefined &&
      numberBefore(good[edited.file], sources[edited.file]),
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

// ---- Names ----
const cursor = () => editor.state.selection.main.head;
// The place of an answer, as goTo takes it.
function placeOfRange({ uri, range: { start } }) {
  const file = server.fileOf(uri);
  const line = textOf(current, file)?.split("\n")[start.line];
  if (line === undefined) return;
  const column = Array.from(line.slice(0, start.character)).length + 1;
  return { file, line: start.line + 1, column, text: line.trim() };
}
async function goToDefinition(pos = cursor()) {
  const { state } = editor;
  const answer = await ask("definition", state, pos).catch(() => null);
  const place = answer && placeOfRange(answer);
  if (!place) return;
  // At the definition itself, the other way is of more use.
  const { start, end } = answer.range;
  const at = placeAt(state.doc, pos);
  if (
    place.file === current.active &&
    at.line === start.line &&
    at.character >= start.character &&
    at.character <= end.character
  )
    return showUses(pos);
  goTo(place.file, place.line, place.column);
}
async function showUses(pos = cursor()) {
  const p = current,
    word = editor.state.wordAt(pos);
  const answer = await ask("references", editor.state, pos, {
    context: { includeDeclaration: true },
  }).catch(() => null);
  if (!answer?.length || !word) return;
  const places = answer.map(placeOfRange).filter(Boolean);
  const keyOfPlace = ({ file, line }) => file + ":" + line;
  const groups = Map.groupBy(places, (place) => place.file);
  openMenu({
    title: `${editor.state.sliceDoc(word.from, word.to)}, ${places.length} ${places.length === 1 ? "place" : "places"}`,
    groups: [...groups].map(([file, items]) => ({
      label: groups.size > 1 ? short(file) : undefined,
      items: items.map((place) => ({
        ...place,
        key: keyOfPlace(place),
        title: place.text,
        path: String(place.line),
      })),
    })),
    at: keyOfPlace({
      file: p.active,
      line: editor.state.doc.lineAt(pos).number,
    }),
    pick({ file, line, column }) {
      closeMenu();
      goTo(file, line, column);
    },
    close: backToText,
  });
}
async function rename() {
  const p = current,
    file = p.active,
    { state } = editor,
    pos = cursor();
  const found = await ask("prepareRename", state, pos).catch(() => null);
  if (!found) return note("This name cannot be changed here.");
  // The other projects of the folder that use the file it comes from.
  const folderOf = p.entry.replace(/[^/]*$/, "");
  const users =
    found.shared && p.from === "folder"
      ? (await request("list")).projects.filter(
          ({ entry, files }) =>
            entry !== p.entry &&
            files.includes(folderOf + server.fileOf(found.shared)),
        )
      : [];
  const warning = users.length
    ? `Also used by ${users.map((u) => u.title).join(", ")}, which stays as it is and would break.`
    : "";
  askText(
    `Rename ${found.placeholder} to `,
    found.placeholder,
    "Rename",
    async (newName) => {
      if (p !== current || file !== p.active || !state.doc.eq(editor.state.doc))
        throw Error("The text has changed. Try again.");
      const answer = await ask("rename", state, pos, { newName });
      if (!answer) throw Error("The text has changed. Try again.");
      for (const { textDocument, edits } of answer.documentChanges) {
        const file = server.fileOf(textDocument.uri);
        const changes = changesOf(p.sources[file], edits);
        if (file === p.active)
          editor.dispatch({ changes, annotations: isolateHistory.of("full") });
        else rewrite(p, file, applied(p.sources[file], changes));
      }
      keep(p);
      heading();
      build();
      note();
      editor.focus();
    },
    warning,
  );
}
// Text that does not parse stays as it is. Automatic whitespace on Save
// maps the existing history instead of adding a new edit above a linked pair.
function format(p, onSave = false) {
  const files = onSave
    ? Object.keys(p.sources).filter((f) => p.sources[f] !== p.was[f])
    : [p.active];
  let changedOther = false;
  for (const file of files) {
    // A failed Save must not turn an untouched snapshot into an entry edit.
    if (onSave && isRecoveryCopy(p, file)) continue;
    const old = p.sources[file];
    const next = old && text.format(old);
    if (!next || next === old) continue;
    rules.formatted(p, file, old, next, text.format);
    letGo();
    const spec = {
      changes: respaced(old, next),
      annotations: onSave
        ? Transaction.addToHistory.of(false)
        : isolateHistory.of("full"),
      userEvent: "format",
    };
    if (p === current && file === p.active) editor.dispatch(spec);
    else {
      p.states[file] = (p.states[file] ?? stateOf(old)).update(spec).state;
      p.sources[file] = next;
      changedOther = true;
    }
  }
  if (changedOther) {
    keep(p);
    if (p === current) {
      showResults();
      handles.edited();
      buildSoon();
    }
  }
}
function showFindings() {
  clearTimeout(findingsTimer);
  const p = current;
  const list = p.findings[p.active] ?? [];
  // A half-typed line is not wrong yet.
  const wait = (p.typedAt ?? 0) + 500 - Date.now();
  if (wait > 0 && list.some((f) => f.severity === 1))
    return (findingsTimer = setTimeout(showFindings, wait));
  if (list.text === editor.state.doc.toString())
    editor.dispatch({ effects: setFindings.of(list) });
  foot();
}
let findingsTimer;
function receiveFindings(file, seen, list) {
  if (!current) return;
  current.findings[file] = Object.assign(list, { text: seen });
  if (file === current.active) showFindings();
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
  studies.update();
  const files = [
    ...Object.keys(p.sources).map((file) => ({
      file,
      title: short(file),
      small:
        p.stamps[file] === null ? "not on disk" : file.match(/.*(?=\/)/)?.[0],
      unsaved: p.sources[file] !== p.was[file],
    })),
    ...librariesOf(p).map((file) => ({ file, title: file })),
  ];
  nav.show({ key: keyOf(p), file: p.active, files });
  $("#project").textContent = $("#project").title = p.title;
  $("#file").title = p.active;
  $("#file").textContent = short(p.active);
  $("#file").hidden = $("#slash").hidden =
    p.active === p.file && Object.keys(p.sources).length < 2;
  $("#save").textContent =
    p.active in library
      ? "Save copy"
      : p.from !== "new" && !isDirty(p)
        ? ""
        : !folder
          ? "Download"
          : p.from === "examples"
            ? "Save copy"
            : "Save";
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
function save(p = current) {
  if (p === current && typing && !panel.commit()) return;
  return (saving = saving.then(() => saveNow(p)));
}
async function saveNow(p) {
  note();
  if (!folder) return download("source", p);
  format(p, true);
  if (p.from !== "folder") return askName(p);
  if (!isDirty(p)) return;
  try {
    await sourcesOf(p);
    const files = saveFiles(p);
    if (!Object.keys(files).length) return;
    const { stamps } = await request("save", { project: idOf(p), files });
    for (const file of Object.keys(stamps)) p.was[file] = files[file].text;
    Object.assign(p.stamps, stamps);
    if (p === current) refreshOptions();
    keep(p);
    heading();
  } catch (e) {
    if (!("disk" in e)) return note(e.message);
    // A snapshot restored for an edited import is not a user edit. If the
    // entry reappears, only offer to use the newer version from disk.
    const edited =
      !isRecoveryCopy(p, e.file) && p.sources[e.file] !== p.was[e.file];
    if (!edited && e.disk === null)
      return note(
        e.message +
          " Restore the file or fix the import, then reload and try again.",
      );
    const mine = link("Overwrite it", () => {
      acceptDisk(p, e);
      keep(p);
      save(p);
    });
    const theirs = link("Use the one on disk", () => {
      if (p !== current) return note();
      note();
      acceptDisk(p, e);
      goTo(e.file);
      editor.dispatch({
        changes: change(p.sources[e.file], e.disk),
        annotations: isolateHistory.of("full"),
      });
      keep(p);
    });
    const actions = element("div");
    if (edited) actions.append(mine, " ");
    if (e.disk !== null) actions.append(theirs);
    note(
      edited
        ? e.message
        : e.message + " Review the new version, then save again.",
      actions,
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
  askText("Save in " + folder + " as ", name, "Save", async (name) => {
    const sources = await sourcesOf(p);
    const copy = await request("save", {
      project: idOf(p),
      name,
      files: sources,
    });
    adopt(p, copy, sources);
    note();
  });
}
// A question with one line for the answer. An error leaves it open.
function askText(question, value, action, use, warning = "") {
  const input = element("input", {
    value,
    spellcheck: false,
    ariaLabel: "Name",
  });
  const problem = element("div", { textContent: warning });
  const form = element("form", {}, question, input, link(action), problem);
  form.onsubmit = async (e) => {
    e.preventDefault();
    try {
      await use(input.value.trim());
    } catch (e) {
      problem.textContent = e.message;
      input.select();
    }
  };
  form.onkeydown = (e) => {
    if (e.key !== "Escape") return;
    note();
    backTo();
  };
  note(form);
  input.select();
}
// The copy takes over the text and its undo history. The example is as it was.
function adopt(p, { entry, title, stamps }, saved) {
  p.previous = p.baseline = undefined;
  if (p === current) {
    letGo();
    leaveFile();
  }
  projects.delete(keyOf(p));
  dropDraft(localStorage, draftKey(p), p, sessionStorage);
  p.missing = undefined;
  if (p.from === "new") {
    p.title = title;
    sessionStorage.removeItem("slopifc starter");
  }
  request("list").then(list, () => {});
  p.from = "folder";
  p.entry = entry;
  p.was = saved;
  p.stamps = stamps;
  p.conflicts.clear();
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
  // Another model can have been opened while this one was saved.
  if (p !== current) return;
  openFile(p.active);
  build();
}
addEventListener("keydown", (e) => {
  if (!(e.ctrlKey || e.metaKey) || e.key.toLowerCase() !== "s") return;
  e.preventDefault();
  if (current && !menu) save();
});
$("#save").onclick = () => (current.active in library ? copyLibrary() : save());

let downloadTicket = 0;
function downloadStatus(message = "") {
  downloadTicket++;
  $("#download-status").hidden = !message;
  $("#download-status output").textContent = message;
}
$("#download-status button").onclick = () => {
  downloadStatus();
  $("#export").focus();
};
async function download(format, p = current) {
  if (!p || (p === current && typing && !panel.commit("Not exported. ")))
    return;
  const { file: entry } = p;
  const draft = p.from !== "folder" || isDirty(p);
  const { name, type } = fileFor(entry, format, draft);
  if (p === current) downloadStatus("Preparing " + name + "…");
  const ticket = downloadTicket;
  try {
    const sources = await sourcesOf(p);
    // A conflict blocks issue, but must never block rescuing the draft.
    if (format !== "source") await preflight(p, sources, request);
    const { data, usesFilename, overlaps } = await compile("download", {
      entry,
      sources,
      format,
      draft,
    });
    const href = URL.createObjectURL(new Blob([data], { type }));
    element("a", { href, download: name }).click();
    setTimeout(() => URL.revokeObjectURL(href), 30000);
    if (p !== current || ticket !== downloadTicket) return;
    const details = ["Download started for " + name + "."];
    if (format === "source") details.push("Your project files are unchanged.");
    else if (draft) details.push("Draft from the editor.");
    if (usesFilename)
      details.push(
        "IFC IDs depend on the filename. For revisions keep project(identity: " +
          JSON.stringify(short(entry)) +
          "). Use a different key for a new building.",
      );
    if (overlaps)
      details.push(
        "Check " +
          overlaps +
          (overlaps === 1 ? " overlap" : " overlaps") +
          " in Rooms.",
      );
    downloadStatus(details.join(" "));
  } catch (e) {
    if (p === current && ticket === downloadTicket) {
      const fallback =
        format === "bundle" && e.message.includes("compiler has stopped")
          ? " Try Export IFC or download each schedule separately."
          : "";
      downloadStatus(located(e.message).message + fallback);
    }
  }
}
$("#export").onclick = () => download("ifc");
const reports = $("#reports");
for (const button of reports.querySelectorAll("button")) {
  button.onclick = () => {
    reports.open = false;
    reports.querySelector("summary").focus();
    download(button.dataset.report);
  };
}
addEventListener("pointerdown", (e) => {
  if (!reports.contains(e.target)) reports.open = false;
});
reports.addEventListener("keydown", (e) => {
  if (e.key === "Escape") {
    reports.open = false;
    reports.querySelector("summary").focus();
    e.stopPropagation();
  }
});
// ---- View ----
const show = mount($("#model"), {
  model: "",
  stale: false,
  selected: [],
  pick(product) {
    if (rules.pick(product)) return;
    show({ selected: product ? [product.guid] : [] });
    if (product && !typing) goToProduct(product, placeOf(product));
    if (product && !menu) $("#model .viewer").focus();
    handles.pick(menu ? undefined : product);
  },
  library: (product) => goToProduct(product, product.source),
});
function applySource(p, file, text, reveal = false) {
  letGo();
  if (file === p.active)
    editor.dispatch({
      changes: change(p.sources[file], text),
      effects:
        reveal && !typing
          ? EditorView.scrollIntoView(
              typeof reveal === "number"
                ? text.split(/\r?\n/).slice(0, reveal).join("\n").length
                : text.trimEnd().replaceAll("\r\n", "\n").length,
              { y: "center" },
            )
          : [],
      annotations: isolateHistory.of("full"),
    });
  else rewrite(p, file, text);
  keep(p);
  heading();
  build();
}
const rules = constraints({
  $,
  current: () => current,
  show,
  goTo,
  apply(p, source, reveal, extra) {
    const files = Object.fromEntries(
      Object.entries({ ...extra, [p.file]: source }).filter(
        ([file, text]) => p.sources[file] !== text,
      ),
    );
    const changed = Object.keys(files);
    if (!changed.length) return;
    if (!changed.includes(p.active)) goTo(changed[0]);
    if (changed.length === 1)
      return applySource(p, p.active, files[p.active], reveal);
    letGo();
    linkedEdit(p, editor, files, stateOf);
    build();
  },
  trial: async (p, source, extra) =>
    header(
      await compile("preview", {
        entry: p.file,
        sources: { ...p.good, ...extra, [p.file]: source },
      }),
    ),
});
const studies = studyPanel({
  current: () => current,
  commit: () => !typing || panel.commit("Check the highlighted input. "),
  edit(file, text) {
    if (!(file in current.sources)) return note("Missing file " + file);
    if (current.active !== file) goTo(file);
    choose(false);
    if (text !== undefined && current.sources[file] !== text)
      applySource(current, file, text);
  },
  download,
  warn: note,
});
const refreshOptions = alternatives({
  button: $("#options"),
  show,
  current: () => current,
  compile: (...args) => compile(...args),
  key: draftKey,
  askText,
  note,
  edit(p, sources) {
    letGo();
    for (const [file, text] of Object.entries(sources)) {
      if (p.sources[file] === text) continue;
      if (file === p.active)
        editor.dispatch({
          changes: change(p.sources[file], text),
          annotations: isolateHistory.of("full"),
        });
      else rewrite(p, file, text);
    }
    keep(p);
    heading();
    build();
  },
});
// The dimensions of the clicked object, see handles.js.
const handles = handling({
  show,
  async trial(project) {
    try {
      const bytes = await compile("redraw", project);
      const scene = header(bytes);
      return { bytes, products: scene.products, scene };
    } catch (e) {
      const { message, place } = located(e.message);
      throw Error(message + (place ? " · Line " + place.line : ""));
    }
  },
  describe: showResults,
  lock: (pair) => rules.measured(pair),
  where: () =>
    current && !menu
      ? {
          p: current,
          editor,
          at: typing ? panel.at() : editor.state.selection.main.head,
        }
      : null,
  pointed(length, scroll) {
    const here = length?.file === current?.active ? length : undefined;
    panel.light(here?.from, scroll);
    if (!editor) return;
    point(editor, here && { ...here, to: here.to + here.unit.length });
    if (here && scroll && !typing)
      editor.dispatch({
        effects: EditorView.scrollIntoView(here.from, { y: "nearest" }),
      });
  },
  goTo: swapTo, // also for the number that a drag begins to change
  build,
  rest: () => highlight(),
});
addEventListener("keydown", (e) => {
  if (e.key !== "Escape" || e.defaultPrevented || e.isComposing || menu) return;
  if (e.target.closest("form:not(#rules), #nav")) return;
  // Close the focused panel first. In the model, deselect before closing a panel.
  const inOptions = e.target.closest("#options, .impact");
  const inRules = e.target.closest("#constraints, #rules");
  if (!inOptions && !inRules && handles.leave()) return e.preventDefault();
  // CodeMirror uses Escape followed by Tab to leave the editor.
  if (e.target.closest("#editor")) return;
  const options = $("#options[aria-pressed=true]");
  if (options && (inOptions || $("#rules").hidden)) {
    options.click();
    options.focus();
  } else if (!rules.escape()) return;
  e.preventDefault();
});
function goToProduct({ guid }, place) {
  if (menu || !place || !isBuilt(current, place.path)) return;
  goTo(place.path, place.line, place.column);
  highlight(guid);
}
// Places from the compiler hold only for the text it has seen.
const isBuilt = (p, file) =>
  p === current &&
  !!p.good &&
  (file in library || (file in p.sources && p.good[file] === p.sources[file]));
// Show what the line at the cursor makes. While an edit is being built, what is
// highlighted stays.
function highlight(first) {
  const p = current;
  // A build that finished after switching models has no products on screen.
  if (!p || p !== drawn || menu || typing || !isBuilt(p, p.active)) return;
  const { head } = editor.state.selection.main;
  const line = editor.state.doc.lineAt(head);
  const column = Array.from(line.text.slice(0, head - line.from)).length + 1;
  const at = { path: p.active, line: line.number, column };
  const made = madeAt(p.products, at, first);
  if (!handles.keeps(made)) show({ selected: made });
}

// The footer names the parameters of the call at the cursor.
let signature = [],
  signatureTimer,
  over = false; // a number is under the mouse
// This is also how the server gets to see each edit.
function askSignature() {
  clearTimeout(signatureTimer);
  signatureTimer = setTimeout(async () => {
    const { state } = editor;
    const help = await ask(
      "signatureHelp",
      state,
      state.selection.main.head,
    ).catch(() => null);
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
let namesTimer;
function askNames(wait = 120) {
  clearTimeout(namesTimer);
  namesTimer = setTimeout(async () => {
    const names = await ask("names", editor.state, 0).catch(() => null);
    if (names) editor.dispatch({ effects: setNames.of(names) });
  }, wait);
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
// What the server doubts on the line of the cursor.
function doubts() {
  if (!editor) return [];
  const { from, to } = editor.state.doc.lineAt(cursor());
  const found = [];
  editor.state.field(findingMarks).between(from, to, (a, b, { spec }) => {
    if (spec.class === "doubt") found.push(spec.message);
  });
  return found;
}
function foot() {
  const content = menu
    ? ["↑ ↓ move  ·  Enter open  ·  Esc back"]
    : typing
      ? ["↑ ↓ last decimal  ·  +100mm or 8/3"]
      : over || document.body.classList.contains("dragging")
        ? ["drag  ·  Shift ×10  ·  double-click to type"]
        : doubts().length
          ? doubts()
          : signature.length
            ? signature
            : current?.active in library
              ? ["read-only  ·  Save copy to change it"]
              : ["F12 definition  ·  Shift+F12 uses  ·  F2 rename"];
  $("#hint").replaceChildren(...content);
  $("#snap").hidden = !!menu || !current || current.active in library;
}
$("#editor").addEventListener("pointerover", (e) => {
  over = !!e.target.closest(".num");
  foot();
});
$("#editor").addEventListener("pointerleave", () => {
  over = false;
  foot();
});
let prepareDimensions;
function draw(p, bytes, accepted) {
  const frame = accepted?.scene ?? header(bytes);
  const scene = decode(bytes, frame);
  solution = { project: p, sources: p.good, rows: solvedCentres(scene) };
  showResults();
  p.products = scene.products;
  p.minimums = scene.constraints?.filter((r) => r.minimum);
  drawn = p;
  studies.drawn(p, scene);
  show({ scene, model: keyOf(p), stale: false, impact: undefined });
  rules.update(p, scene);
  refreshOptions();
  handles.drawn(p, bytes, frame, accepted?.base);
  clearTimeout(prepareDimensions);
  if (p.products.length >= 1000)
    prepareDimensions = setTimeout(() => {
      if (!document.hidden && drawn === p && current === p) handles.prepare();
    }, 1000);
  if (menu) show({ selected: [] });
  highlight();
  showError();
}
// Another project's model must not stand in for one that does not build.
function clearView() {
  drawn = undefined;
  show({ scene: undefined, stale: false, selected: [] });
}

// ---- Uses ----
// The places that use a name, in the room of the text.
let menu;
function openMenu({ title, groups, at, pick, close }) {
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
          element("small", { textContent: item.path }),
        );
        const index = rows.push({ ...item, row }) - 1;
        row.onclick = () => pick(item);
        // Scrolling under a still mouse is not a choice.
        row.onpointermove = (e) => (e.movementX || e.movementY) && go(index);
        return row;
      }),
    ]),
  );
  function go(index) {
    const to = Math.min(Math.max(0, index), rows.length - 1);
    rows[menu.index]?.row.setAttribute("aria-selected", "false");
    menu.index = to;
    rows[to].row.setAttribute("aria-selected", "true");
    rows[to].row.scrollIntoView({ block: "nearest" });
  }
  menu = { close, go, open: () => pick(rows[menu.index]) };
  note();
  $("#title").textContent = title;
  foot();
  document.body.classList.add("choosing");
  list.focus();
  go(rows.findIndex((r) => r.key === at));
}
function closeMenu() {
  menu = null;
  foot();
  document.body.classList.remove("choosing");
}
$("#list").addEventListener("keydown", (e) => {
  const move = { ArrowUp: -1, ArrowDown: 1, Home: -Infinity, End: Infinity }[
    e.key
  ];
  if (move) menu.go(menu.index + move);
  else if (e.key === "Enter") menu.open();
  else if (e.key === "Escape") menu.close();
  else return;
  e.preventDefault();
});
const backToText = () => {
  closeMenu();
  backTo();
};
$("#close").onclick = backToText;

// ---- Open ----
const nav = navigation({
  unsaved: (key) => !!localStorage.getItem(draftKey(placeIn(linkTo(key)))),
  leave: backTo,
});
$("#project").onclick = () => nav.reveal();
$("#file").onclick = () => nav.reveal(true);

// Old import-only drafts have no entry to rebuild. Keep the original URL and
// browser draft available while the user downloads their individual edits.
function orphaned(entry, drafts) {
  const dialog = element(
    "dialog",
    { className: "err", ariaLabel: "Recover unsaved files" },
    element("strong", { textContent: entry + " is missing on disk." }),
    "Download your unsaved files below, or restore the entry and reload this page.",
    ...Object.entries(drafts).map(([file, { text }]) =>
      element(
        "div",
        {},
        link("Download " + file, () => {
          const href = URL.createObjectURL(
            new Blob([text], { type: "text/plain" }),
          );
          element("a", { href, download: file.split("/").at(-1) }).click();
          setTimeout(() => URL.revokeObjectURL(href), 30000);
        }),
      ),
    ),
    link(current ? "Back to " + current.title : "Open an example", () =>
      dialog.close(),
    ),
  );
  dialog.onclose = () => {
    dialog.remove();
    if (current)
      window.history.replaceState(
        null,
        "",
        linkTo(keyOf(current), current.active),
      );
    else follow("#examples/house.slopifc").catch((e) => note(e.message));
  };
  $("#left").append(dialog);
  dialog.showModal();
}

let asked, // the address that is on its way
  arriving = false; // the address is there before the text
async function follow(address) {
  asked = address;
  const to = placeIn(address);
  if (!to) return false;
  const here = current && keyOf(to) === keyOf(current);
  const p = here && to.file ? current : await load(to);
  if (asked !== address) return true;
  if (p.orphaned) {
    orphaned(to.entry, p.orphaned);
    return true;
  }
  // What was typed until now, unless the file has changed on disk.
  letGo();
  leaveFile();
  if (menu) closeMenu();
  nav.close();
  // Without a file: the first one, or for another model the one you left.
  const file = [to.file, !here && p.active, p.file].find(
    (file) => textOf(p, file) !== undefined,
  );
  arriving = true;
  if (!here) {
    p.active = file;
    edit(p);
  } else if (file !== p.active || !p.states[file]) {
    openFile(file);
    build();
  } else if (!nav.keeps()) backTo();
  arriving = false;
  return true;
}
addEventListener("hashchange", () => {
  if (!current) return;
  follow(location.hash).catch((e) => {
    note(e.message);
    window.history.replaceState(null, "", localStorage.getItem("slopifc last"));
  });
});

// Models that came into the folder while you were elsewhere.
let listed;
const list = (found) => {
  const now = JSON.stringify(found.projects);
  if (now !== listed) nav.fill(found);
  listed = now;
};
addEventListener("focus", () => {
  if (folder) request("list").then(list, () => {});
  if (current) current.missing = undefined;
});

async function start() {
  const module = (name) => WebAssembly.compileStreaming(fetch(name));
  const [found, language, compiler] = await Promise.all([
    request("list"),
    module("/language.wasm"),
    module("/compiler.wasm"),
  ]);
  const worker = (task) => () => {
    const worker = new Worker("/worker.js");
    worker.postMessage(task);
    return worker;
  };
  ({ folder, library } = found);
  studies.issued(found.reedBankIssue);
  text = wasm(language);
  compile = compiling(worker({ compiler }));
  // Up to three more compilers try numbers, and leave a core for the page.
  const spare = Math.min(
    3,
    Math.max(1, (navigator.hardwareConcurrency ?? 4) - 2),
  );
  handles.use(
    Array.from({ length: spare }, () => compiling(worker({ compiler }))),
  );
  server = languageServer(worker({ server: language }), receiveFindings);
  list(found);
  const last = localStorage.getItem("slopifc last") ?? "";
  for (const address of [location.hash, last, "#examples/house.slopifc"])
    if (await follow(address).catch(() => false)) return;
}
start().catch((e) => note(e.message));
