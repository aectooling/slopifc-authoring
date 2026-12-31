import { element } from "./dom.js";
import { decimal, parameters } from "./parameters.js";
import { solvedCentres } from "./measured.js";
import { located } from "./errors.js";
import { importsOf } from "./imports.js";

// Serialize only a compiler-provided path and a numeric length. The source is
// the persistent constraint store, shared with the CLI and other editors.
export function expression(reference, follower, axis, relation, amount) {
  if (!reference || !follower || reference === follower)
    throw Error("Choose two different elements.");
  if (
    !["x", "y", "z"].includes(axis) ||
    !["min", "max", "centre", "gap", "minimum"].includes(relation)
  )
    throw Error("Choose a relationship and an axis.");
  if (
    !Number.isFinite(amount) ||
    (["gap", "minimum"].includes(relation) && amount < 0)
  )
    throw Error("Give a non-negative gap in millimetres.");
  const ref = JSON.stringify(reference),
    part = JSON.stringify(follower);
  const distance = decimal(amount) + "mm";
  if (relation === "minimum")
    return (
      "clearance(" +
      ref +
      ", " +
      part +
      ", axis: :" +
      axis +
      ", min: " +
      distance +
      ")"
    );
  const a = relation === "gap" ? "min" : relation,
    b = relation === "gap" ? "max" : relation;
  return (
    "lock(" +
    part +
    ", :" +
    a +
    "_" +
    axis +
    ", " +
    ref +
    ", :" +
    b +
    "_" +
    axis +
    ", offset: " +
    distance +
    ")"
  );
}

const offsets = { constrain: "distance", align: "offset" };
const orientation = (kind) => kind === "parallel" || kind === "perpendicular";
const dimensions = ["width", "height", "depth"];
const geometric = (kind) =>
  ["constrain", "align", "coincident", "equal", "fix"].includes(kind) ||
  orientation(kind);

// Only the stable product path and the geometric feature enter the source.
// The coordinates in a pick are from one particular rendering of the model.
export function relationship(first, second, kind, amount = 0) {
  if (!geometric(kind)) throw Error("Choose a geometric relationship.");
  function reference({ name, feature } = {}) {
    if (typeof name !== "string" || !name) throw Error("Choose an element.");
    const path = "ref(" + JSON.stringify(name) + ")";
    if (kind === "fix" && !feature) return path;
    if (typeof feature !== "string" || !/^[a-z][a-z0-9_]*$/.test(feature))
      throw Error("Choose a feature on each element.");
    if (orientation(kind) && feature !== "axis")
      throw Error("Choose an axis on each element.");
    if (kind === "equal" && !dimensions.includes(feature))
      throw Error("Choose a width, height or depth on each element.");
    return path + "." + feature;
  }
  const args = [reference(first)];
  if (kind !== "fix") {
    args.push(reference(second));
    if (first.name === second.name)
      throw Error("Choose two different elements.");
  }
  if (offsets[kind]) {
    if (!Number.isFinite(amount)) throw Error("Give a length in millimetres.");
    args.push(offsets[kind] + ": " + decimal(amount) + "mm");
  }
  return kind + "(" + args.join(", ") + ")";
}

export function appendRule(source, rule) {
  const newline = source.includes("\r\n") ? "\r\n" : "\n";
  return (
    source + (source.endsWith("\n") ? "" : newline) + "  |> " + rule + newline
  );
}

// A measured gap can come out as 1410.0001. Drop that last-digit noise, but
// keep an authored fraction such as 1971.4286, a seventh of the wall.
export function measuredRule(first, second, distance) {
  const tidy = Number(distance.toFixed(2));
  const noise = Math.abs(distance - tidy) < 0.00025;
  return relationship(first, second, "constrain", noise ? tidy : distance);
}

