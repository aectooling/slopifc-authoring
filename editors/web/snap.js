import { decimal } from "./parameters.js";

// How far a dragged number goes at a time. One setting for the cards, the text
// and the model. A number lands on multiples of its step: 312mm goes to 315mm.
const defaults = { mm: 5, m: 0.05, deg: 1 };
export const steps = { ...defaults };

const places = (digits) => digits.split(".")[1]?.length ?? 0;
// A number without a step of its own goes by the last decimal that is written.
const stepOf = ({ unit, digits }) => steps[unit] ?? 10 ** -places(digits);

// The digits after `count` steps from a number, within `least` and `most`.
export function snapped(number, count) {
  const { digits, value, least, most } = number;
  if (!count) return digits;
  const step = stepOf(number);
  const near = value / step;
  const from = count > 0 ? Math.floor(near + 1e-6) : Math.ceil(near - 1e-6);
  const next = Math.min(most, Math.max(least, (from + count) * step));
  // A limit can lie between steps. Rounding it back to the step's precision
  // could put the written number outside the range or make the end unreachable.
  if (next === least || next === most) {
    const bound = decimal(next);
    if (places(bound) >= places(digits)) return bound;
  }
  const precision = Math.max(places(digits), number.unit === "m3" ? 9 : 6);
  let text = next.toFixed(Math.min(precision, 100));
  while (places(text) > places(digits) && text.endsWith("0"))
    text = text.slice(0, -1);
  text = text.replace(/\.$/, "");
  return Number(text) === 0 ? text.replace("-", "") : text;
}
// How far the mouse goes for one step. Limits are not too far apart to reach.
export function pixels(number) {
  const count = (number.most - number.least) / stepOf(number);
  return Number.isFinite(count) ? Math.min(16, Math.max(2, 400 / count)) : 8;
}
// Takes a setting as typed. Without a usable number it is the usual step again.
export function setStep(unit, text) {
  const step = Number(String(text ?? "").replace(",", "."));
  steps[unit] = step >= 0.001 && step <= 1000 ? step : defaults[unit];
}
