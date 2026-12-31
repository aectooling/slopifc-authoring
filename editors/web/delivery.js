import { strToU8, zipSync } from "fflate";

// A new model gets its own key in the editable source. Keep it when revisiting
// a draft or returning from another model, including after an undo.
export function starterWithIdentity(text, original) {
  return (
    original ??
    text.trimEnd() + '\n  |> project(identity: "' + crypto.randomUUID() + '")\n'
  );
}

// The source backup is intentionally independent from the client deliverables.
// Back up even a broken program, including edits in no-longer-imported files.
export function sourceZip(sources) {
  const files = Object.create(null);
  for (const [path, text] of Object.entries(sources)) {
    if (
      !path.endsWith(".slopifc") ||
      /[:\\\0]/.test(path) ||
      path.split("/").some((part) => !part || part === "." || part === "..")
    )
      throw Error("Cannot include this project path in a ZIP: " + path);
    files[path] = strToU8(text);
  }
  return zipSync(files, { level: 1 }).buffer;
}

// web_compiler.zig prefixes the raw files with a directory like the preview
// header. Compress in the compiler worker so even a large IFC leaves typing free.
export function bundleZip(buffer, draft) {
  const start = 4 + new DataView(buffer).getUint32(0, true);
  const directory = JSON.parse(
    new TextDecoder().decode(new Uint8Array(buffer, 4, start - 4)),
  );
  const files = {};
  let at = start;
  for (const { file, length } of directory) {
    files[file] = new Uint8Array(buffer, at, length);
    at += length;
  }
  if (draft) {
    const manifest = JSON.parse(
      new TextDecoder().decode(files["manifest.json"]),
    );
    files["manifest.json"] = strToU8(
      JSON.stringify({ ...manifest, draft: true }, null, 2),
    );
  }
  return zipSync(files, { level: 1 }).buffer;
}

export function fileFor(entry, format, draft) {
  const base = entry.replace(/\.slopifc$/, "") + (draft ? ".draft" : "");
  if (format === "bundle" || format === "source")
    return { name: base + "." + format + ".zip", type: "application/zip" };
  if (format === "ifc")
    return { name: base + ".ifc", type: "application/octet-stream" };
  return { name: base + "." + format + ".csv", type: "text/csv;charset=utf-8" };
}
