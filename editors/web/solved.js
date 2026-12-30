// Results belong to a single compiled model. These are editor decorations,
// never extra source text, so saving, formatting and undo keep the real rule.
import { Decoration, EditorView, WidgetType } from "@codemirror/view";
import { StateEffect, StateField } from "@codemirror/state";
import { element } from "./dom.js";
import { parameters } from "./parameters.js";

const rounded = (n) => Number(n.toFixed(6));
const metres = (n) => rounded(n) + " m";
const sign = (n, i) => (n < 0 ? "− " : i ? "+ " : "");
const signed = (n, i) => sign(n, i) + rounded(Math.abs(n));

export function formula(calc) {
  return calc.rows.map(([, n], i) => signed(n, i)).join(" ");
}

// The solver points at either a literal or the declaration of a named gap.
// Select only the magnitude so typing preserves units and reverse direction.
export function distanceRange(doc, site) {
  if (!site || site.line < 1 || site.line > doc.lines) return;
  const row = doc.line(site.line);
  const param = site.column === 1 && parameters(row.text)[0];
  const offset = param?.digits
    ? param.from + Number(param.digits.startsWith("-"))
    : Array.from(row.text)
        .slice(0, site.column - 1)
        .join("").length;
  const literal = row.text.slice(offset).match(/^(\d+(?:\.\d+)?)(mm|m)\b/);
  if (!literal) return;
  const from = row.from + offset;
  return { from, to: from + literal[1].length, end: from + literal[0].length };
}

export function forFile(doc, file, results, preview, checked) {
  // A shared distance can preview changes to more than one binding.
  const changes = preview?.binding ? [preview, ...(preview.related ?? [])] : [];
  const identity = (c) =>
    JSON.stringify([c.opening, c.rule?.file, c.rule?.line]);
  const pending = new Map(changes.map((c) => [identity(c), c]));
  const list = results.map((calc) => {
    if (!pending.size) return calc;
    const id = identity(calc);
    const change = pending.get(id);
    pending.delete(id);
    return change ?? calc;
  });
  list.push(...pending.values());
  // A width or a margin can move another opening, even when the selected
  // dimension has no formula itself. Show the compiler's new measurements
  // while keeping every source link in the unedited document.
  const solved = new Map(checked?.map((c) => [c.opening, c]));
  const seen = new Map();
  return list.flatMap((calc) => {
    const { path, line } = calc.binding;
    if (path !== file || line < 1 || line > doc.lines) return [];
    const source = doc.line(line);
    const name = source.text.match(/^([A-Za-z_]\w*)\s*=(?!=)/)?.[1];
    if (!name) return [];
    const site = calc.rule?.distance_source;
    const distance = site?.path === file ? distanceRange(doc, site) : undefined;
    const next = calc.rule && solved.get(calc.opening);
    const changed =
      next &&
      (rounded(calc.result) !== rounded(next.result) ||
        formula(calc) !== formula(next));
    // Repeated instances can have the same solution at the same source
    // location. Keep distinct outcomes, source links and live previews.
    const shown = changed ? next : calc;
    const active = !!changed || changes.includes(calc);
    const signature = JSON.stringify([
      source.to,
      calc.rule?.file,
      calc.rule?.line,
      site,
      rounded(shown.result),
      shown.rows.map(([label, n]) => [label, rounded(n)]),
    ]);
    const draft = !!changed || (!!checked && changes.includes(calc));
    const previous = seen.get(signature);
    if (previous) {
      previous.openings.push(calc.opening);
      previous.active ||= active;
      previous.draft ||= draft;
      return [];
    }
    const row = {
      ...calc,
      openings: [calc.opening],
      ...(changed ? { result: next.result, rows: next.rows } : {}),
      name,
      at: source.to,
      distance,
      active,
      draft,
    };
    seen.set(signature, row);
    return [row];
  });
}

const key = (calc) => calc.name + " " + calc.opening;
const instances = (calc) =>
  calc.openings?.length > 1 ? ` · ${calc.openings.length} openings` : "";
const label = (calc) =>
  (calc.rule && !calc.draft ? "Solved " : "Preview ") +
  calc.name +
  " = " +
  metres(calc.result) +
  instances(calc);
const description = (calc) =>
  [
    label(calc),
    ...calc.rows.map(
      ([name, value], i) => name + "  " + signed(value, i) + " m",
    ),
    calc.note,
  ].join("\n");

export function resultButton(calc, open) {
  const button = element("button", {
    type: "button",
    className:
      "solved-value" +
      (calc.rule ? " locked" : "") +
      (calc.draft ? " draft" : "") +
      (calc.active ? " active" : ""),
    title: description(calc),
  });
  button.append(element("strong", { textContent: metres(calc.result) }));
  if (calc.openings?.length > 1)
    button.append(element("span", { textContent: instances(calc) }));
  button.setAttribute("aria-label", label(calc) + ". Show calculation");
  // A focused dimension clears its preview on blur. Keep the target in
  // the document until the click has reached it.
  button.onmousedown = (event) => event.preventDefault();
  button.onclick = () => open(calc);
  return button;
}

