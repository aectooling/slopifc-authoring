// The numbers of a file as sliders and its true/false as switches. They write
// into the text of the editor and read back from it, so the text stays the only
// source, with its undo history, its save and its errors.
import { isolateHistory } from "@codemirror/commands";
import { hold } from "./numbers.js";
import { parameters, rangeOf, written } from "./parameters.js";

const element = (tag, props = {}, ...children) => {
  const dom = Object.assign(document.createElement(tag), props);
  dom.append(...children);
  return dom;
};

function slider(view, getParameter) {
  const value = element("output");
  const ends = [element("span"), element("span")];
  const input = element("input", { type: "range", className: "slider" });
  let range, held;
  function show(p) {
    // The ends stay where they are while the number is between them.
    const within = range && p.value >= range.low && p.value <= range.high;
    const steps = (p.value - range?.low) / range?.step;
    const fits = Math.abs(steps - Math.round(steps)) < 1e-6;
    if (!held && (p.limits || !within || !fits)) setRange(p);
    input.value = p.value;
    value.textContent = p.digits + p.unit;
    const part = (p.value - range.low) / (range.high - range.low);
    input.style.setProperty("--at", part * 100 + "%");
  }
  function setRange(p) {
    range = rangeOf(p);
    Object.assign(input, {
      min: range.low,
      max: range.high,
      step: range.step,
    });
    ends[0].textContent = range.low + p.unit;
    ends[1].textContent = range.high + p.unit;
  }
  input.oninput = () => {
    const p = getParameter();
    if (!held) {
      held = { p, ...hold(view(), p.from, p.digits) };
      view().dispatch({ selection: { anchor: p.to } });
    }
    held.put(written(input.valueAsNumber, range, held.p));
  };
  input.onchange = () => {
    if (!held) return;
    held.end();
    held = null;
    const p = getParameter();
    // Let go at the end of a guessed range, and it moves on from there.
    if (!p.limits && (p.value === range.low || p.value === range.high)) {
      setRange(p);
      show(p);
    }
  };
  return {
    show,
    input,
    parts: [value, input, element("div", { className: "ends" }, ...ends)],
  };
}
function toggle(view, getParameter) {
  const input = element("button", { type: "button" });
  input.setAttribute("role", "switch");
  input.onclick = () => {
    const { from, to, on } = getParameter();
    view().dispatch({
      changes: { from, to, insert: String(!on) },
      selection: { anchor: from },
      annotations: isolateHistory.of("full"),
      userEvent: "drag",
    });
  };
  return {
    show: ({ on }) => input.setAttribute("aria-checked", on),
    input,
    parts: [input],
  };
}

// Fills `parent` with one row for each parameter of the text in the editor.
export function sliders(parent, view) {
  let rows = [],
    found = [],
    file;
  const keyOf = (p) => p.name + ("on" in p ? "?" : p.unit) + p.note;
  function update(name) {
    found = parameters(view().state.doc.toString());
    const same =
      name === file &&
      rows.length === found.length &&
      rows.every((row, i) => row.key === keyOf(found[i]));
    if (!same) {
      file = name;
      rows = found.map((p, i) => {
        const control = ("on" in p ? toggle : slider)(view, () => found[i]);
        const id = "p-" + i;
        control.input.id = id;
        const label = element("label", { htmlFor: id, textContent: p.name });
        if (p.note)
          label.append(" ", element("small", { textContent: p.note }));
        const dom = element("div", { className: "row" }, label);
        dom.append(...control.parts);
        return { key: keyOf(p), show: control.show, dom };
      });
      parent.replaceChildren(...rows.map((row) => row.dom));
      parent.scrollTop = 0;
    }
    rows.forEach((row, i) => row.show(found[i]));
    return found.length;
  }
  // The build error under the row at that place in the text, or else on top.
  function error(dom, at) {
    parent.querySelector(".err")?.remove();
    if (!dom) return;
    const i = found.findIndex((p) => at >= p.from && at <= p.to);
    if (i < 0) parent.prepend(dom);
    else rows[i].dom.after(dom);
    dom.scrollIntoView({ block: "nearest" });
  }
  // How to write limits for the slider in this row, if it has none.
  function hint(row) {
    const p = found[rows.findIndex(({ dom }) => dom === row)];
    if (!p || "on" in p || p.limits) return "";
    const { low, high } = rangeOf(p);
    return `${p.name} = ${p.digits}${p.unit} in ${low}${p.unit} .. ${high}${p.unit}  sets limits`;
  }
  return { update, error, hint };
}