// ---- Removing a rule ----
// The words of a program as zig/parser.zig reads them, with their places.
// Comments are kept apart. Nothing is returned for text it does not know.
const word =
  /(\s+)|(#[^\r\n]*)|("(?:[^"\\\r\n]|\\.)*")|([A-Za-z_]\w*)|(\d+(?:\.\d+)?(?:[A-Za-z]\w*)?)|->|\|>|\.\.|<>|[=!<>]=|[-+*/=.,:(){}[\]<>]/y;
function read(source) {
  const tokens = [],
    comments = [];
  let line = 1;
  word.lastIndex = 0;
  while (word.lastIndex < source.length) {
    const from = word.lastIndex;
    const found = word.exec(source);
    if (!found) return;
    const [text, space, comment, string, name, number] = found;
    const type = string ? "string" : name ? "name" : number ? "number" : "";
    const token = { text, type, from, to: from + text.length, line };
    if (space) line += text.split("\n").length - 1;
    else (comment ? comments : tokens).push(token);
  }
  return { tokens, comments };
}

// ref("front/door") or ref("front/door").end_jamb, starting at token i.
function literalRef(tokens, i) {
  const is = (k, text) => tokens[i + k]?.text === text;
  const path = tokens[i + 2];
  if (!is(0, "ref") || !is(1, "(") || path?.type !== "string" || !is(3, ")"))
    return;
  const selected = is(4, ".") && tokens[i + 5]?.type === "name";
  return {
    name: JSON.parse(path.text),
    feature: selected ? tokens[i + 5].text : null,
    next: i + (selected ? 6 : 4),
  };
}

// Lines such as door = ref("front/door") at the top level of the file, and
// where the statement around token `at` starts.
function outline(tokens, at) {
  const refs = new Map();
  let depth = 0,
    start = 0;
  for (const [i, { text, type, line }] of tokens.entries()) {
    const before = tokens[i - 1];
    const starts =
      !depth &&
      text !== "|>" &&
      line !== before?.line &&
      !/^(?:[-+*/=<>]|->|\|>|\.\.|<>|[=!<>]=|and|or|not)$/.test(before?.text);
    if (starts && i <= at) start = i;
    if (starts && type === "name" && tokens[i + 1]?.text === "=") {
      const ref = literalRef(tokens, i + 2);
      const after = tokens[ref?.next];
      const ends =
        !after ||
        (after.text !== "|>" && after.line > tokens[ref.next - 1].line);
      if (ref && ends) refs.set(text, ref);
    }
    if (/^(?:[([{]|do)$/.test(text)) depth++;
    // A wall's .end is a feature. Only the word on its own closes a block.
    else if (/^[)\]}]$/.test(text) || (text === "end" && before?.text !== "."))
      depth--;
  }
  return { refs, start };
}

// The arguments of the call at token i, if each is only a reference, a name, a
// symbol or a number. Anything else is calculated, and is left for Code.
function plainCall(tokens, i) {
  const args = [],
    named = {};
  const is = (text) => tokens[i]?.text === text;
  i += 2;
  while (!is(")")) {
    let label, value;
    if (tokens[i]?.type === "name" && tokens[i + 1]?.text === ":") {
      label = tokens[i].text;
      i += 2;
    }
    const negative = is("-");
    if (negative) i++;
    const ref = literalRef(tokens, i);
    const { type, text } = tokens[i] ?? {};
    if (ref) {
      value = { ref };
      i = ref.next;
    } else if (is(":") && tokens[i + 1]?.type === "name") {
      value = { symbol: tokens[i + 1].text };
      i += 2;
    } else if (type === "name") {
      value = { path: [text] };
      i++;
      while (is(".") && tokens[i + 1]?.type === "name") {
        value.path.push(tokens[i + 1].text);
        i += 2;
      }
    } else if (type === "string") {
      value = { element: JSON.parse(text) };
      i++;
    } else if (type === "number") {
      const [, digits, unit] = text.match(/^([\d.]+)(mm?)$/) ?? [];
      if (!unit) return;
      value = { metres: Number(digits) / (unit === "mm" ? 1000 : 1) };
      i++;
    } else return;
    if (negative) {
      if (value.metres === undefined && !value.path) return;
      if (value.path) value.negative = true;
      else value.metres *= -1;
    }
    if (label) named[label] = value;
    else args.push(value);
    if (is(",")) i++;
    else if (!is(")")) return;
  }
  return { args, named, end: i };
}

// Compares a call with the compiled rule. True agrees with all that is written
// and false is another rule. Without an answer it could be this one, but the
// text doesn't show enough to remove it.
function agrees({ args, named }, r, refs) {
  const answers = [];
  const element = (value, name) => {
    if (value === undefined || value.negative) return;
    if (value.element === undefined) return value.path ? true : undefined;
    return name === value.element || name.endsWith("/" + value.element);
  };
  const reference = (value, name, feature) => {
    if (!value || value.negative || !(value.ref || value.path)) return;
    const { path } = value;
    let ref = value.ref ?? refs.get(path[0]);
    if (path && ref) {
      if (path.length > (ref.feature ? 1 : 2)) return;
      ref = { ...ref, feature: ref.feature ?? path[1] ?? null };
    }
    // A name from another file or a function: at least its feature is written.
    if (!ref)
      return feature === null || (path.length > 1 && path.at(-1) === feature)
        ? true
        : undefined;
    return ref.feature === feature && element({ element: ref.name }, name);
  };
  const symbol = (value, text) =>
    value?.symbol === undefined ? undefined : value.symbol === text;
  const length = (value) => {
    if (value?.path) return true;
    const metres = value ? value.metres : 0;
    if (metres === undefined) return;
    return (
      Math.abs(metres - r.distance) <= 1e-9 * Math.max(1, Math.abs(metres))
    );
  };
  const { distance, offset, min, axis, ...unknown } = named;
  const key = r.kind === "clearance" ? "min" : (offsets[r.kind] ?? "offset");
  const amounts = { distance, offset, min };
  const count = { fix: 1, lock: 4 }[r.kind] ?? 2;
  const takesLength = !geometric(r.kind) || offsets[r.kind];
  if (
    args.length !== count ||
    Object.keys(unknown).length ||
    (axis && r.kind !== "clearance") ||
    Object.keys(amounts).some((k) => amounts[k] && (k !== key || !takesLength))
  )
    return;
  if (geometric(r.kind)) {
    answers.push(reference(args[0], r.first, r.first_feature));
    if (r.kind !== "fix")
      answers.push(reference(args[1], r.second, r.second_feature));
  } else if (r.kind === "lock")
    answers.push(
      element(args[0], r.first),
      symbol(args[1], r.side + "_" + r.axis),
      element(args[2], r.second),
      symbol(args[3], r.target + "_" + r.axis),
    );
  else
    answers.push(
      element(args[0], r.first),
      element(args[1], r.second),
      symbol(axis, r.axis),
    );
  if (takesLength) answers.push(length(amounts[key]));
  if (answers.includes(false)) return false;
  return answers.includes(undefined) ? undefined : true;
}

// Removes the pipe step that made a compiled rule, wherever the formatter put
// it. Returns nothing if a comment would go with it, if it is calculated, or if
// another step on the line could be the one that is meant.
export function withoutRule(source, r) {
  const { tokens, comments } = read(source) ?? {};
  if (!tokens) return;
  const steps = tokens.flatMap(({ text, line }, i) => {
    const step =
      line === r.line &&
      text === r.kind &&
      tokens[i - 1]?.text === "|>" &&
      tokens[i + 1]?.text === "(";
    if (!step) return [];
    const { refs, start } = outline(tokens, i);
    // A parameter of a function can hide a name of the file.
    const hidden = tokens.slice(start, i).some((t) => t.text === "->");
    const call = plainCall(tokens, i);
    const answer = call && agrees(call, r, hidden ? new Map() : refs);
    return answer === false ? [] : [{ i, end: call?.end, answer }];
  });
  if (steps.length !== 1 || !steps[0].answer || steps[0].i < 2) return;
  const [{ i, end }] = steps;
  const before = tokens[i - 2],
    pipe = tokens[i - 1],
    last = tokens[end],
    next = tokens[end + 1];
  if (
    comments.some(
      (c) => c.from > pipe.from && (c.from < last.to || c.line === last.line),
    )
  )
    return;
  const cut = (from, to) => source.slice(0, from) + source.slice(to);
  if (before.line === pipe.line) return cut(before.to, last.to);
  if (next?.line === last.line) {
    if (next.text === "|>") return cut(pipe.from, next.from);
    // A bracket cannot move up behind a comment.
    const noted = comments.some(
      (c) => c.from > before.to && c.from < pipe.from,
    );
    return cut(noted ? pipe.from : before.to, last.to);
  }
  // The step has its lines to itself.
  const newline = source.indexOf("\n", last.to);
  const start = source.lastIndexOf("\n", pipe.from) + 1;
  if (newline >= 0) return cut(start, newline + 1);
  return source.slice(0, start).replace(/\r?\n$/, "");
}

// ---- Releasing an opening where it is ----
// Without its rule an opening returns to the centre written in the text. To
// keep it in place, that number takes the solved value in the same undo step.
const own = (sources, file) =>
  Object.hasOwn(sources, file) ? sources[file] : undefined;

// The text of a project file without a rule. Libraries are never changed.
function without(sources, rule) {
  const source = own(sources, rule.file);
  return source === undefined ? undefined : withoutRule(source, rule);
}

// How often a project reads a top-level name of one of its files. The preview
// has no references for a part inside an aggregate, so a number that is also
// used elsewhere can change more than the trial shows.
function uses(sources, file, name) {
  let count = -1; // the declaration
  for (const [path, text] of Object.entries(sources)) {
    const here = path === file;
    if (!here && !importsOf(text, path).includes(file)) continue;
    const { tokens } = read(text) ?? {};
    if (!tokens) return Infinity;
    const aliases = tokens.flatMap((t, i) =>
      t.text === "import" &&
      tokens[i + 2]?.text === "as" &&
      importsOf("import " + tokens[i + 1].text, path)[0] === file
        ? [tokens[i + 3]?.text]
        : [],
    );
    for (const [i, t] of tokens.entries()) {
      if (t.text !== name || t.type !== "name") continue;
      const [first, before] = [tokens[i - 2], tokens[i - 1]?.text];
      const label = tokens[i + 1]?.text === ":";
      const symbol = before === ":" && !/name|string/.test(first?.type);
      if (label || symbol) continue;
      const member = before === ".";
      if (here ? !member : member && aliases.includes(first?.text)) count++;
    }
  }
  return count;
}

// Writes the solved centres of some openings over the plain numbers that place
// them. Gives the changed files, and why a centre could not be written.
function freeze(sources, centres, openings) {
  const texts = {},
    values = new Map();
  let problem;
  for (const { opening, binding, result } of centres) {
    if (!openings.includes(opening)) continue;
    const { path, line, column } = binding;
    const lines = (texts[path] ?? own(sources, path))?.split("\n");
    const row = lines?.[line - 1];
    const param = column === 1 && row ? parameters(row)[0] : undefined;
    if (!param || !["m", "mm"].includes(param.unit)) {
      problem ??=
        "The centre of " +
        opening +
        " is calculated. Edit it in Code to unlock here.";
      continue;
    }
    const { name, limits, unit } = param;
    const scale = unit === "mm" ? 1000 : 1;
    const key = path + "\n" + line;
    if (values.has(key)) {
      if (Math.abs(values.get(key) - result) > 1e-6)
        problem ??= name + " sets openings that now have different centres.";
      continue;
    }
    values.set(key, result);
    if (Math.abs(param.value / scale - result) < 1e-6) continue;
    const value = Number((result * scale).toFixed(8));
    if (limits && (value < limits.low || value > limits.high)) {
      problem ??=
        name +
        " would be " +
        decimal(value) +
        unit +
        ", outside its limits. Change the limits to unlock here.";
      continue;
    }
    // Count reads in the source, just as uses() does. Many instances of the
    // same facade can all be placed by one at(c), even through a helper.
    const reads = centres
      .filter((c) => c.binding.path === path && c.binding.line === line)
      .map((c) => c.rule.centre_use);
    // A helper that reads the parameter elsewhere cannot offer an exclusive use.
    const sites = new Set(reads.map((site) => JSON.stringify(site)));
    if (reads.some((site) => !site) || uses(sources, path, name) > sites.size) {
      problem ??=
        name + " is also used elsewhere. Give this opening its own centre.";
      continue;
    }
    lines[line - 1] =
      row.slice(0, param.from) + decimal(value) + row.slice(param.to);
    texts[path] = lines.join("\n");
  }
  return { texts, problem };
}

// What makes a rule the same one after the lines have moved.
const facts = (r) =>
  JSON.stringify([
    r.kind,
    r.first,
    r.first_feature,
    r.second,
    r.second_feature,
    r.axis,
    r.side,
    r.target,
    r.minimum,
    r.distance,
  ]);

const nameOf = (feature) =>
  feature === "centre"
    ? "Centre point"
    : feature
        .replaceAll("_", " ")
        .replace(/^[a-z]| [xyz]$/g, (c) => c.toUpperCase());

// The compiler emits features that are visible on actual geometry.
// Projected bounds can still be chosen in the list on a rotated wall.
const bounds = ["x", "y", "z"].flatMap((axis) =>
  ["min", "centre", "max"].map((face) => face + "_" + axis),
);

const instructions = {
  constrain: "The second follows the first. Pin the second to move the first.",
  align: "Use zero for alignment or add a signed offset in millimetres.",
  coincident: "Bring the two points or planes together.",
  equal:
    "Choose the two dimensions to keep equal. Pin one element to keep its size.",
  parallel:
    "Turn the second axis parallel to the first, unless the second is pinned.",
  perpendicular:
    "Turn the second axis 90° to the first, unless the second is pinned.",
  fix: "Keep this element or feature in place. Other elements can move to meet it.",
};

function describe(r) {
  const mm = Number((r.distance * 1000).toPrecision(9)) + " mm";
  if (geometric(r.kind)) {
    const feature = (name, key) => (key ? name + "." + key : name);
    const first = feature(r.first, r.first_feature);
    if (r.kind === "fix") return "Pinned · " + first;
    const second = feature(r.second, r.second_feature);
    const label = r.kind === "constrain" ? "Distance" : nameOf(r.kind);
    return (
      label +
      " · " +
      first +
      " ↔ " +
      second +
      (offsets[r.kind] ? " · " + mm : "")
    );
  }
  const label = r.minimum
    ? r.first + " → " + r.second + " · minimum " + mm
    : r.first +
      " follows " +
      r.second +
      " · " +
      (r.side === r.target ? r.side : r.side + " to " + r.target) +
      " · " +
      mm;
  return r.axis.toUpperCase() + " · " + label;
}

export function constraints({ $, current, show, apply, trial, goTo }) {
  // Clicking the very same lock again should keep the authored expression,
  // including a named distance imported from another file. Only reuse the
  // original step when every file still matches the result of the release.
  let released;
  const form = $("#rules"),
    toggle = $("#constraints"),
    result = $("#rule-result");
  const endpoint = (id) => ({
    field: $("#" + id),
    feature: $("#" + id + "-feature"),
    button: $("#pick-" + id),
  });
  const first = endpoint("reference"),
    second = endpoint("follower");
  const swap = $("#swap-elements"),
    relation = $("#relation"),
    axis = $("#rule-axis"),
    distance = $("#rule-distance");
  const add = form.querySelector("button[type=submit]");
  let choosing,
    project,
    products = [],
    rules = [],
    references = [],
    sequence = 0;
  const open = () => !form.hidden;
  const fresh = (p) =>
    p &&
    !p.failure &&
    p.good &&
    Object.keys(p.sources).every((file) => p.good[file] === p.sources[file]);
  const pin = () => relation.value === "fix";
  const pickFeatures = () =>
    geometric(relation.value) && relation.value !== "equal";
  const endpoints = () => (pin() ? [first] : [first, second]);
  const read = ({ field, feature }) => ({
    name: field.value,
    feature: feature.value,
  });
  function say(text = "", problem = false) {
    result.textContent = text;
    result.classList.toggle("problem", problem);
    if (problem && result.offsetHeight)
      result.scrollIntoView({ block: "nearest" });
  }
  const features = new Map(),
    sizes = new Map();
  function options(name) {
    if (relation.value === "equal") return sizes.get(name) ?? [];
    const all = features.get(name) ?? [];
    if (orientation(relation.value))
      return all.includes("axis") ? ["axis"] : [];
    return all;
  }
  function fillFeatures({ field, feature }, preferred) {
    const kind = relation.value;
    feature.hidden = !geometric(kind);
    if (feature.hidden) return;
    const available = options(field.value);
    const prompt = pin()
      ? "Whole element"
      : kind === "equal"
        ? "Choose size…"
        : "Choose feature…";
    const choices = (features) => features.map((f) => new Option(nameOf(f), f));
    const byAxis = kind !== "equal" && !orientation(kind);
    feature.replaceChildren();
    if (pin() || kind === "equal" || !field.value)
      feature.add(new Option(prompt, ""));
    if (byAxis && field.value) {
      const group = (label, names) => {
        if (names.length)
          feature.append(element("optgroup", { label }, ...choices(names)));
      };
      group(
        "Geometry",
        available.filter((f) => !bounds.includes(f)),
      );
      group("Model bounds", bounds);
      if (pin()) group("Dimensions", sizes.get(field.value) ?? []);
    } else feature.append(...choices(available));
    feature.disabled = !field.value || feature.length <= 1;
    if (
      preferred &&
      Array.from(feature.options).some((o) => o.value === preferred)
    )
      feature.value = preferred;
    else if (field.value && byAxis && !pin()) feature.value = "centre_x";
  }
  function populate() {
    const kind = relation.value;
    const names = [
      ...new Set([
        ...products.map((p) => p.anchor).filter(Boolean),
        ...features.keys(),
        ...sizes.keys(),
      ]),
    ]
      .filter(
        (name) =>
          !(kind === "equal" || orientation(kind)) || options(name).length,
      )
      .sort();
    for (const side of [first, second]) {
      const previous = read(side);
      side.field.replaceChildren(
        new Option("Choose element…", ""),
        ...names.map((name) => new Option(name, name)),
      );
      if (names.includes(previous.name)) side.field.value = previous.name;
      fillFeatures(side, previous.feature);
    }
    swap.hidden = $("#second-field").hidden = pin();
    const legacy = !geometric(kind);
    $("#axis-field").hidden = !legacy;
    $("#distance-field").hidden = distance.disabled = !legacy && !offsets[kind];
    const gap = kind === "gap" || kind === "minimum";
    $("#distance-label").textContent = gap
      ? "Gap"
      : kind === "constrain"
        ? "Distance"
        : "Offset";
    distance.min = gap ? "0" : "";
    add.textContent = pin() ? "Pin in place" : "Add constraint";
  }
  function choose(field) {
    choosing = field;
    first.button.setAttribute("aria-pressed", String(field === first));
    second.button.setAttribute("aria-pressed", String(field === second));
    const active = open() && fresh(project);
    const picks = endpoints().map(read);
    const names = picks.map((p) => p.name).filter(Boolean);
    const target = pickFeatures() ? "feature" : "element";
    const eligible = first.field.options.length > 1;
    $("#pick-hint").textContent =
      !eligible && active
        ? relation.value === "equal"
          ? "Use a simple box or rectangular opening with editable dimensions."
          : orientation(relation.value)
            ? "Choose a model with wall or part axes."
            : "Choose a model with named elements."
        : field
          ? "Pick the " +
            (field === first ? "first" : "second") +
            " " +
            target +
            " in 3D or use the lists."
          : pin()
            ? "Choose the whole element or one feature below."
            : "Use the pick buttons to change either selection.";
    show({
      selected: products
        .filter((p) => names.includes(p.anchor))
        .map((p) => p.guid),
      pickReference: active && field && pickFeatures() ? pick : undefined,
      referenceFeatures: orientation(relation.value) ? ["axis"] : undefined,
      selectedReferences: pickFeatures()
        ? picks.map((p) => (p.name && p.feature ? p : undefined))
        : [],
    });
  }
  function explain() {
    const kind = relation.value;
    const dir = "+" + axis.value;
    $("#rule-help").textContent =
      instructions[kind] ??
      (kind === "minimum"
        ? "Check the gap along " + dir + ". Neither element moves."
        : kind === "gap"
          ? "Keep the second element beyond the first along " + dir + "."
          : "Move only the second element. Positive offsets go along " +
            dir +
            ".");
    add.disabled =
      !fresh(project) ||
      !first.field.value ||
      (!pin() &&
        (!second.field.value ||
          first.field.value === second.field.value ||
          (geometric(kind) &&
            (!first.feature.value || !second.feature.value))));
  }
  function changed() {
    sequence++;
    say();
    choose(endpoints().find((side) => !side.field.value));
    explain();
    if (!pin() && first.field.value && first.field.value === second.field.value)
      say("Pick a different element for each side.", true);
  }
  function pick({ name, feature }) {
    if (!open() || !choosing || !fresh(project)) return;
    const side = choosing;
    const other = side === first ? second : first;
    if (!pin() && name === other.field.value) {
      say("Pick a different element for each side.", true);
      return;
    }
    if (!Array.from(side.field.options).some((o) => o.value === name)) {
      const hint =
        relation.value === "equal"
          ? "Pick a plain box or opening with editable dimensions."
          : orientation(relation.value)
            ? "Pick a wall or an upright part with an axis."
            : "Pick a named element with a geometric reference.";
      say(hint, true);
      return;
    }
    side.field.value = name;
    fillFeatures(side, feature);
    changed();
  }
  // The compiled model must keep every rule but the removed one.
  function sameRules(model, removed) {
    const after = model.constraints ?? [];
    if (!removed) {
      if (after.length !== rules.length + 1)
        throw Error("Edit this rule in Code at the end of the assembly.");
      return;
    }
    const kept = rules.filter((r) => r !== removed);
    if (
      after.length !== kept.length ||
      kept.some((r, i) => facts(r) !== facts(after[i]))
    )
      throw Error("This line sets more than one constraint. Edit it in Code.");
  }
  // A dimension lock must capture the current geometry. A rendered
  // projection can differ from an authored face, for example at a join.
  function samePlaces(model, message) {
    const after = model.references ?? [];
    if (
      after.length !== references.length ||
      references.some((before, i) => {
        const r = after[i];
        return (
          r.name !== before.name ||
          r.feature !== before.feature ||
          ["a", "b"].some((k) =>
            r[k].some((v, j) => Math.abs(v - before[k][j]) > 0.00001),
          )
        );
      })
    )
      throw Error(message);
  }
  // Removes a rule and leaves every element where it is. Which opening comes
  // loose depends on the pins and the other rules, so the compiler decides:
  // only an opening that no remaining rule places needs its solved centre.
  async function release(rule, sources, attempt) {
    const centres = solvedCentres({ constraints: rules, references, products });
    const all = [...new Set(centres.map((c) => c.opening))];
    const plan = (openings) => {
      const { texts, problem } = freeze(sources, centres, openings);
      const attached = texts[rule.file] ?? sources[rule.file];
      texts[rule.file] = without({ ...sources, ...texts }, rule);
      return {
        texts,
        attached,
        problem,
        key: JSON.stringify(Object.entries(texts)),
      };
    };
    // The opening of the rule itself is nearly always the one. Another guess is
    // needed where the text without the rule, such as two openings that now
    // overlap, does not compile.
    const tried = new Set();
    let model, found, problem, failure;
    for (const openings of [[rule.centre_of], [], all]) {
      found = plan(openings);
      if (tried.has(found.key)) continue;
      tried.add(found.key);
      problem ??= found.problem;
      try {
        model = await attempt(found.texts);
        break;
      } catch (e) {
        if (e.stale) throw e;
        failure ??= e;
      }
    }
    if (!model) throw problem ? Error(problem) : failure;
    sameRules(model, rule);
    const driven = model.constraints.map((r) => r.centre_of);
    const next = plan(all.filter((name) => !driven.includes(name)));
    if (next.key !== found.key) {
      try {
        model = await attempt(next.texts);
      } catch (e) {
        throw next.problem && !e.stale ? Error(next.problem) : e;
      }
      sameRules(model, rule);
    }
    samePlaces(
      model,
      next.problem ??
        "Unlocking here would move the model. To restore the original positions, remove the rule in Constraints.",
    );
    return next;
  }
  // `plan` tries texts by file against the full model and returns those to use.
  async function check(p, plan, adding, reveal = false) {
    if (!fresh(p) || p !== project || current() !== p)
      return "Wait for the current edit to finish.";
    const snapshot = p.good,
      id = ++sequence;
    const live = () =>
      id === sequence && current() === p && snapshot === p.good && fresh(p);
    // The entry file, and only the other files that change.
    const split = ({ [p.file]: source = snapshot[p.file], ...extra }) => [
      source,
      extra,
    ];
    const attempt = async (texts) => {
      let model, failure;
      try {
        model = await trial(p, ...split(texts));
      } catch (e) {
        failure = e;
      }
      if (!live())
        throw Object.assign(
          Error("The text changed while checking the constraint. Try again."),
          { stale: true },
        );
      if (failure) throw failure;
      return model;
    };
    try {
      say("Checking the full model…");
      add.disabled = true;
      const [source, extra] = split(await plan(attempt, snapshot));
      if (!live())
        return "The text changed while checking the constraint. Try again.";
      apply(p, source, reveal, extra);
      const others = Object.keys(extra);
      say(
        adding
          ? "Added to " +
              (others[0] ?? p.file) +
              ". Change a parameter to test the rule."
          : "Constraint removed." +
              (others.length ? " Changed " + others.join(", ") + "." : ""),
      );
      if (open()) choose(null);
    } catch (e) {
      const message = located(e.message).message;
      if (live()) say(message, true);
      return message;
    } finally {
      if (live()) explain();
    }
  }
  const addRule = (p, code, measured = false, reattach) =>
    check(
      p,
      async (attempt, sources) => {
        const texts = reattach?.step ?? {
          [p.file]: appendRule(sources[p.file], code),
        };
        const model = await attempt(texts);
        sameRules(model);
        if (measured)
          samePlaces(
            model,
            "This lock would move the model. Pick the two exact features in Constraints.",
          );
        return texts;
      },
      true,
      reattach?.line ?? measured,
    );
  function list() {
    const p = project;
    const rows = rules.map((r) => {
      const row = element(
        "div",
        {},
        element("button", {
          type: "button",
          textContent: describe(r),
          title: "Open the rule in Code",
          onclick: () => goTo(r.file, r.line),
        }),
      );
      const source = fresh(p) ? own(p.good, r.file) : undefined;
      const next = source === undefined ? undefined : withoutRule(source, r);
      if (next !== undefined)
        row.append(
          element("button", {
            type: "button",
            textContent: r.kind === "fix" ? "Unpin" : "Remove",
            onclick: () => {
              if (source !== p.sources[r.file]) return;
              return check(p, async (attempt) => {
                const texts = { [r.file]: next };
                sameRules(await attempt(texts), r);
                return texts;
              });
            },
          }),
        );
      return row;
    });
    $("#rule-list").replaceChildren(...rows);
  }
  function update(p, scene) {
    sequence++;
    if (project !== p) {
      released = undefined;
      project = p;
      rules = [];
      products = [];
      references = [];
      first.field.replaceChildren();
      second.field.replaceChildren();
      relation.value = "constrain";
      distance.value = "0";
      say();
      choosing = first;
    }
    if (scene) {
      products = scene.products;
      rules = scene.constraints ?? [];
      references = scene.references ?? [];
    }
    if (!open()) return;
    features.clear();
    sizes.clear();
    for (const { name, feature } of references) {
      if (!features.has(name)) features.set(name, []);
      const available = features.get(name);
      if (!available.includes(feature)) available.push(feature);
    }
    for (const p of products)
      if (p.dimensions?.length) sizes.set(p.name, p.dimensions);
    populate();
    list();
    choose(choosing);
    explain();
    if (!fresh(p))
      say("Fix the current edit before adding a constraint.", true);
    else if (result.classList.contains("problem")) say();
  }
  toggle.onclick = () => {
    form.hidden = open();
    toggle.setAttribute("aria-pressed", String(open()));
    sequence++;
    if (open()) {
      // Start picking on open, but do not restart a cancelled pick on redraw.
      choosing ??= endpoints().find((side) => !side.field.value);
      update(current());
    } else {
      say();
      show({
        selected: [],
        pickReference: undefined,
        referenceFeatures: undefined,
        selectedReferences: [],
      });
    }
  };
  $("#close-rules").onclick = toggle.onclick;
  for (const side of [first, second]) side.button.onclick = () => choose(side);
  swap.onclick = () => {
    const a = read(first),
      b = read(second);
    first.field.value = b.name;
    second.field.value = a.name;
    fillFeatures(first, b.feature);
    fillFeatures(second, a.feature);
    changed();
  };
  form.oninput = (e) => {
    if (e.target === relation) {
      populate();
      if (pin()) fillFeatures(first);
    }
    for (const side of endpoints())
      if (e.target === side.field) fillFeatures(side);
    changed();
  };
  form.onsubmit = (event) => {
    event.preventDefault();
    const p = current();
    if (!fresh(p) || p !== project) return;
    try {
      const code = geometric(relation.value)
        ? relationship(
            read(first),
            read(second),
            relation.value,
            distance.valueAsNumber,
          )
        : expression(
            first.field.value,
            second.field.value,
            axis.value.toLowerCase(),
            relation.value,
            distance.valueAsNumber,
          );
      return addRule(p, code);
    } catch (e) {
      say(e.message, true);
    }
  };
  return {
    update,
    escape() {
      if (!open()) return false;
      if (choosing) {
        const { button } = choosing;
        choose(null);
        button.focus();
      } else {
        toggle.click();
        toggle.focus();
      }
      return true;
    },
    // Formatting (including on Save) is the only source rewrite we can
    // replay on the original step without discarding a user's later edits.
    formatted(p, file, previous, next, format) {
      if (!released || p !== project || released.sources[file] !== previous)
        return;
      if (released.step[file] !== undefined) {
        const formatted = format(released.step[file]);
        if (!formatted) return;
        released.step[file] = formatted;
      }
      released.sources[file] = next;
    },
    async measured({ first, second, distance, rule }) {
      const p = current();
      if (!fresh(p) || p !== project)
        return "Wait for the current edit to finish.";
      const edge = (r) => JSON.stringify([r?.name, r?.feature]);
      const ends = JSON.stringify([edge(first), edge(second)].sort());
      if (rule) {
        if (!rules.includes(rule))
          return "This constraint changed. Select the dimension again.";
        if (without(p.good, rule) === undefined) {
          goTo(rule.file, rule.line);
          return "Edit this constraint in Code to unlock it.";
        }
        let saved;
        const error = await check(p, async (attempt, sources) => {
          const { texts, attached } = await release(rule, sources, attempt);
          saved = {
            ends,
            sources: { ...sources, ...texts },
            line: rule.line,
            step: { [rule.file]: attached },
          };
          return texts;
        });
        if (!error && project === p) released = saved;
        return error;
      }
      const same =
        released?.ends === ends &&
        Object.keys(released.sources).length === Object.keys(p.good).length &&
        Object.entries(released.sources).every(
          ([file, text]) => p.good[file] === text,
        );
      return addRule(
        p,
        measuredRule(first, second, distance),
        true,
        same ? released : undefined,
      );
    },
    pick(product) {
      if (!open() || !choosing || !product) return false;
      if (product.anchor) pick({ name: product.anchor });
      else say("Choose a named product or a hosted opening.", true);
      return true;
    },
  };
}
