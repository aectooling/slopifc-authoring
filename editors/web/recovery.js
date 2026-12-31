import { decimal, parameters } from "./parameters.js";

// After a reload there may be no successful build to go back to. Check the
// actual files again: a draft's original text may no longer be on disk.
export async function draftRecovery(p, open, preview) {
  if (p.good) return;
  const sources = { ...p.sources };
  const changed = Object.keys(sources).filter(
    (f) => typeof p.was[f] === "string" && sources[f] !== p.was[f],
  );
  if (!changed.length) return;
  // The starter belongs to this model, including its generated identity.
  const { files, stamps } =
    p.from === "new" ? { files: p.was, stamps: p.stamps } : await open(changed);
  const edits = {};
  for (const file of changed)
    if (typeof files[file] === "string" && files[file] !== sources[file])
      edits[file] = files[file];
  const names = Object.keys(edits);
  if (!names.length) return;
  // Keep new and missing files in the trial exactly as they are in the editor.
  await preview({ entry: p.file, sources: { ...sources, ...edits } });
  return {
    label: {
      folder: "Restore from disk",
      examples: "Restore example",
      new: "Restore starter",
    }[p.from],
    hint:
      names.length > 1
        ? "Replaces edits in " +
          (names.length <= 3 ? names.join(", ") : names.length + " files") +
          ". Ctrl+Z undoes all " +
          names.length +
          " files together."
        : undefined,
    edits,
    stamps,
  };
}

// When an author increases a clearance, prefer a change to the layout
// which meets it. Never offer to solve a shortfall by lowering a requirement.
export function shortfall(message) {
  const match = message.match(
    /^Clearance from (.+) to (.+) on ([xyz]) is (-?[\d.]+) mm\. Minimum ([\d.]+) mm\./,
  );
  if (!match) return;
  const [, first, second, axis, actual, minimum] = match;
  const missing = Number(minimum) - Number(actual);
  if (missing > 0 && Number.isFinite(missing))
    return { first, second, axis, missing, minimum: Number(minimum) / 1000 };
}

// Only propose a single change to a bounded parameter in this same file.
// Each candidate needs a full build with the user's edit still in place.
export async function keepClearance(
  { source, input, need, previous },
  compile,
  live,
) {
  const rules = (previous ?? []).filter((r) => r.minimum);
  const same = (a, b) =>
    a.first === b.first && a.second === b.second && a.axis === b.axis;
  if (!rules.some((r) => same(r, need))) return;
  const candidates = parameters(source).filter(
    (p) =>
      p.name !== input.name && p.limits && (p.unit === "m" || p.unit === "mm"),
  );
  // Bound the search so a large file can't hold up the editor. Both signs
  // matter: a larger room and a smaller cupboard can increase the same gap.
  let trials = 0;
  for (const p of candidates) {
    for (const direction of [1, -1]) {
      if (!live() || trials >= 10) return;
      const next = Number(
        (
          p.value +
          (direction * need.missing) / (p.unit === "m" ? 1000 : 1)
        ).toFixed(8),
      );
      if (next < p.limits.low || next > p.limits.high || next === p.value)
        continue;
      const text = source.slice(0, p.from) + decimal(next) + source.slice(p.to);
      trials++;
      try {
        const checked = (await compile(text)).constraints?.filter(
          (r) => r.minimum,
        );
        if (!live()) return;
        if (
          !checked ||
          !rules.every((r) =>
            checked.some((c) => same(c, r) && c.distance >= r.distance - 1e-8),
          ) ||
          !checked.some(
            (c) => same(c, need) && c.distance >= need.minimum - 1e-8,
          )
        )
          continue;
        return {
          text,
          name: p.name,
          before: p.digits + p.unit,
          after: decimal(next) + p.unit,
        };
      } catch {
        // A different invalid model isn't a correction.
      }
    }
  }
}

// Only attribute a failure to a parameter when it accounts for the entire
// difference from the last successful build, including imported files.
export function editedParameter(good, sources) {
  if (!good) return;
  const files = Object.keys(sources).filter((f) => good[f] !== sources[f]);
  if (files.length !== 1 || Object.keys(good).some((f) => !(f in sources)))
    return;
  const file = files[0],
    before = good[file],
    now = sources[file];
  if (before === undefined) return;
  const previous = new Map(parameters(before).map((p) => [p.name, p]));
  for (const p of parameters(now)) {
    const old = previous.get(p.name);
    if (
      !old ||
      old.from !== p.from ||
      old.unit !== p.unit ||
      old.to - before.length !== p.to - now.length
    )
      continue;
    const was = before.slice(old.from, old.to),
      is = now.slice(p.from, p.to);
    if (was === is || now.slice(0, p.from) + was + now.slice(p.to) !== before)
      continue;
    return { ...p, file, was, is, unit: p.unit ?? "" };
  }
}

// Try intermediate values. Validity need not be monotonic, so a suggestion
// is always a tested example, never a claimed boundary of the design.
export async function nearby(p, valid, live) {
  if (!p || "on" in p) return;
  let pass = Number(p.was),
    fail = Number(p.is),
    answer;
  const count = !p.unit && !p.was.includes(".");
  const step =
    count || p.unit === "mm"
      ? 1
      : p.unit === "m"
        ? 0.005
        : p.unit === "deg"
          ? 0.1
          : 0.001;
  if (!Number.isFinite(pass) || !Number.isFinite(fail)) return;
  for (let i = 0; i < 7 && live(); i++) {
    const middle = Number(
      (Math.round((pass + fail) / 2 / step) * step).toPrecision(12),
    );
    if (!(middle > Math.min(pass, fail) && middle < Math.max(pass, fail)))
      break;
    const value =
      decimal(middle) +
      (!count && !p.unit && Number.isInteger(middle) ? ".0" : "");
    if (await valid(value)) {
      pass = middle;
      answer = value;
    } else fail = middle;
  }
  return live() ? answer : undefined;
}
