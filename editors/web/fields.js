// The numbers of a file as boxes to type in, with their limits on both sides,
// and its true/false as switches. They write into the text of the editor and
// read back from it, so the text stays the only source, with its undo history,
// its save and its errors.
import { isolateHistory } from "@codemirror/commands";
import { element } from "./dom.js";
import { grab } from "./numbers.js";
import { limitsFor, parameters } from "./parameters.js";
import { nudged, typed } from "./typed.js";

// Replaces a part of the text, as one step to undo.
const write = (view, from, to, insert) =>
  view.dispatch({
    changes: { from, to, insert },
    selection: { anchor: from },
    annotations: isolateHistory.of("full"),
    userEvent: "drag",
  });

// `tried` has the numbers that were in this box before, the latest first.
function box(view, getParameter, tried) {
  const part = element("i"),
    bar = element("span", { className: "bar" }, part);
  const before = element("span", { className: "tried" });
  const dash = element("span", { textContent: "–" });
  const message = element("div", { className: "msg" });
  const inputOf = (what) => {
    const input = element("input", { spellcheck: false, autocomplete: "off" });
    input.ariaLabel = getParameter().name + (what ? ", " + what : "");
    input.inputMode = "text";
    return input;
  };
  const value = inputOf(""),
    ends = { low: inputOf("least"), high: inputOf("most") };
  const inputs = [value, ends.low, ends.high];
  ends.low.placeholder = "+min";
  ends.high.placeholder = "+max";

  const say = (...content) => message.replaceChildren(...content);
  const textOf = (input, p) =>
    input === value
      ? p.digits
      : (p.limits?.[input === ends.low ? "lowDigits" : "highDigits"] ?? "");
  // A box is as wide as what is in it, so the unit stands right behind.
  const fit = (input) => {
    const { length } = input.value || input.placeholder;
    input.style.width = `calc(${Math.max(length, 1)}ch + 2px)`;
  };
  function show(p) {
    for (const input of inputs) {
      if (input.value !== textOf(input, p)) {
        input.value = textOf(input, p);
        if (input === document.activeElement) input.select();
      }
      fit(input);
    }
    const { low, high } = p.limits ?? {};
    const at = (p.value - low) / (high - low);
    part.style.width = Math.min(Math.max(at, 0), 1) * 100 + "%";
    bar.hidden = !p.limits;
    dash.hidden = !p.limits;
    say();
    chips(p);
  }
  function chips(p) {
    const within = tried.filter(
      (digits) =>
        Number(digits) !== p.value &&
        !(Number(digits) < p.limits?.low || Number(digits) > p.limits?.high),
    );
    before.replaceChildren(
      ...within
        .slice(0, 3)
        .reverse()
        .map((digits) =>
          element("button", {
            textContent: digits,
            title: "Back to " + digits + p.unit,
            onclick: () => put(digits),
          }),
        ),
    );
  }
  const limitsText = ({ unit }, low, high) =>
    ` in ${low}${unit} .. ${high}${unit}`;

  // Keeps the number that `digits` takes the place of.
  function leave(was, digits) {
    if (was === digits) return;
    const others = tried.filter(
      (t) => Number(t) !== Number(was) && Number(t) !== Number(digits),
    );
    tried.splice(0, tried.length, was, ...others.slice(0, 7));
  }
  function put(digits, limits) {
    const p = getParameter();
    leave(p.digits, digits);
    const { state } = view();
    limits ??= state.sliceDoc(p.to + p.unit.length, p.end);
    const text = digits + p.unit + limits;
    if (text !== state.sliceDoc(p.from, p.end))
      write(view(), p.from, p.end, text);
  }
  function setValue(digits) {
    const p = getParameter();
    const { lowDigits, highDigits, low, high } = p.limits ?? {};
    const under = Number(digits) < low,
      over = Number(digits) > high;
    if (!under && !over) return put(digits);
    const allow = () =>
      put(
        digits,
        limitsText(p, under ? digits : lowDigits, over ? digits : highDigits),
      );
    say(
      `${digits}${p.unit} is ${under ? "under" : "over"} ${under ? lowDigits : highDigits}${p.unit}`,
      element("button", {
        textContent: "Allow it",
        // Before the box loses the keyboard and takes the number back.
        onpointerdown: (e) => e.preventDefault(),
        onclick: allow,
      }),
    );
    return false;
  }
  function setEnd(input, digits) {
    const p = getParameter();
    const { limits, unit } = p;
    const other = limits
      ? { low: limits.lowDigits, high: limits.highDigits }
      : limitsFor(p);
    const { low, high } = {
      ...other,
      [input === ends.low ? "low" : "high"]: digits,
    };
    if (Number(low) > p.value || Number(high) < p.value || +low >= +high) {
      say(`${p.digits}${unit} has to stay between min and max`);
      return false;
    }
    put(p.digits, limitsText(p, low, high));
  }
  // Takes what is in the box. False if it stays there to be corrected.
  function take(input) {
    const p = getParameter();
    const was = textOf(input, p);
    // Tabbing through unchanged limits must leave "Allow it" in the tab order.
    if (input.value.trim() === was) return;
    if (input !== value && !input.value.trim()) return put(p.digits, "");
    const base =
      input === value
        ? p
        : // A limit may be negative, so a minus there never takes away.
          {
            ...p,
            digits: was || p.digits,
            value: Number(was || p.digits),
            limits: { low: -Infinity },
          };
    const digits = typed(input.value, base);
    if (digits === null) {
      say("Type a number or a sum, such as ", `2${p.unit}, +1${p.unit} or 8/3`);
      return false;
    }
    if (digits === was) return show(p);
    return input === value ? setValue(digits) : setEnd(input, digits);
  }
  function pending() {
    const p = getParameter();
    return inputs
      .filter((input) => input.value.trim() !== textOf(input, p))
      .map((input) => ({ input, take, message }));
  }
  for (const input of inputs) {
    input.onfocus = () => input.select();
    // A click selects all of it, also when the keyboard is there already.
    input.onmousedown = (e) => {
      if (input.value !== textOf(input, getParameter())) return;
      e.preventDefault();
      input.focus();
      input.select();
    };
    // While a sum is typed, its result stands beside the box.
    input.oninput = () => {
      fit(input);
      say();
      const p = getParameter();
      if (input !== value) return;
      const result = typed(input.value, p);
      if (!result || result === input.value.trim()) return chips(p);
      before.replaceChildren("= " + result + p.unit);
    };
    input.onblur = () => take(input);
    input.onkeydown = (e) => {
      const p = getParameter();
      const undoes = (e.ctrlKey || e.metaKey) && /^[zy]$/i.test(e.key);
      if (undoes && input.value !== textOf(input, p)) e.stopPropagation();
      if (e.key === "Enter") {
        if (take(input) !== false) input.select();
      } else if (e.key === "Escape") {
        e.preventDefault(); // the object on the model stays selected
        show(p);
        input.select();
      } else if (input === value && /^Arrow(Up|Down)$/.test(e.key)) {
        e.preventDefault();
        const digits = typed(input.value, p) ?? p.digits;
        const count = (e.key === "ArrowUp" ? 1 : -1) * (e.shiftKey ? 10 : 1);
        const next = nudged({ digits, value: Number(digits) }, count);
        if (!(Number(next) < p.limits?.low || Number(next) > p.limits?.high))
          view().dispatch({
            changes: { from: p.from, to: p.to, insert: next },
            userEvent: "drag",
          });
        input.select();
      }
    };
  }
  // Drag the card left and right, unless something is being typed on it.
  function hold(e) {
    // What is typed on another card goes into the text first, and moves this one.
    if (document.activeElement !== value) document.activeElement?.blur();
    const p = getParameter();
    if (e.button !== 0 || value.value !== p.digits) return;
    const { low: least = -Infinity, high: most = Infinity } = p.limits ?? {};
    const end = () => {
      leave(p.digits, getParameter().digits);
      show(getParameter());
    };
    grab(view(), e, { ...p, least, most }, { start: () => value.focus(), end });
  }
  return {
    show,
    pending,
    hold,
    input: value,
    beside: before,
    parts: [
      element(
        "div",
        {},
        element("span", { className: "value" }, value, getParameter().unit),
        element("span", { className: "ends" }, ends.low, dash, ends.high),
      ),
      message,
      bar,
    ],
  };
}
function toggle(view, getParameter) {
  const input = element("button", { type: "button" });
  input.setAttribute("role", "switch");
  input.onclick = () => {
    const { from, to, on } = getParameter();
    write(view(), from, to, String(!on));
  };
  return {
    show: ({ on }) => input.setAttribute("aria-checked", on),
    input,
    parts: [input],
  };
}

