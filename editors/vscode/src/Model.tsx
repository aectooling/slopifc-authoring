import { Fragment, useEffect, useMemo, useState } from "react";
import { createRoot } from "react-dom/client";
import { cutHeight, toSurvey, type Level, type XYZ } from "./datums";
import { chainOf, linkedOf, arrowsOf, withParts, type Arrows } from "./flow";
import type { Handles } from "./dimensions";
import { stands, type Product, type Scene } from "./scene";
import { Viewport } from "./Viewport";
import "./viewer.css";

// The view of one model, without a word about where it comes from. The VS Code
// preview and the web playground both mount it.
export type Props = {
  scene?: Scene;
  model: string; // a new model is framed afresh
  stale: boolean; // the text no longer builds, this is the last model that did
  message?: string;
  selected: string[];
  pick: (product?: Product) => void;
  library: (product: Product) => void; // show the library line that made it
  rendered?: (camera: number[]) => void;
  handles?: Handles; // the dimensions of the selected product, if it has any
};
const none: Arrows = [];
const metres = (z: number) => z.toFixed(3).replace(/0{1,2}$/, "");

function Model(props: Props) {
  const { scene, model, stale, message, selected, pick, library, rendered } =
    props;
  const handles = stale ? undefined : props.handles;
  const [fit, setFit] = useState(0);
  const [flow, setFlow] = useState(false);
  const [grids, setGrids] = useState(false);
  const [survey, setSurvey] = useState(false);
  const [level, setLevel] = useState<string>();
  const [done, setDone] = useState<number>(); // the finished stages
  const [point, setPoint] = useState<XYZ>();
  useEffect(() => () => scene?.dispose(), [scene]);
  useEffect(() => {
    setLevel(undefined);
    setDone(undefined);
  }, [model]);
  useEffect(() => setPoint(undefined), [scene]);
  const buildings = scene?.coordinates?.buildings ?? [];
  const levels = [...(scene?.coordinates?.levels ?? [])].sort(
    (a, b) =>
      (a.building ?? 0) - (b.building ?? 0) || b.elevation - a.elevation,
  );
  const keyOf = (l: Level) => `${l.building ?? ""}/${l.name}`;
  const map = scene?.coordinates?.survey;
  const mapped = survey && map ? map : undefined;
  const stages = scene?.stages ?? [];
  const last =
    done === undefined || !stages.length
      ? undefined
      : Math.min(done, stages.length);
  const stage = last ? stages[last - 1] : undefined;
  const hidden = useMemo(
    () =>
      new Set(
        last === undefined
          ? []
          : scene?.products.filter((p) => !stands(p, last)).map((p) => p.guid),
      ),
    [scene, last],
  );
  const product = scene?.products.find(
    (p) => p.guid === selected[0] && !hidden.has(p.guid),
  );
  // What feeds the chosen product, and what it feeds.
  const linked = useMemo(
    () => scene && linkedOf(scene.products, scene.feeds, product?.guid),
    [scene, product],
  );
  const chain = useMemo(() => {
    if (!flow || !scene || linked === undefined) return;
    const stand = (i: number) => !hidden.has(scene.products[i].guid);
    const feeds = scene.feeds.filter((f) => f.every(stand));
    const { links, members } = chainOf(feeds, linked);
    return {
      guids: new Set(withParts(scene.products, members).map((p) => p.guid)),
      chosen: withParts(scene.products, new Set([linked])).map((p) => p.guid),
      arrows: arrowsOf(scene, links),
      from: feeds.filter((f) => f[1] === linked).map((f) => f[0]),
      to: feeds.filter((f) => f[0] === linked).map((f) => f[1]),
    };
  }, [scene, flow, linked, hidden]);
  const side = (label: string, ends: number[]) =>
    ends.length > 0 && (
      <span>
        {label}{" "}
        {ends.length > 1 ? (
          ends.length + " products"
        ) : (
          <button onClick={() => pick(scene!.products[ends[0]])}>
            {scene!.products[ends[0]].name}
          </button>
        )}
      </span>
    );
  const cut =
    scene &&
    cutHeight(
      levels,
      levels.find((l) => keyOf(l) === level),
      scene.bounds.max.z,
    );
  const row = (key: string | undefined, text: string, height: string) => (
    <button aria-pressed={key === level} onClick={() => setLevel(key)}>
      {text}
      <i>{height}</i>
    </button>
  );
  return (
    <div className={stale ? "viewer stale" : "viewer"} tabIndex={-1}>
      {scene && (
        <Viewport
          scene={scene}
          model={model}
          fit={fit}
          cut={cut}
          hidden={hidden}
          chain={chain?.guids}
          selected={!product ? [] : chain ? chain.chosen : selected}
          arrows={chain?.arrows ?? none}
          guides={{ grids, survey }}
          pick={(guid, hit) => {
            setPoint(hit);
            pick(scene.products.find((p) => p.guid === guid));
          }}
          rendered={rendered}
          handles={product && handles}
        />
      )}
      {message && <div role="alert">{message}</div>}
      {scene && (
        <div className="tools">
          {last !== undefined && (
            <label className="stage">
              <b>{stage?.name ?? "Before the works"}</b>
              {stage?.days != null &&
                `${stage.days} ${stage.days === 1 ? "day" : "days"} `}
              {stage?.start && `from ${stage.start} `}
              {stage?.finish && `until ${stage.finish}`}
              <i>
                {last} / {stages.length}
              </i>
              <input
                type="range"
                className="slider"
                aria-label="Stage"
                aria-valuetext={stage?.name ?? "Before the works"}
                max={stages.length}
                value={last}
                style={
                  {
                    "--at": (last / stages.length) * 100 + "%",
                  } as React.CSSProperties
                }
                onChange={(e) => setDone(e.target.valueAsNumber)}
              />
            </label>
          )}
          {product && (
            <span>
              <b>{product.name.replace(/^objects\//, "") || product.kind}</b>
              {product.name && product.kind}
              {product.width != null &&
                product.height != null &&
                ` ${Math.round(product.width * 1000)} × ${Math.round(product.height * 1000)}`}
              {mapped && point && (
                <i>
                  {toSurvey(point, mapped)
                    .map((v, i) => "ENH"[i] + " " + v.toFixed(3))
                    .join("  ")}
                </i>
              )}
            </span>
          )}
          {product && handles && (
            <span className="set">
              {handles.also.length > 0 && "also set by"}
              {handles.also.map((a) => (
                <button
                  key={a.key}
                  className={a.key === handles.lit ? "lit" : undefined}
                  title={a.title}
                  onClick={a.go}
                  onPointerEnter={() => handles.point(a.key)}
                  onPointerLeave={() => handles.point()}
                >
                  {a.text}
                </button>
              ))}
              {handles.note}
              {handles.more && (
                <button onClick={handles.more}>Check more</button>
              )}
              {handles.reset && (
                <button onClick={handles.reset}>Reset dimensions</button>
              )}
            </span>
          )}
          {product?.caller && product.source && (
            <button onClick={() => library(product)}>
              {product.source.path}, line {product.source.line}
            </button>
          )}
          <button onClick={() => setFit(fit + 1)}>Fit</button>
          {linked !== undefined && (
            <button
              aria-pressed={flow}
              title="What feeds this, and what it feeds"
              onClick={() => setFlow(!flow)}
            >
              Flow
            </button>
          )}
          {stages.length > 0 && (
            <button
              aria-pressed={last !== undefined}
              onClick={() =>
                setDone(last === undefined ? stages.length : undefined)
              }
            >
              Stages
            </button>
          )}
          {!!scene.coordinates?.grids.length && (
            <button aria-pressed={grids} onClick={() => setGrids(!grids)}>
              Grid
            </button>
          )}
          {map && (
            <button
              aria-pressed={survey}
              title={[
                map.crs,
                map.grid_bearing.toFixed(2) + "° from grid north",
                map.vertical_datum,
                map.checks.length + " control checks",
              ]
                .filter(Boolean)
                .join(" · ")}
              onClick={() => setSurvey(!survey)}
            >
              Survey
            </button>
          )}
          {chain && side("Fed by", chain.from)}
          {chain && side("Feeds", chain.to)}
          {!!scene.fallbacks && (
            <span>{scene.fallbacks} openings are approximate</span>
          )}
        </div>
      )}
      {levels.length > 0 && (
        <div className="levels">
          {row(undefined, "Whole model", "")}
          {levels.map((l, i) => (
            <Fragment key={keyOf(l)}>
              {l.building != null && l.building !== levels[i - 1]?.building && (
                <b>{buildings[l.building]}</b>
              )}
              {row(
                keyOf(l),
                l.name,
                metres(
                  mapped
                    ? toSurvey([0, 0, l.elevation], mapped)[2]
                    : l.elevation,
                ),
              )}
            </Fragment>
          ))}
        </div>
      )}
    </div>
  );
}

export function mount(element: HTMLElement, props: Props) {
  const root = createRoot(element);
  const show = (next: Partial<Props>) => {
    props = { ...props, ...next };
    root.render(<Model {...props} />);
  };
  show({});
  return show;
}
