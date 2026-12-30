// The compiler in its own worker.
export function compiling(start) {
  let worker,
    waiting,
    last = 0;
  function begin() {
    waiting = new Map();
    worker = start();
    worker.onmessage = ({ data: { id, bytes, error } }) => {
      const { ok, fail } = waiting.get(id);
      waiting.delete(id);
      if (error) fail(Error(error));
      else ok(bytes);
    };
    // The next model starts a new one.
    worker.onerror = () => {
      worker.terminate();
      worker = null;
      for (const { fail } of waiting.values())
        fail(Error("The compiler has stopped. The model may be too large."));
    };
  }
  // `what` selects a preview, IFC or CSV report, see wasm.js.
  return (what, project) =>
    new Promise((ok, fail) => {
      if (!worker) begin();
      waiting.set(++last, { ok, fail });
      worker.postMessage({ id: last, what, project });
    });
}
