import { importsOf } from "./imports.js";
import { parameters } from "./parameters.js";

// A snapshot follows the entry's imports. A draft may still contain files
// left over from a previous edit, or a different entry in the same folder.
export function snapshot(name, entry, sources) {
  const files = new Set([entry]);
  const settings = [];
  for (const file of files) {
    const text = sources[file];
    if (text == null) continue;
    for (const next of importsOf(text, file)) files.add(next);
    for (const p of parameters(text))
      settings.push({
        file,
        name: p.name,
        value: "on" in p ? String(p.on) : p.digits + p.unit,
      });
  }
  return { name, parameters: settings };
}

// Only called with options accepted by the compiler. Match the same complete
// literals as the number editor. Prepare all changes before touching a draft.
export function applyOption(sources, option) {
  const result = { ...sources };
  const settings = new Map();
  for (const { file, name, value } of option.parameters) {
    if (!Object.hasOwn(sources, file)) throw Error("Missing file " + file);
    if (!settings.has(file)) settings.set(file, new Map());
    const values = settings.get(file);
    if (values.has(name)) throw Error("Duplicate setting for " + name);
    values.set(name, value);
  }
  for (const [file, values] of settings) {
    let text = sources[file];
    for (const p of parameters(text).reverse()) {
      if (!values.has(p.name)) continue;
      const value = values.get(p.name);
      const valid =
        "on" in p
          ? /^(true|false)$/.test(value)
          : /^-?\d+(?:\.\d+)?(?:[A-Za-z]\w*(?:\/[A-Za-z]\w*)?)?$/.test(value) &&
            value.replace(/^-?\d+(?:\.\d+)?/, "") === p.unit &&
            (p.unit || value.includes(".") === p.digits.includes("."));
      if (!valid) throw Error("Incompatible value for " + p.name);
      text =
        text.slice(0, p.from) +
        value +
        text.slice(p.to + (p.unit?.length ?? 0));
      values.delete(p.name);
    }
    if (values.size)
      throw Error("Can't edit " + values.keys().next().value + " in " + file);
    result[file] = text;
  }
  return result;
}
