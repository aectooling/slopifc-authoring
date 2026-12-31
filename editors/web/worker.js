// Runs the language server or the compiler beside the page, so that a large
// model does not hold up the typing. The first message says which.
import { compiler, wasm } from "./wasm.js";

let answer;
onmessage = ({ data }) => {
  if (answer) return answer(data);
  if (data.compiler) {
    const make = compiler(data.compiler);
    answer = ({ id, what, project }) => {
      let bytes;
      try {
        bytes = make[what](project);
      } catch (e) {
        // Anything else has broken the module, and with it this worker.
        if (e.constructor !== Error) throw e;
        return postMessage({ id, error: e.message });
      }
      const buffer = what === "download" ? bytes.data : bytes;
      postMessage({ id, bytes }, buffer instanceof ArrayBuffer ? [buffer] : []);
    };
  } else {
    const server = wasm(data.server);
    answer = (message) => postMessage(server.serve(message));
  }
};
