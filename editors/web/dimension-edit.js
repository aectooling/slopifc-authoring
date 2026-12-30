// The drawing is in millimetres, even when its source is in metres.
import { metres, written } from "./lengths.js";
import { snapped, steps } from "./snap.js";
import { typed } from "./typed.js";

// As on a drawing: in millimetres without a unit, to half of one.
export const inMm = (m) => String(Math.round(m * 2000) / 2);
// Decimal shorthand follows the scale of the selected dimension. On a
// 12 m span, 12.5 means metres. On a door, 99.5 still means millimetres.
function impliedMetres(text, now) {
  if (now > 0 && now < 0.1) return false;
  if (!/^[+-]?\d*[.,]\d+$/.test(text)) return false;
  const n = Math.abs(Number(text.replace(",", ".")));
  // Keep 9.9 and 10.1 in the same unit when extending a 9 m wall.
  // Large decimals such as 99.5 on a door remain drawing millimetres.
  return n < 10 || n <= 2 * now;
}
// What was typed for a part, in metres. 4.2 is metres, 4200 and 90 are not, nor
// is 9.5 for a part of a few centimetres.
export function lengthOf(text, now) {
  text = text.trim();
  if (impliedMetres(text, now)) text += "m";
  const digits = String(Number((now * 1000).toFixed(6)));
  const read = typed(text, { digits, value: Number(digits), unit: "mm" });
  return read === null ? null : Number(read) / 1000;
}

// Snap the measurement in the drawing, not the potentially scaled or
// reversed parameter which happens to drive it.
export function stepDimension(input, now, count) {
  const wanted = lengthOf(input, now);
  if (wanted === null || !Number.isFinite(wanted)) return;
  const value = wanted * 1000;
  const digits = snapped(
    {
      value,
      digits: String(Number(value.toFixed(6))),
      unit: "mm",
      least: 0,
      most: Infinity,
    },
    count,
  );
  // A bare decimal such as 1.5 on a large span is normally read in metres.
  return impliedMetres(digits, now) ? digits + "mm" : digits;
}

// Predict a single source edit. The compiler will check it before the
// editor makes any change, since a parameter can affect more than one part.
export function dimensionEdit(input, now, driver) {
  const { length } = driver.answer;

  const wanted = lengthOf(input, now);
  const summary = {
    wanted,
    reading:
      Number.isFinite(wanted) && wanted >= 0 && !/^\d+$/.test(input.trim())
        ? Number((wanted * 1000).toFixed(3)) + " mm"
        : undefined,
    name: /^line \d+ /.test(length.name)
      ? length.constrained
        ? "Constraint distance"
        : "Length"
      : length.name,
    file: length.file,
    row: length.row,
    before: length.text,
    step: steps.mm,
  };
  if (!Number.isFinite(wanted) || wanted < 0)
    return {
      ...summary,
      error: "Enter a length or sum, such as 1250, 1.25m, +100 or 8m/3.",
    };
  // Enter on the original label must never round a more precise source.
  if (input.trim() === inMm(now) || Math.abs(wanted - now) < 1e-7)
    return summary;
  // The number changes by as much as the part has to, at its own rate.
  const si = length.si + (wanted - now) / driver.grows;
  const { least, most, unit } = length;
  const value = si / metres("1", unit);
  // Compare in metres. A tiny Float32 discrepancy at the edge should
  // not turn an exact zero into a negative number in millimetres.
  const tolerance = 0.00005 / metres("1", unit);
  if (value < least - tolerance || value > most + tolerance) {
    // The field shows a measurement. Translate the source limit back into
    // that measurement, even when it moves twice as far or in reverse.
    const bound = value < least ? least : most;
    const nearest = now + (metres(bound, unit) - length.si) * driver.grows;
    return {
      ...summary,
      suggestion:
        length.bounded && Number.isFinite(nearest) && nearest >= 0
          ? Number((nearest * 1000).toFixed(3)) + "mm"
          : undefined,
      error: `${length.name} would be ${written(si, { unit, least: -Infinity, most: Infinity })}${unit}, ${
        value < least ? `under ${least}` : `over ${most}`
      }${unit}`,
    };
  }

  const digits = written(si, length, driver.grows);
  if (digits === length.digits) return summary;
  return {
    ...summary,
    after: digits + unit,
    changes: { from: length.from, to: length.to, insert: digits },
  };
}

// A finite probe estimates the rate locally. On a curved or inclined part
// the measured response across the actual edit is often more accurate.
// Keep the same driver and limits. A jump, a reversal or a stalled edit
// is not a reason to keep changing the source.
export function refineDimension(
  input,
  now,
  driver,
  candidate,
  actual,
  previous,
) {
  const { length } = driver.answer;
  const x = metres(candidate.changes.insert, length.unit);
  const from = previous ?? { x: length.si, actual: now };
  const residual = candidate.wanted - actual;
  const rate = (actual - from.actual) / (x - from.x);
  const correction = residual / rate;
  if (
    !Number.isFinite(correction) ||
    rate * driver.grows <= 0 ||
    Math.abs(correction) > Math.abs(x - length.si) * 0.2 ||
    Math.abs(residual) >= Math.abs(candidate.wanted - from.actual)
  )
    return;
  const grows = (candidate.wanted - now) / (x + correction - length.si);
  const next = dimensionEdit(input, now, { ...driver, grows });
  if (!next.changes || next.after === candidate.after) return;
  return { next, previous: { x, actual } };
}
