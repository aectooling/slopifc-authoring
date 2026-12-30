// What someone types for a number: 2.7, 2700mm, +100mm or 8/3.
const token =
  /\s*(?:(\d+\.?\d*|\.\d+)\s*([A-Za-z]\w*(?:\/[A-Za-z]\w*)?)?|([-+*/()]))\s*/y;
const metres = { mm: 0.001, cm: 0.01, m: 1 };
// The other units that come in more than one scale, as in zig/units.zig.
const scales = [
  { Pa: 1, kPa: 1e3, MPa: 1e6, GPa: 1e9 },
  { "kg/m3": 1, "g/cm3": 1e3 },
  { "J/kgK": 1, "kJ/kgK": 1e3 },
];
// What a unit measures, its scale, and its power: 2 for an area.
function measure(unit) {
  const [, length, power = 1] = /^(mm|cm|m)([23])?$/.exec(unit) ?? [];
  if (length) return { of: metres, scale: metres[length], power: +power };
  const of = scales.find((units) => Object.hasOwn(units, unit));
  return of && { of, scale: of[unit], power: 1 };
}

// The digits to write for `text`, or null if it cannot be read. `p` is the
// number it replaces, as parameters.js finds it. A plain number keeps the
// decimals that were typed. A sum is rounded, metres to the millimetre.
export function typed(text, { digits, value, unit, limits }) {
  text = text.trim().replaceAll(",", ".");
  // A minus in front takes away, unless the number may be negative itself.
  const takes = limits ? limits.low >= 0 : value > 0;
  // 900 or 4200 for a door in metres is millimetres, as on a drawing, and so is
  // +100 or -200. A length of 100 metres or more is only meant where there is a
  // long one already, or with its unit: 120m.
  if (unit === "m" && Math.abs(value) < 50 && /^[+-]?\s*\d{3,}$/.test(text))
    text += "mm";
  if (/^[+*/]/.test(text) || (takes && text.startsWith("-")))
    // Relative edits act on the measured value, including its dimension.
    // Otherwise "*2m2" silently treats an existing area as a scalar.
    text = digits + unit + text;
  const plain = text.match(
    /^(-?)0*(\d*)(?:\.(\d*))?\s*([A-Za-z]\w*(?:\/[A-Za-z]\w*)?)?$/,
  );
  if (plain && (plain[2] || plain[3] || /\d/.test(text))) {
    const [, sign, whole, part, own] = plain;
    if (!own || own === unit)
      return tidy(sign + (whole || "0") + (part ? "." + part : ""));
  }
  const parts = [];
  token.lastIndex = 0;
  while (token.lastIndex < text.length) {
    const found = token.exec(text);
    if (!found) return null;
    parts.push(found);
  }
  let i = 0;
  const is = (signs) => parts[i]?.[3] && signs.includes(parts[i][3]);
  // Work in the scale of the card. Track the power of a length so 2m * 3m
  // belongs on an area card and cannot silently replace a length.
  const target = unit ? measure(unit) : { of: metres, scale: 1, power: 1 };
  const power = target?.power ?? 1;
  const spatial = target?.of === metres;
  let places = power * 3;
  function one() {
    if (is("-")) {
      i++;
      const { n, size } = one();
      return { n: -n, size };
    }
    if (is("(")) {
      i++;
      const inner = sum();
      if (!is(")")) throw 0;
      i++;
      return inner;
    }
    const [, number, own] = parts[i++] ?? [];
    if (!number) throw 0;
    if (!own) return { n: Number(number), size: 0 };
    if (own === unit) return { n: Number(number), size: power };
    const source = measure(own);
    if (!source || source.of !== target?.of) throw 0;
    const by = source.scale / target.scale;
    // 5Pa on a card in GPa needs more decimals than a sum in GPa.
    if (!spatial) {
      const written = number.split(".")[1]?.length ?? 0;
      places = Math.max(places, written - Math.round(Math.log10(by)));
    }
    return { n: Number(number) * by ** source.power, size: source.power };
  }
  function product() {
    let left = one();
    while (is("*/")) {
      const times = parts[i++][3] === "*";
      const right = one();
      const size = left.size + (times ? right.size : -right.size);
      if (size < 0 || size > (spatial ? 3 : 1)) throw 0;
      left = {
        n: times ? left.n * right.n : left.n / right.n,
        size,
      };
    }
    return left;
  }
  function sum() {
    let left = product();
    while (is("+-")) {
      const plus = parts[i++][3] === "+";
      const right = product();
      if (left.size && right.size && left.size !== right.size) throw 0;
      left = {
        n: plus ? left.n + right.n : left.n - right.n,
        size: left.size || right.size,
      };
    }
    return left;
  }
  try {
    const { n, size } = sum();
    // A ratio of physical quantities is a scalar. A bare calculation such
    // as 8/3 still takes the unit of its card.
    if (parts.some((part) => part[2]) && size !== (unit ? power : 0))
      return null;
    if (i < parts.length || !Number.isFinite(n)) return null;
    const decimals = Math.max(places, digits.split(".")[1]?.length ?? 0);
    return tidy(n.toFixed(Math.min(decimals, 100)).replace(/\.?0+$/, ""));
  } catch {
    return null;
  }

  function tidy(result) {
    if (Number(result) === 0) result = result.replace("-", "");
    // 2.0 without a unit must not turn into the count 2.
    return unit || !digits.includes(".") || result.includes(".")
      ? result
      : result + ".0";
  }
}

// One step up or down in the last decimal that is written.
export function nudged({ digits, value }, count) {
  const decimals = digits.split(".")[1]?.length ?? 0;
  const text = (value + count * 10 ** -decimals).toFixed(decimals);
  return Number(text) === 0 ? text.replace("-", "") : text;
}
