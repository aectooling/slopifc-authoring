// What someone types for a number: 2.7, 2700mm, +100mm or 8/3.
const token =
  /\s*(?:(\d+\.?\d*|\.\d+)\s*([A-Za-z]\w*(?:\/[A-Za-z]\w*)?)?|([-+*/()]))\s*/y;
const metres = { mm: 0.001, cm: 0.01, m: 1 };
const factor = (from, to) =>
  !from || from === to ? 1 : metres[from] / metres[to] || null;

// The digits to write for `text`, or null if it cannot be read. `p` is the
// number it replaces, as parameters.js finds it. A plain number keeps the
// decimals that were typed. A sum is rounded, metres to the millimetre.
export function typed(text, { digits, value, unit, limits }) {
  text = text.trim().replaceAll(",", ".");
  // A minus in front takes away, unless the number may be negative itself.
  const takes = limits ? limits.low >= 0 : value > 0;
  if (/^[+*/]/.test(text) || (takes && text.startsWith("-")))
    text = digits + text;
  // 900 or 4200 for a door in metres is millimetres, as on a drawing. A length
  // of 100 metres or more is only meant where there is a long one already, or
  // with its unit: 120m.
  if (unit === "m" && Math.abs(value) < 50 && /^-?\d{3,}$/.test(text))
    text += "mm";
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
  // Each part has a value `n`, and `size` if it was typed with a unit.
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
    const by = factor(own, unit);
    if (!number || by === null) throw 0;
    return { n: Number(number) * by, size: !!own };
  }
  function product() {
    let left = one();
    while (is("*/")) {
      const times = parts[i++][3] === "*";
      const right = one();
      if (right.size && (left.size || !times)) throw 0;
      left = {
        n: times ? left.n * right.n : left.n / right.n,
        size: left.size || right.size,
      };
    }
    return left;
  }
  function sum() {
    let left = product();
    while (is("+-")) {
      const plus = parts[i++][3] === "+";
      const right = product();
      left = {
        n: plus ? left.n + right.n : left.n - right.n,
        size: left.size || right.size,
      };
    }
    return left;
  }
  try {
    const { n } = sum();
    if (i < parts.length || !Number.isFinite(n)) return null;
    return tidy(n.toFixed(3).replace(/\.?0+$/, ""));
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
