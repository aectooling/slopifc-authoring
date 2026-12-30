// The lengths and angles written in the text of a project: where they are, how
// to write another one in their place, and which to try first for an object.
import { parameters, token } from "./parameters.js";

// In metres. An angle has no length, and is tried only to see what it sets.
const units = { m: 1, mm: 0.001 };
// How far a number is moved to see what follows, in its own unit.
const nudges = { m: 0.01, mm: 10, deg: 0.1 };
const tidy = (x, places) =>
  x
    .toFixed(places)
    .replace(/(\.\d*?)0+$/, "$1")
    .replace(/\.$/, "");

// Each statement that starts at the margin, with the names it uses.
function statements(file, text) {
  const starts = Array.from(
    text.matchAll(/^(?!end\b)[A-Za-z_(["\d-]/gm),
    (m) => m.index,
  );
  return starts.map((from, i) => {
    const to = starts[i + 1] ?? text.length;
    const code = text.slice(from, to);
    const [, name] = code.match(/^([A-Za-z_]\w*)[ \t]*=(?!=)/) ?? [];
    const words = new Set();
    for (const m of code.matchAll(token))
      if (!m[1] && /^[A-Za-z_]/.test(m[0])) words.add(m[0]);
    return { file, from, to, name, words };
  });
}

// `si` is the length in metres. `least` and `most` are its written limits.
export function lengthsIn(file, text, parts = statements(file, text)) {
  const lines = parameters(text).filter((p) => p.digits);
  const found = [];
  let previous;
  for (const m of text.matchAll(token)) {
    if (m[0].startsWith("#")) continue;
    const before = previous;
    previous = m;
    const [, positive, unit] = m;
    if (!positive || !(unit in nudges)) continue;
    const to = m.index + positive.length;
    const line = text.lastIndexOf("\n", m.index) + 1;
    const own = lines.find((p) => p.from >= line && p.from <= m.index);
    // The limits themselves are not lengths of the model.
    if (own && own.to !== to) continue;
    // Directed distances can cross zero, including when the solver must
    // probe in the negative direction to separate touching jambs. Keep a
    // subtraction sign in an expression out of the replacement range.
    const directed =
      before &&
      /^(distance|offset)$/.test(before[0]) &&
      /^\s*:\s*(-?)$/.exec(
        text
          .slice(before.index + before[0].length, m.index)
          .replace(/#.*/g, ""),
      );
    const negative =
      /(^|[-+*/=<>(,:[{]|\b(?:and|or|not|if|then|else))\s*-$/.test(
        text.slice(line, m.index),
      );
    const from = own?.from ?? m.index - Number(negative),
      digits = text.slice(from, to);
    const {
      low: least = directed || negative || (own && own.value <= 0)
        ? -Infinity
        : 0,
      high: most = Infinity,
    } = own?.limits ?? {};
    const statement = parts.findLast((s) => s.from <= from);
    const alone = /^[A-Za-z_]\w*[ \t]*=[ \t]*$/.test(text.slice(line, from));
    const row = text.slice(0, from).split("\n").length;
    found.push({
      file,
      from,
      to,
      digits,
      unit,
      text: digits + unit,
      value: Number(digits),
      si: Number(digits) * (units[unit] ?? NaN),
      least,
      most,
      bounded: !!own?.limits,
      index: found.length,
      row,
      column: Array.from(text.slice(line, from)).length + 1,
      statement,
      offset: /[\w)]\s*[-+]\s*$/.test(text.slice(line, from)),
      // How to call it in a few words: its name, or the line it is on.
      name:
        alone && statement?.from === line
          ? statement.name
          : `${statement?.name ?? "line " + row} ${digits}${unit}`,
    });
  }
  return found;
}

export const metres = (digits, unit) => Number(digits) * units[unit];
export const put = (text, { from, to }, digits) =>
  text.slice(0, from) + digits + text.slice(to);
// The text with one number a little larger, or with `back` a little smaller.
// `by` says by how much, in metres for a length. Limits can leave less room.
export function nudged(text, length, back = false, cap = Infinity) {
  const { value, least, most, unit } = length;
  const amount = Math.min(nudges[unit], cap / (units[unit] ?? 1));
  const step = Math.min(amount, back ? value - least : most - value);
  if (step < amount / 10 - 1e-9 || step < 1e-6) return null;
  const by = back ? -step : step;
  return {
    text: put(text, length, tidy(value + by, 6)),
    by: by * (units[unit] ?? 1),
  };
}

// Round the measurement to a tenth of a millimetre. If a length is repeated,
// keep enough digits that the rounding error across all the bays still fits.
export function written(si, { unit, least, most }, rate = 1) {
  let places = unit === "m" ? 4 : 1;
  let digits = tidy(si / units[unit], places);
  while (
    Math.abs(rate) > 1 &&
    places < 9 &&
    Math.abs((Number(digits) * units[unit] - si) * rate) > 0.000050001
  )
    digits = tidy(si / units[unit], ++places);
  // A limit can have more decimals.
  const value = Math.min(most, Math.max(least, Number(digits)));
  return value === Number(digits) ? digits.replace(/^-0$/, "0") : String(value);
}

// The numbers of a project, those nearest in the code first. `places` are where
// the object was made, as { path, line, column }. Near is: in the same
// statement, then in a statement that names it or that it names, and so on.
export function ordered(sources, places) {
  const files = Object.entries(sources).map(([file, text]) => {
    const parts = statements(file, text);
    return { file, parts, lengths: lengthsIn(file, text, parts) };
  });
  const offsets = places
    .filter((p) => p && sources[p.path] !== undefined)
    .map(({ path, line, column }) => {
      const rows = sources[path].split("\n");
      const before = rows.slice(0, line - 1).join("\n").length + (line > 1);
      const inRow = Array.from(rows[line - 1] ?? "").slice(0, column - 1);
      return { file: path, at: before + inRow.join("").length };
    });
  const here = (file) => offsets.filter((o) => o.file === file);
  const all = files.flatMap((f) => f.parts);
  const steps = new Map(); // from a statement to how far it is
  let front = all.filter((s) =>
    here(s.file).some((o) => o.at >= s.from && o.at < s.to),
  );
  const names = (a, b) => a.name && b.words.has(a.name);
  for (let far = 0; front.length; far++) {
    for (const s of front) steps.set(s, far);
    front = all.filter(
      (s) => !steps.has(s) && front.some((f) => names(s, f) || names(f, s)),
    );
  }
  const gap = (l) =>
    Math.min(Infinity, ...here(l.file).map((o) => Math.abs(o.at - l.from)));
  return files
    .flatMap((f) => f.lengths)
    .map((l) => ({ l, far: steps.get(l.statement) ?? Infinity, gap: gap(l) }))
    .sort((a, b) => a.far - b.far || a.gap - b.gap)
    .map(({ l }) => l);
}
