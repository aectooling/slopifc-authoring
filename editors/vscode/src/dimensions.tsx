import { useEffect, useLayoutEffect, useRef, useState } from "react";
import * as THREE from "three";
import type { XYZ } from "./datums";

// A length of the code, shown on the object it sets. Whoever mounts the view
// finds them and changes the text. The view only draws them and says what the
// user did.
export type Dimension = {
  key: string;
  text: string; // as the code has it: 4m
  title: string;
  lines: [XYZ, XYZ][]; // where it can be drawn. The nearest to the eye is.
  along?: XYZ; // a position: the object goes this way when the number grows
  others: string[]; // the other products that it changes
  pending?: boolean; // not measured for the text as it is now
};
export type Handles = {
  dimensions: Dimension[];
  centre: XYZ; // of the object. Dimensions are drawn on the far side of it.
  shift?: XYZ; // the object is drawn moved by this until the model is built
  outline?: XYZ[]; // the corners of its box where a drag has it now
  held?: string; // the dimension that a drag is changing
  lit?: string; // the one whose number is used in the text
  // Says which one is used here, and whether its number should be in sight.
  point: (key?: string, scroll?: boolean) => void;
  // What else sets it.
  also: { key: string; text: string; title: string; go: () => void }[];
  note?: string;
  more?: () => void; // look at more numbers
  // Gives what is wrong with the text, if it is not a length.
  type: (key: string, text: string) => string | undefined;
  // `metres` is how far the object was dragged along the dimension.
  drag: (key: string) => {
    to: (metres: number, coarse: boolean) => void;
    end: (cancelled: boolean) => void;
  };
};

const gap = 16; // pixels between the object and a dimension
const tick = 4;
const drawn = (d: Dimension, held?: string) =>
  d.lines.length > 0 || d.key === held;

// Draws the lines and puts each label on its line.
export function drawDimensions(
  canvas: HTMLCanvasElement,
  camera: THREE.Camera,
  { dimensions, centre, held, lit, outline }: Handles,
  labels: (HTMLElement | null)[],
) {
  const ctx = canvas.getContext("2d");
  const w = canvas.clientWidth,
    h = canvas.clientHeight;
  if (!ctx || !w || !h) return;
  camera.updateMatrixWorld();
  const point = new THREE.Vector3();
  const flat = (p: XYZ) => {
    point.set(...p).project(camera);
    return point.z > -1 && point.z < 1
      ? new THREE.Vector2(((1 + point.x) * w) / 2, ((1 - point.y) * h) / 2)
      : undefined;
  };
  const middle = flat(centre);
  const taken: { x: number; y: number; width: number }[] = [];
  const free = (x: number, y: number, width: number) =>
    !taken.some(
      (t) =>
        Math.abs(t.x - x) < (t.width + width) / 2 + 4 && Math.abs(t.y - y) < 20,
    );
  const colour = getComputedStyle(canvas).getPropertyValue("--dim");
  ctx.setLineDash([]);
  ctx.lineCap = "butt";
  const corners = outline?.map(flat);
  if (corners?.every((c) => c)) {
    const box = new Path2D();
    for (let n = 0; n < 8; n++)
      for (const bit of [1, 2, 4]) {
        if (n & bit) continue;
        box.moveTo(corners[n]!.x, corners[n]!.y);
        box.lineTo(corners[n | bit]!.x, corners[n | bit]!.y);
      }
    ctx.lineWidth = 1;
    ctx.strokeStyle = colour;
    ctx.stroke(box);
  }
  dimensions
    .filter((d) => drawn(d, held))
    .forEach((d, i) => {
      const label = labels[i];
      if (!label) return;
      // The line nearest to the eye.
      let ends: [XYZ, XYZ] | undefined,
        least = Infinity;
      for (const line of d.lines) {
        const far = point
          .set(...line[0])
          .add(new THREE.Vector3(...line[1]))
          .multiplyScalar(0.5)
          .distanceToSquared(camera.position);
        if (far < least) [ends, least] = [line, far];
      }
      const a = ends && flat(ends[0]),
        b = ends && flat(ends[1]);
      label.style.visibility = a && b ? "" : "hidden";
      if (!a || !b) return;
      const width = label.offsetWidth;
      const along = b.clone().sub(a);
      const length = along.length();
      let at: THREE.Vector2;
      if (length < 2 * tick) {
        // A length of nothing, or one seen from its end, is only its number.
        at = a.clone().add(new THREE.Vector2(0, -gap));
        while (!free(at.x, at.y, width) && at.y > a.y - 5 * gap) at.y -= 20;
      } else {
        along.divideScalar(length);
        const out = new THREE.Vector2(-along.y, along.x);
        const from = a.clone().add(b).multiplyScalar(0.5);
        if (middle && from.clone().sub(middle).dot(out) < 0) out.negate();
        let off = gap;
        // A number that is wider than its line stands past the end of it, on
        // the side away from the object.
        const short = length < width + 4 * tick;
        const far = middle && b.distanceTo(middle) < a.distanceTo(middle);
        const past =
          (short ? length / 2 + width / 2 + 2 * tick : 0) * (far ? -1 : 1);
        const place = () =>
          from.clone().addScaledVector(out, off).addScaledVector(along, past);
        while (!free(place().x, place().y, width) && off < 4 * gap) off += 20;
        at = place();
        const path = new Path2D();
        for (const end of [a, b]) {
          const on = end.clone().addScaledVector(out, off);
          // From the object out to the line, and a stroke across where they meet.
          path.moveTo(end.x + out.x * 3, end.y + out.y * 3);
          path.lineTo(on.x + out.x * tick, on.y + out.y * tick);
          path.moveTo(
            on.x - (along.x + out.x) * tick,
            on.y - (along.y + out.y) * tick,
          );
          path.lineTo(
            on.x + (along.x + out.x) * tick,
            on.y + (along.y + out.y) * tick,
          );
        }
        path.moveTo(a.x + out.x * off, a.y + out.y * off);
        path.lineTo(b.x + out.x * off, b.y + out.y * off);
        ctx.save();
        // The line stops at its number, which is see-through.
        const around = new Path2D();
        around.rect(0, 0, w, h);
        const high = label.offsetHeight;
        around.rect(at.x - width / 2, at.y - high / 2, width, high);
        ctx.clip(around, "evenodd");
        ctx.globalAlpha = d.pending ? 0.35 : 1;
        const thick = d.key === lit ? 2 : 1;
        ctx.lineWidth = thick + 2;
        ctx.strokeStyle = "#ffffff50";
        ctx.stroke(path);
        ctx.lineWidth = thick;
        ctx.strokeStyle = colour;
        ctx.stroke(path);
        ctx.restore();
      }
      taken.push({ x: at.x, y: at.y, width });
      label.style.transform = `translate(${Math.round(at.x)}px, ${Math.round(at.y)}px)`;
    });
}

