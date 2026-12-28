// The lengths and angles written in the text of a project: where they are, how
// to write another one in their place, and which to try first for an object.
import { parameters } from "./parameters.js";

// Comments, strings and names are matched first, so their digits are skipped.
const token = /#.*|"(?:[^"\\]|\\.)*"|[A-Za-z_]\w*|(\d+(?:\.\d+)?)([A-Za-z]*)/g;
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
  const limited = parameters(text).filter((p) => p.limits);
  const found = [];
  for (const m of text.matchAll(token)) {
    const [, digits, unit] = m;
    if (!digits || !(unit in nudges)) continue;
    const from = m.index,
      to = from + digits.length;
    const line = text.lastIndexOf("\n", from) + 1;
    const end = text.indexOf("\n", from);
    const own = limited.find((p) => p.from >= line && p.from <= from);
    // The limits themselves are not lengths of the model.
    if (own && own.from !== from && own.from + 1 !== from) continue;
    const limits = own?.from === from ? own.limits : null;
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
      least: limits?.low ?? 0,
      most: limits?.high ?? Infinity,
      index: found.length,
      row,
      column: Array.from(text.slice(line, from)).length + 1,
      statement,
      // How to call it in a few words: its name, or the line it is on.
      name:
        alone && statement?.from === line
          ? statement.name
          : `${statement?.name ?? "line " + row} ${digits}${unit}`,
      // What follows it on its line. With the place, this tells it from others.
      rest: text.slice(to, end < 0 ? text.length : end),
    });
  }
  return found;
}

export const metres = (digits, unit) => Number(digits) * units[unit];
export const put = (text, { from, to }, digits) =>
  text.slice(0, from) + digits + text.slice(to);
// The text with one number a little larger, or with `back` a little smaller.
// `by` says by how much, in metres for a length.
export function nudged(text, length, back = false) {
  const step = nudges[length.unit] * (back ? -1 : 1);
  const value = length.value + step;
  if (value < length.least || value > length.most) return null;
  return {
    text: put(text, length, tidy(value, 6)),
    by: step * (units[length.unit] ?? 1),
  };
}

// A length in metres as its number in the text, to a tenth of a millimetre.
export function written(si, { unit, least, most }) {
  const value = Math.min(most, Math.max(least, si / units[unit]));
  return tidy(value, unit === "m" ? 4 : 1);
}
// 1, 2 or 5 times a power of ten, nearest to x. For the step of a drag.
export function round(x) {
  const power = 10 ** Math.floor(Math.log10(x));
  const n = x / power;
  return (n < 1.5 ? 1 : n < 3.5 ? 2 : n < 7.5 ? 5 : 10) * power;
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
