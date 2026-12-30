// Comments, strings and names are matched first, so their digits are skipped.
export const token =
  /#.*|"(?:[^"\\]|\\.)*"|[A-Za-z_]\w*|(\d+(?:\.\d+)?)((?:[A-Za-z]\w*)?)/g;

// The numbers and switches of a file: its lines such as `width = 11m`,
// `storeys = 20 in 4 .. 40` or `garage = true` that start at the margin.
const line =
  /^([A-Za-z_]\w*)[ \t]*=[ \t]*(?:(true|false)|(-?\d+(?:\.\d+)?)([A-Za-z]\w*(?:\/[A-Za-z]\w*)?)?(?:[ \t]+in[ \t]+(-?\d+(?:\.\d+)?)\4[ \t]*\.\.[ \t]*(-?\d+(?:\.\d+)?)\4)?)[ \t]*(?:#[ \t]*(.*?)[ \t]*)?\r?$/gm;

export function parameters(text) {
  return Array.from(text.matchAll(line), (m) => {
    const [all, name, state, digits, unit = "", low, high, note = ""] = m;
    const from = m.index + all.indexOf(state ?? digits, all.indexOf("=") + 1);
    const at = { name, note, from, to: from + (state ?? digits).length };
    if (state) return { ...at, on: state === "true" };
    const last = high ? all.indexOf(high, all.indexOf("..")) + m.index : from;
    return {
      ...at,
      digits,
      unit,
      value: Number(digits),
      // Where the number ends with its unit and limits.
      end: last + (high ?? digits).length + unit.length,
      limits: low && {
        low: Number(low),
        high: Number(high),
        lowDigits: low,
        highDigits: high,
      },
    };
  });
}

// 1, 2 or 5 times a power of ten, at most x.
function round(x) {
  const power = 10 ** Math.floor(Math.log10(x) + 1e-9);
  const n = x / power + 1e-9;
  return tidy((n >= 5 ? 5 : n >= 2 ? 2 : 1) * power);
}
const tidy = (x) => Number(x.toPrecision(12));

// The language has no exponent notation. Keep enough digits to read an
// existing bound back as the same number, including sub-mm² and mm³ limits.
const decimals = new Intl.NumberFormat("en-US", {
  useGrouping: false,
  maximumSignificantDigits: 17,
});
export const decimal = (x) => decimals.format(x === 0 ? 0 : x);

// Limits to start from for a number that has none: about half and twice of it.
export function limitsFor({ value, unit, digits }) {
  const size = Math.abs(value);
  if (!size) return { low: "0", high: digits.includes(".") ? "1.0" : "10" };
  // Counts, degrees and the like stay whole.
  const whole = !digits.includes(".") && !/^m[23]?$/.test(unit);
  const grid = Math.max(round(size / 10), whole ? 1 : 0);
  let low = tidy(Math.floor(size / 2 / grid + 1e-9) * grid);
  let high = tidy(Math.ceil((size * 2) / grid - 1e-9) * grid);
  if (unit === "deg" && size <= 90) high = Math.min(high, 90);
  if (value < 0) [low, high] = [-high, -low];
  // Without a unit, 2.0 has limits such as 1.0 .. 4.0.
  const text = (x) =>
    decimal(x) + (!unit && !whole && Number.isInteger(x) ? ".0" : "");
  return { low: text(low), high: text(high) };
}