function gapTerm(calc, text, goTo) {
  const site = calc.rule?.distance_source;
  if (!site)
    return element("span", { className: "gap-term", textContent: text });
  const button = element("button", {
    className: "gap-term",
    textContent: text,
    type: "button",
    title: "Go to the gap in " + site.path + " · line " + site.line,
  });
  button.setAttribute(
    "aria-label",
    "Edit measured gap " + text + " · line " + site.line,
  );
  button.onmousedown = (event) => event.preventDefault();
  button.onclick = () => goTo(site.path, site.line, site.column, site);
  return button;
}

class Hint extends WidgetType {
  constructor(calc, expanded, toggle, goTo) {
    super();
    Object.assign(this, { calc, expanded, toggle, goTo });
  }
  toDOM() {
    const { calc, expanded, toggle } = this;
    const button = resultButton(calc, toggle);
    button.setAttribute("aria-expanded", String(expanded));
    const group = element("span", { className: "solved-inline" }, button);
    if (calc.rows.length) {
      const equation = element("span", { className: "solved-formula" }, " = ");
      for (const [i, [name, value]] of calc.rows.entries()) {
        if (i) equation.append(" ");
        const digits = String(rounded(Math.abs(value)));
        equation.append(
          sign(value, i),
          name === "Measured gap" ? gapTerm(calc, digits, this.goTo) : digits,
        );
      }
      group.append(equation);
    }
    return group;
  }
}

class Breakdown extends WidgetType {
  constructor(calc, goTo) {
    super();
    Object.assign(this, { calc, goTo });
  }
  toDOM() {
    const { calc, goTo } = this;
    const box = element("div", { className: "solved-detail" });
    const openings = calc.openings ?? [calc.opening];
    const names =
      openings.slice(0, 4).join(", ") +
      (openings.length > 4 ? ` and ${openings.length - 4} more` : "");
    box.append(element("div", { textContent: names + " · from wall start" }));
    for (const [i, [name, value]] of calc.rows.entries()) {
      box.append(
        element(
          "div",
          { className: name === "Measured gap" ? "measured" : "" },
          element("span", { textContent: name }),
          name === "Measured gap"
            ? gapTerm(calc, signed(value, i) + " m", goTo)
            : element("span", { textContent: signed(value, i) + " m" }),
        ),
      );
    }
    box.append(
      element(
        "strong",
        {},
        element("span", { textContent: calc.name }),
        element("span", { textContent: "= " + metres(calc.result) }),
      ),
    );
    const rule = calc.rule;
    if (rule) {
      const jump = element("button", {
        type: "button",
        textContent: rule.kind + " · line " + rule.line + " ↗",
        title: rule.file,
      });
      jump.onclick = () => goTo(rule.file, rule.line);
      box.append(jump);
    }
    return element("div", {}, box);
  }
}

const setHints = StateEffect.define();
export const solvedHints = StateField.define({
  create: () => ({ marks: Decoration.none }),
  update(value, tr) {
    for (const e of tr.effects) if (e.is(setHints)) return e.value;
    // Hide old measurements on the first keystroke, but keep the user's
    // choice of expanded calculation while the new model is built.
    return tr.docChanged
      ? { expanded: value.expanded, marks: Decoration.none }
      : value;
  },
  provide: (field) =>
    EditorView.decorations.from(field, (state) => state.marks),
});

export function showHints(view, list, goTo, selected) {
  const doc = view.state.doc;
  function update(expanded) {
    if (view.state.doc !== doc) return;
    const marks = [];
    const gaps = new Set();
    for (const calc of list) {
      if (calc.distance && !gaps.has(calc.distance.from)) {
        const { from, end } = calc.distance;
        gaps.add(from);
        marks.push(
          Decoration.mark({ class: "measured-source" }).range(from, end),
        );
      }
      const open = key(calc) === expanded;
      const toggle = () => update(open ? undefined : key(calc));
      marks.push(
        Decoration.widget({
          side: 1,
          widget: new Hint(calc, open, toggle, goTo),
        }).range(calc.at),
      );
      if (open)
        marks.push(
          Decoration.widget({
            block: true,
            side: 1,
            widget: new Breakdown(calc, goTo),
          }).range(calc.at),
        );
    }
    view.dispatch({
      effects: setHints.of({ marks: Decoration.set(marks, true), expanded }),
    });
  }
  update(selected ? key(selected) : view.state.field(solvedHints).expanded);
}
