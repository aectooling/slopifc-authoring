import { Fragment, useEffect, useMemo, useState } from "react";
import { createRoot } from "react-dom/client";
import { cutHeight, toSurvey, type Level, type XYZ } from "./datums";
import { chainOf, linkedOf, arrowsOf, withParts, type Arrows } from "./flow";
import type { Handles } from "./dimensions";
import type { ReferenceProps } from "./references";
import { decode, stands, type Product, type Scene } from "./scene";
import { squareMetres } from "./rooms";
import { Viewport, type Framing } from "./Viewport";
import { ImpactPanel, tint, type Impact, type Options } from "./Impact";
import "./viewer.css";

// The view of one model, without a word about where it comes from. The VS Code
// preview and the web playground both mount it.
export type Props = ReferenceProps & {
  impact?: Impact;
  options?: Options;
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
// A tiny southern component keeps north up when orbiting from the top.
const directions: Record<string, XYZ> = {
  "3D": [0.8, -1.35, 0.85],
  Top: [0, -1e-5, 1],
  Front: [0, -1, 0],
  Right: [1, 0, 0],
  Back: [0, 1, 0],
  Left: [-1, 0, 0],
};
const metres = (z: number) => z.toFixed(3).replace(/0{1,2}$/, "");

function Model(props: Props) {
  const {
    scene: saved,
    model,
    stale,
    message,
    selected,
    pick,
    library,
    rendered,
  } = props;
  const handles = stale || props.pickReference ? undefined : props.handles;
  // Keep the committed scene alive. Escape can put it back immediately.
  const preview = handles?.preview;
  const previewHeader = handles?.previewHeader;
  const draft = useMemo(
    () => preview && decode(preview, previewHeader),
    [preview, previewHeader],
  );
  const source = draft ?? saved;
  const impact = stale ? undefined : props.impact;
  const colours = useMemo(
    () =>
      impact &&
      new Map(impact.evidence.products.map((p) => [p.guid, tint[p.status]])),
    [impact],
  );
  const [fit, setFit] = useState<Framing>({});
  const [concealed, conceal] = useState<string[]>([]);
  const [flow, setFlow] = useState(false);
  const [spaces, setSpaces] = useState(false);
  const rooms = !!source?.rooms.length && (source.roomsOnly || spaces);
  const scene = useMemo(
    () => (rooms && source ? { ...source, ...source.roomLayer } : source),
    [source, rooms],
  );
  const [grids, setGrids] = useState(false);
  const [survey, setSurvey] = useState(false);
  const [level, setLevel] = useState<string>();
  const [done, setDone] = useState<number>(); // the finished stages
  const [point, setPoint] = useState<XYZ>();
  useEffect(() => () => saved?.dispose(), [saved]);
  useEffect(() => () => draft?.dispose(), [draft]);
  useEffect(() => {
    setLevel(undefined);
    conceal([]);
    setDone(undefined);
    setSpaces(false);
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
  const hidden = useMemo(() => {
    const off = new Set(concealed);
    if (last !== undefined)
      for (const p of scene?.products ?? [])
        if (!stands(p, last)) off.add(p.guid);
    return off;
  }, [scene, last, concealed]);
  const target = scene?.products.find(
    (p) => p.guid === selected[0] && !hidden.has(p.guid),
  );
  // A cursor move to a room should reveal it even beneath a roof.
  useEffect(() => {
    if (target) setSpaces(target.kind === "IfcSpace");
  }, [model, target?.guid]);
  const product = rooms === (target?.kind === "IfcSpace") ? target : undefined;
  const room = rooms && scene?.rooms.find((r) => r.product === product);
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
  const visibleRooms = useMemo(
    () =>
      scene?.rooms.filter(
        (r) => r.floor < (cut ?? Infinity) && !hidden.has(r.product.guid),
      ) ?? [],
    [scene, hidden, cut],
  );
  const overlaps = useMemo(() => {
    const visible = new Set(visibleRooms);
    return (
      scene?.overlaps.filter(({ a, b }) => visible.has(a) && visible.has(b)) ??
      []
    );
  }, [visibleRooms, scene]);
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
          colours={colours}
          scene={scene}
          model={model}
          fit={fit}
          cut={cut}
          hidden={hidden}
          rooms={rooms ? visibleRooms : undefined}
          chain={chain?.guids}
          selected={!product ? [] : chain ? chain.chosen : selected}
          arrows={chain?.arrows ?? none}
          guides={{ grids, survey }}
          pickReference={stale ? undefined : props.pickReference}
          referenceFeatures={props.referenceFeatures}
          selectedReferences={stale ? undefined : props.selectedReferences}
          pick={(guid, hit) => {
            setPoint(hit);
            pick(scene.products.find((p) => p.guid === guid));
          }}
          rendered={rendered}
          handles={product && handles}
        />
      )}
      {(props.options || impact) && (
        <ImpactPanel
          impact={impact}
          options={props.options}
          products={scene?.products ?? []}
          pick={(p) => {
            if (scene?.rooms.some((r) => r.product === p)) setSpaces(true);
            else setSpaces(false);
            pick(p);
          }}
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
              {room && (
                <i>
                  {room.name} · {squareMetres(room.area)}
                </i>
              )}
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
          <button
            className="fit-view"
            title="Fit the whole model at this angle"
            onClick={() => setFit({})}
          >
            Fit
          </button>
          <select
            className="view-angle"
            aria-label="View direction"
            value=""
            onChange={(e) => {
              const angle = e.currentTarget.value;
              if (angle === "hide") {
                conceal((ids) => [...new Set([...ids, ...selected])]);
                pick();
                return;
              }
              setFit(
                angle === "selection"
                  ? { selection: selected }
                  : { direction: directions[angle] },
              );
            }}
          >
            <option value="" disabled>
              View
            </option>
            {product && <option value="selection">Zoom to selection</option>}
            {product && !rooms && <option value="hide">Hide selection</option>}
            {Object.keys(directions).map((name) => (
              <option key={name}>{name}</option>
            ))}
          </select>
          {!!levels.length && (
            <select
              className="compact-levels"
              aria-label="Visible storey"
              value={level ?? ""}
              onChange={(e) => setLevel(e.currentTarget.value || undefined)}
            >
              <option value="">Whole model</option>
              {levels.map((l) => (
                <option key={keyOf(l)} value={keyOf(l)}>
                  {l.building != null ? buildings[l.building] + " · " : ""}
                  {l.name} ·{" "}
                  {metres(
                    mapped
                      ? toSurvey([0, 0, l.elevation], mapped)[2]
                      : l.elevation,
                  )}
                </option>
              ))}
            </select>
          )}
          {!!concealed.length && (
            <button
              title="Restore temporarily hidden parts. Hiding only affects this view."
              onClick={() => conceal([])}
            >
              Show hidden ({concealed.length})
            </button>
          )}
          {!!scene.rooms.length && !scene.roomsOnly && (
            <button
              aria-pressed={rooms}
              title={
                rooms
                  ? "Show the building"
                  : "Isolate rooms and show plan areas"
              }
              onClick={() => {
                pick();
                setSpaces(!rooms);
              }}
            >
              Rooms
            </button>
          )}
          {overlaps.length > 0 && (
            <details className="overlaps">
              <summary>
                {overlaps.length} room{" "}
                {overlaps.length === 1 ? "overlap" : "overlaps"}
              </summary>
              {overlaps.map(({ a, b, area }) => (
                <span key={a.product.guid + b.product.guid}>
                  <button
                    title={a.product.name}
                    onClick={() => pick(a.product)}
                  >
                    {a.name}
                  </button>
                  {" and "}
                  <button
                    title={b.product.name}
                    onClick={() => pick(b.product)}
                  >
                    {b.name}
                  </button>
                  {" · "}
                  {squareMetres(area)}
                </span>
              ))}
            </details>
          )}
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
