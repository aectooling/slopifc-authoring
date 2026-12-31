// The modules of zig/web.zig and zig/web_compiler.zig. Each copy keeps its own
// state.
import { measure, measuredChanges } from "./measure.js";
import { bundleZip, sourceZip } from "./delivery.js";

export const kinds = [
  "comment",
  "string",
  "symbol",
  "keyword",
  "operator",
  "call",
  "label",
  "number",
  "unit",
];

// Calls a function of the module with a text and returns the bytes it answers.
const caller = (exports) => (name, text) => {
  const bytes = (at, length) =>
    new Uint8Array(exports.memory.buffer, at, length);
  const given = new TextEncoder().encode(text);
  bytes(exports.input(given.length), given.length).set(given);
  const length = exports[name](given.length);
  // A copy, since the next call reuses the memory.
  return bytes(exports.output(), length).slice();
};
const textOf = (bytes) => new TextDecoder().decode(bytes);

export function wasm(module) {
  const call = caller(new WebAssembly.Instance(module).exports);
  return {
    serve: (message) =>
      JSON.parse(textOf(call("serve", JSON.stringify(message)))),
    // The formatted text, or "" for text that does not parse.
    format: (text) => textOf(call("format", text)),
    colors(text) {
      const all = new Uint32Array(call("colors", text).buffer);
      return Array.from({ length: all.length / 3 }, (_, i) => ({
        from: all[i * 3],
        to: all[i * 3 + 1],
        kind: kinds[all[i * 3 + 2]],
      }));
    },
  };
}

// `preview` gives what the view draws, `ifc` the file and `measure` where each
// product is, see measure.js. `entry` is the first file to read, `sources` the
// text of each file by its path.
export function compiler(module) {
  let exports;
  const view = () => new DataView(exports.memory.buffer);
  // What the engine asks of a system. There are no files here.
  const system = {
    random_get: (at, length) => {
      crypto.getRandomValues(new Uint8Array(exports.memory.buffer, at, length));
      return 0;
    },
    clock_time_get: (_, __, at) => {
      view().setBigUint64(at, BigInt(Date.now()) * 1000000n, true);
      return 0;
    },
  };
  const none = () => 8; // "bad file number"
  ({ exports } = new WebAssembly.Instance(module, {
    wasi_snapshot_preview1: Object.fromEntries(
      WebAssembly.Module.imports(module).map(({ name }) => [
        name,
        system[name] ?? none,
      ]),
    ),
  }));
  exports._initialize();
  const call = caller(exports);
  const filesOf = (entry, sources) =>
    Object.entries(sources)
      .map(([path, source]) => ({ path, source }))
      .sort((a, b) => (b.path === entry) - (a.path === entry));
  const make =
    (name) =>
    ({ entry, sources, from = null, to = null }) => {
      const files = filesOf(entry, sources);
      const bytes = call(
        name,
        JSON.stringify(name === "impact" ? { files, from, to } : files),
      );
      if (exports.failed()) throw Error(textOf(bytes));
      return bytes.buffer;
    };
  const preview = make("preview");
  // An older compiler has only the whole preview to measure.
  const places = exports.measure ? make("measure") : preview;
  const delta = make("measure_delta");
  // A worker can restart or switch projects between any two requests.
  // Tie its one geometry index to the exact files of the displayed build.
  let indexed, usable;
  function prepare({ entry, sources }) {
    if (!exports.measure_base || !exports.measure_delta) return false;
    const text = JSON.stringify(filesOf(entry, sources));
    if (indexed !== text) {
      call("measure_base", text);
      indexed = text;
      usable = !exports.failed();
    }
    return usable;
  }
  return {
    preview,
    download(project) {
      const { format, sources } = project;
      if (format === "source") return { data: sourceZip(sources) };
      if (!exports.bundle)
        throw Error(
          "Rebuild the playground with zig build playground and reload.",
        );
      const result = make(format)(project);
      return {
        data: format === "bundle" ? bundleZip(result, project.draft) : result,
        usesFilename: !!exports.uses_filename(),
        overlaps: exports.room_overlaps(),
      };
    },
    redraw: exports.redraw ? make("redraw") : preview,
    impact: make("impact"),
    ifc: make("ifc"),
    schedule: make("schedule"),
    orders: make("orders"),
    takeoff: make("takeoff"),
    measure: (p) => measure(places(p)),
    prepare,
    probe: (p) =>
      p.original && prepare({ entry: p.entry, sources: p.original })
        ? measuredChanges(delta(p))
        : measure(places(p)),
  };
}
