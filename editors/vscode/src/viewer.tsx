import { useEffect, useState } from "react";
import { createRoot } from "react-dom/client";
import { decode, type Scene } from "./scene";
import { Viewport } from "./Viewport";
import "./viewer.css";
import { toSurvey, type XYZ } from "./datums";

declare function acquireVsCodeApi(): { postMessage: (m: object) => void };
const host = acquireVsCodeApi();
function Viewer() {
  const [view, setView] = useState<{ scene: Scene; revision: number }>();
  const [selected, select] = useState<string>();
  const [fit, setFit] = useState(0);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(true);
  const [grids, setGrids] = useState(true);
  const [levels, setLevels] = useState(false);
  const [survey, setSurvey] = useState(false);
  const [point, setPoint] = useState<XYZ>();
  const scene = view?.scene;
  const coords = scene?.coordinates;
  const map = coords?.survey;
  const spot = point && survey && map ? toSurvey(point, map) : point;
  useEffect(() => () => scene?.dispose(), [scene]);
  useEffect(() => {
    let latest = 0;
    function receive({ data: m }: MessageEvent) {
      if (!Number.isInteger(m.revision) || m.revision < latest) return;
      latest = m.revision;
      if (m.type === "pending") {
        setBusy(true);
        return;
      }
      setBusy(false);
      try {
        if (m.type === "error") throw Error(m.message);
        if (m.type !== "scene") return;
        const next = decode(m.data);
        setPoint(undefined);
        setView({ scene: next, revision: m.revision });
        select((old) =>
          next.products.some((p) => p.guid === old) ? old : undefined,
        );
        setError("");
      } catch (e) {
        setError((e as Error).message);
        host.postMessage({
          type: "failed",
          revision: m.revision,
          error: (e as Error).message,
        });
      }
    }
    window.addEventListener("message", receive);
    host.postMessage({ type: "ready" });
    return () => window.removeEventListener("message", receive);
  }, []);
  const product = scene?.products.find((p) => p.guid === selected);
  const part = scene?.parts.find((p) => p.product === product);
  return (
    <>
      <header>
        <strong>IFC</strong>
        <span className={error ? "warning" : busy ? "waiting" : "live"}>
          {error
            ? scene
              ? "Last valid model"
              : "Build failed"
            : busy
              ? "Updating…"
              : "Live"}
        </span>
        {scene && (
          <small>
            {scene.products.length}{" "}
            {scene.products.length === 1 ? "product" : "products"}
          </small>
        )}
        <button
          disabled={!scene}
          onClick={() => setFit(fit + 1)}
          title="Fit entire model"
        >
          Fit model
        </button>
      </header>
      {coords && (
        <div className="datum-tools">
          {coords.grids.length > 0 && (
            <button aria-pressed={grids} onClick={() => setGrids(!grids)}>
              Grids
            </button>
          )}
          {coords.levels.length > 0 && (
            <button aria-pressed={levels} onClick={() => setLevels(!levels)}>
              Levels
            </button>
          )}
          {map && (
            <>
              <button aria-pressed={survey} onClick={() => setSurvey(!survey)}>
                Survey
              </button>
              <small
                title={
                  "Project +Y clockwise from grid north · " +
                  map.checks.length +
                  " control checks"
                }
              >
                {survey
                  ? map.crs +
                    " · " +
                    map.grid_bearing.toFixed(2) +
                    "°" +
                    (map.vertical_datum ? " · " + map.vertical_datum : "")
                  : "Model coordinates"}
              </small>
            </>
          )}
        </div>
      )}
      {error && <div role="alert">{error}</div>}
      {!!scene?.fallbacks && (
        <div role="alert">
          {scene.fallbacks} products have approximate openings
        </div>
      )}
      <section className={error ? "stale" : undefined}>
        {view && (
          <Viewport
            scene={view.scene}
            fit={fit}
            selected={selected}
            guides={{ grids, levels, survey }}
            select={(id, hit) => {
              select(id);
              setPoint(hit);
            }}
            rendered={(camera) =>
              host.postMessage({
                type: "rendered",
                revision: view.revision,
                camera,
                selected,
                products: view.scene.products.length,
                instances: view.scene.parts.length,
                bounds: [
                  ...view.scene.bounds.min.toArray(),
                  ...view.scene.bounds.max.toArray(),
                ],
              })
            }
          />
        )}
      </section>
      {product && (
        <aside>
          <button
            className="close"
            title="Clear selection"
            aria-label="Clear selection"
            onClick={() => select(undefined)}
          >
            ×
          </button>
          <strong>{product.name || product.kind}</strong>
          <div>
            {product.kind} · #{product.id}
          </div>
          <code>{product.guid}</code>
          {product.width != null && product.height != null && (
            <div>
              Overall {Math.round(product.width * 1000)} ×{" "}
              {Math.round(product.height * 1000)} mm
            </div>
          )}
          {part && (
            <div>
              <i style={{ background: "#" + part.color.getHexString() }} />#
              {part.color.getHexString()} · {Math.round(100 * part.opacity)}%
              opacity
            </div>
          )}
          {spot && (
            <div className="spot">
              Picked point · m<br />
              <code>
                {spot
                  .map(
                    (v, i) =>
                      (survey && map ? "ENH" : "XYZ")[i] + " " + v.toFixed(3),
                  )
                  .join(" · ")}
              </code>
            </div>
          )}
          {product.source && (
            <button
              disabled={!!error || busy}
              onClick={() =>
                host.postMessage({
                  type: "source",
                  guid: product.guid,
                  revision: view!.revision,
                })
              }
            >
              {product.exact ? "Go to source" : "Go to assembly"} ↗
            </button>
          )}
        </aside>
      )}
      <footer>
        Drag to orbit · Right-drag to pan · Scroll to zoom · Click to inspect
      </footer>
    </>
  );
}
createRoot(document.getElementById("root")!).render(<Viewer />);
