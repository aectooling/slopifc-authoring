// Runs the language server beside the page, so that a large model does not hold
// up the typing.
import { wasm } from "./wasm.js";

let server;
onmessage = ({ data }) => {
  if (data instanceof WebAssembly.Module) server = wasm(data);
  else postMessage(server.serve(data));
};
