import { decode, type Scene } from "./scene";
import { mount } from "./Model";

// The VS Code side of the shared viewer. The extension host owns the build.
declare function acquireVsCodeApi(): { postMessage: (m: object) => void };
const host = acquireVsCodeApi();
let scene: Scene | undefined,
  revision = 0,
  stale = false,
  selected: string[] = [];
const show = mount(document.getElementById("root")!, {
  model: "",
  stale,
  selected,
  pick(product) {
    selected = product ? [product.guid] : [];
    show({ selected });
    if (product?.exact && !stale)
      host.postMessage({ type: "source", guid: product.guid, revision });
  },
  library(product) {
    if (!stale)
      host.postMessage({
        type: "source",
        guid: product.guid,
        revision,
        library: true,
      });
  },
  rendered(camera) {
    if (!scene) return;
    host.postMessage({
      type: "rendered",
      revision,
      camera,
      selected: selected[0],
      comparison: document.querySelector(".impact header")?.textContent,
      totals: document.querySelector(".impact tbody")?.textContent,
      products: scene.products.length,
      instances: scene.parts.length,
      bounds: [...scene.bounds.min.toArray(), ...scene.bounds.max.toArray()],
    });
  },
});
window.addEventListener("message", ({ data: m }) => {
  if (!Number.isInteger(m.revision) || m.revision < revision) return;
  if (m.type === "select") {
    selected = m.guids;
    return show({ selected });
  }
  try {
    if (m.type === "error") throw Error(m.message);
    if (m.type !== "scene") return;
    scene = decode(m.data);
    revision = m.revision;
    stale = false;
    const kept = new Set(scene.products.map((p) => p.guid));
    selected = selected.filter((guid) => kept.has(guid));
    show({ scene, stale, selected, message: m.message, impact: m.impact });
  } catch (e) {
    const error = (e as Error).message;
    stale = true;
    show({ stale, message: error });
    host.postMessage({ type: "failed", revision: m.revision, error });
  }
});
host.postMessage({ type: "ready" });