// The numbers. Click one to type another length.
export function Labels({
  handles,
  at,
  hover,
  placed,
}: {
  handles: Handles;
  at: React.RefObject<(HTMLElement | null)[]>;
  hover: (others?: string[]) => void; // the products to show with it
  placed: React.RefObject<() => void>; // puts the labels on their lines
}) {
  const [typing, setTyping] = useState<string>();
  const [wrong, setWrong] = useState<string>();
  const back = useRef<string>(undefined); // the label that gets the keys again
  const shown = handles.dimensions.filter((d) => drawn(d, handles.held));
  const open = shown.find((d) => d.key === typing && !d.pending);
  useEffect(() => {
    if (open || !back.current) return;
    // Not if the keys have gone elsewhere meanwhile.
    const active = document.activeElement;
    if (active && active !== document.body && !active.matches(".viewer"))
      return void (back.current = undefined);
    const label = at.current[shown.findIndex((d) => d.key === back.current)];
    // A label that is measured again takes the keys once it is back.
    if (!label || (label as HTMLButtonElement).disabled) return;
    back.current = undefined;
    label.focus();
  });
  // A label is new when it turns into a field and back.
  useLayoutEffect(() => placed.current());
  const use = (d?: Dimension, scroll?: boolean) => {
    hover(d?.others);
    handles.point(d?.key, scroll);
  };
  const close = (key?: string) => {
    back.current = key;
    setTyping(undefined);
    setWrong(undefined);
  };
  return (
    <div
      className="dims"
      onKeyDown={(e) => {
        if (e.key !== "Tab") return;
        // Tab goes round the dimensions.
        const all = at.current.filter(
          (l): l is HTMLElement => !!l?.isConnected,
        );
        const next =
          all.indexOf(e.target as HTMLElement) + (e.shiftKey ? -1 : 1);
        all[(next + all.length) % all.length]?.focus();
        e.preventDefault();
      }}
    >
      {shown.map((d, i) =>
        d === open ? (
          <input
            key={d.key}
            ref={(input) => {
              at.current[i] = input;
            }}
            className="dim"
            aria-label={d.title}
            aria-invalid={!!wrong}
            title={wrong}
            defaultValue={d.text}
            spellCheck={false}
            autoFocus
            onFocus={(e) => {
              e.target.select();
              use(d, true);
            }}
            onBlur={() => {
              use();
              close();
            }}
            onKeyDown={(e) => {
              if (e.key === "Escape") close(d.key);
              else if (e.key === "Enter") {
                // Or the key is typed where the focus goes next: the editor.
                e.preventDefault();
                const problem = handles.type(d.key, e.currentTarget.value);
                if (problem) return setWrong(problem);
                close(d.key);
              } else return;
              e.stopPropagation();
            }}
          />
        ) : (
          <button
            key={d.key}
            ref={(button) => {
              at.current[i] = button;
            }}
            className={
              "dim" +
              (d.pending ? " pending" : "") +
              (d.key === handles.lit ? " lit" : "")
            }
            title={d.title}
            disabled={d.pending || !!handles.held}
            onClick={() => setTyping(d.key)}
            onPointerEnter={() => use(d)}
            onPointerLeave={() => use(open)}
            onFocus={() => use(d, true)}
            onBlur={() => use()}
          >
            {d.text}
            {d.others.length > 0 && <small>+{d.others.length}</small>}
          </button>
        ),
      )}
    </div>
  );
}
