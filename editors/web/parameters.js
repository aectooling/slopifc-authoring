// The numbers and switches of a file: its lines such as `width = 11m`,
// `storeys = 20 in 4 .. 40` or `garage = true` that start at the margin.
const line =
  /^([A-Za-z_]\w*)[ \t]*=[ \t]*(?:(true|false)|(-?\d+(?:\.\d+)?)([A-Za-z][\w/]*)?(?:[ \t]+in[ \t]+(-?\d+(?:\.\d+)?)\4[ \t]*\.\.[ \t]*(-?\d+(?:\.\d+)?)\4)?)[ \t]*(?:#[ \t]*(.*?)[ \t]*)?\r?$/gm;
const decimalsOf = (digits) => digits.split(".")[1]?.length ?? 0;

export function parameters(text) {
  return Array.from(text.matchAll(line), (m) => {
    const [all, name, state, digits, unit = "", low, high, note = ""] = m;
    const from = m.index + all.indexOf(state ?? digits, all.indexOf("=") + 1);
    const at = { name, note, from, to: from + (state ?? digits).length };
    if (state) return { ...at, on: state === "true" };
    return {
      ...at,
      digits,
      unit,
      value: Number(digits),
      decimals: Math.max(...[digits, low ?? "", high ?? ""].map(decimalsOf)),
      limits: low && { low: Number(low), high: Number(high) },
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
const fits = (x, step) => Math.abs(x / step - Math.round(x / step)) < 1e-6;

// The ends and the step of a slider. Without written limits it goes from half
// the number to twice the number.
export function rangeOf({ value, unit, decimals, limits }) {
  // Lengths in metres are divided. Counts, degrees and the like stay whole.
  const whole = decimals === 0 && unit !== "m";
  let { low, high } = limits ?? {};
  if (!limits) {
    const size = Math.abs(value);
    const grid = size && Math.max(round(size / 10), whole ? 1 : 0);
    low = tidy(Math.floor(size / 2 / grid + 1e-9) * grid);
    high = tidy(Math.ceil((size * 2) / grid - 1e-9) * grid);
    if (unit === "deg" && size <= 90) high = Math.min(high, 90);
    if (!size) [low, high] = [0, { mm: 100, m: 1 }[unit] ?? (whole ? 10 : 1)];
    if (value < 0) [low, high] = [-high, -low];
  }
  let step = round((high - low) / 50);
  if (whole) step = unit ? Math.max(1, step) : 1;
  if (![value - low, high - low].every((x) => fits(x, step)))
    step = Math.min(step, 10 ** -decimals);
  return { low, high, step };
}
// A number as the slider writes it. One with decimals and no unit keeps one, so
// that 2.0 does not turn into the count 2.
export function written(value, { step }, { unit, decimals }) {
  const places = Math.max(decimals, Math.ceil(-Math.log10(step) - 1e-9), 0);
  const text = value.toFixed(places);
  if (!text.includes(".")) return Number(text) === 0 ? "0" : text;
  const short = text.replace(/\.?0+$/, "").replace(/^-0$/, "0");
  return unit || short.includes(".") ? short : short + ".0";
}