// Fills `parent` with one card for each parameter of the text in the editor.
// `used` is called when another card is.
export function fields(parent, view, used) {
  let cards = [],
    found = [],
    place,
    over, // the card under the mouse
    inside; // the one with the keyboard
  const tried = new Map(); // for each number, by its place and name
  const keyOf = (p) => p.name + ("on" in p ? "?" : p.unit) + p.note;
  const triedIn = (key) => {
    if (!tried.has(key)) tried.set(key, []);
    return tried.get(key);
  };
  // `at` names the file, also among other projects.
  function update(at) {
    found = parameters(view().state.doc.toString());
    const same =
      at === place &&
      cards.length === found.length &&
      cards.every((card, i) => card.key === keyOf(found[i]));
    if (!same) {
      over = inside = undefined;
      place = at;
      cards = found.map((p, i) => {
        const get = () => found[i];
        const control =
          "on" in p
            ? toggle(view, get)
            : box(view, get, triedIn(at + " " + keyOf(p)));
        const id = "p-" + i;
        control.input.id = id;
        const label = element("label", { htmlFor: id, textContent: p.name });
        if (p.note)
          label.append(" ", element("small", { textContent: p.note }));
        label.title = label.textContent;
        const top = element("div", {}, label, control.beside ?? "");
        const dom = element("div", { className: "card" }, top);
        dom.onpointerdown = (e) => {
          if (!e.target.closest("button, .ends input:focus")) control.hold?.(e);
        };
        dom.onpointerenter = () => {
          over = i;
          used();
        };
        dom.onpointerleave = () => {
          over = undefined;
          used();
        };
        dom.onfocusin = () => {
          inside = i;
          used();
        };
        dom.onfocusout = () => {
          inside = undefined;
          used();
        };
        // A click beside the boxes is one in the number.
        dom.onmousedown = (e) => {
          if (e.target.closest("input, button, label")) return;
          e.preventDefault();
          control.input.focus();
        };
        dom.append(...control.parts);
        return {
          key: keyOf(p),
          show: control.show,
          pending: control.pending,
          dom,
        };
      });
      parent.replaceChildren(...cards.map((card) => card.dom));
      parent.scrollTop = 0;
    }
    cards.forEach((card, i) => card.show(found[i]));
    return found.length;
  }
  // The build error under the card at that place in the text, or else on top.
  function error(dom, at) {
    parent.querySelector(".err")?.remove();
    if (!dom) return;
    const i = found.findIndex((p) => at >= p.from && at <= p.end);
    if (i < 0) parent.prepend(dom);
    else cards[i].dom.after(dom);
    dom.scrollIntoView({ block: "nearest" });
  }
  // Where the number of the used card is in the text.
  function at() {
    const p = found[over ?? inside];
    return p?.digits && p.from + p.digits.startsWith("-");
  }
  // Marks the card of the number at a place in the text, or none.
  function light(at, scroll) {
    found.forEach((p, i) => {
      const lit = at >= p.from && at <= p.to;
      cards[i].dom.classList.toggle("lit", lit);
      if (lit && scroll) cards[i].dom.scrollIntoView({ block: "nearest" });
    });
  }
  // The editable input is still the fallback if the lock is removed.
  function solved(list, button) {
    for (const card of cards) {
      card.dom
        .querySelectorAll(".solved-value")
        .forEach((node) => node.remove());
      card.dom.classList.remove("has-solution");
    }
    for (const result of list) {
      const i = found.findIndex((p) => p.name === result.name && p.digits);
      if (i < 0) continue;
      const card = cards[i].dom;
      card.classList.add("has-solution");
      card.append(button(result));
    }
  }
  // A box still changed after blur failed validation. Check it before a
  // successful edit elsewhere redraws the cards and hides the rejected text.
  function commit(rejection = "Not saved. ") {
    const edits = cards.flatMap((card) => card.pending?.() ?? []);
    if (!edits.length) return true;
    const { input, take, message } =
      edits.find((edit) => edit.input !== document.activeElement) ?? edits[0];
    if (take(input) !== false) return true;
    // Moving focus would apply a second unfinished edit on blur.
    if (edits.length === 1) input.focus();
    message.prepend(rejection);
    return false;
  }
  return { update, error, at, light, solved, commit };
}
