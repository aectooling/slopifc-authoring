// The language server's module, zig/web.zig. Each copy keeps its own state.
export const kinds = [
  "comment",
  "string",
  "symbol",
  "keyword",
  "operator",
  "call",
  "label",
];

export function wasm(module) {
  const { exports } = new WebAssembly.Instance(module);
  const bytes = (at, length) =>
    new Uint8Array(exports.memory.buffer, at, length);
  function call(name, text) {
    const given = new TextEncoder().encode(text);
    bytes(exports.input(given.length), given.length).set(given);
    const length = exports[name](given.length);
    // A copy, since the next call reuses the memory.
    return bytes(exports.output(), length).slice();
  }
  const read = (name, text) => new TextDecoder().decode(call(name, text));
  return {
    serve: (message) => JSON.parse(read("serve", JSON.stringify(message))),
    // The formatted text, or "" for text that does not parse.
    format: (text) => read("format", text),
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
