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
  // The box around the object: its middle, its directions and half its size
  // along each. Dimensions lie in its planes, outside of it.
  centre: XYZ;
  axes: XYZ[];
  half: XYZ;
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

// In pixels, at the size that something at that distance has.
const gap = 22; // between the object and a dimension
const tick = 5;
const level = 0.85; // how square to its line a number stays
const drawn = (d: Dimension, held?: string) =>
  d.lines.length > 0 || d.key === held;

const up = new THREE.Vector3(0, 0, 1);
const vector = (p: XYZ) => new THREE.Vector3(...p);
type Place = {
  a: THREE.Vector3;
  b: THREE.Vector3;
  out: THREE.Vector3; // from the line away from the object
  start: number; // how far out the object ends
};

// Where to draw a dimension: along which of its lines and to which side. The
// best plane is seen from the front and leads away from the object. A length in
// plan lies on the ground or stands on a face, a height stands on a face.
function placeOf(
  { lines }: Dimension,
  { axes, half, ...box }: Handles,
  eye: THREE.Vector3,
  ground: number,
): Place | undefined {
  const centre = vector(box.centre);
  let best: Place | undefined,
    most = -Infinity;
  for (const [from, to] of lines) {
    const a = vector(from),
      b = vector(to);
    const along = b.clone().sub(a).normalize();
    const middle = a.clone().add(b).multiplyScalar(0.5);
    const view = eye.clone().sub(middle);
    const near = 1 / view.length();
    view.normalize();
    let sides = axes.map(vector).filter((v) => Math.abs(v.dot(along)) < 0.05);
    // A line that is askew to the object.
    if (sides.length !== 2) {
      const flat = Math.abs(along.z) > 0.99 ? vector(axes[0]) : up.clone();
      const side = flat.cross(along).normalize();
      sides = [side, along.clone().cross(side)];
    }
    for (const [n, axis] of sides.entries())
      for (const sign of [1, -1]) {
        const out = axis.clone().multiplyScalar(sign);
        const reach = axes.reduce(
          (sum, v, k) => sum + Math.abs(vector(v).dot(out)) * half[k],
          0,
        );
        const place = middle.clone().sub(centre).dot(out);
        const start = Math.max(0, reach - place);
        if (start > reach + 1e-4) continue; // through the object
        const normal = sides[1 - n];
        const side = middle.clone().sub(centre).dot(normal);
        const seen =
          out.dot(view) > 0 ||
          Math.abs(side) < 1e-4 ||
          normal.dot(view) * side > 0;
        const lying = Math.abs(normal.z) > 0.9;
        const low = middle.z < centre.z + 1e-4;
        const score =
          Math.abs(normal.dot(view)) +
          (seen ? 1 : 0) +
          (out.z < -0.9 ? -0.6 : 0) + // into the ground
          (lying ? (low && middle.z < ground + 1 ? 0.6 : -0.5) : 0) + // in the air
          near * 0.5;
        if (score <= most) continue;
        most = score;
        best = { a, b, out, start };
      }
  }
  return best;
}

// Draws the lines and puts each label on its line, all in the space of the
// model: a dimension lies in a plane, with its strokes and its number.
export function drawDimensions(
  canvas: HTMLCanvasElement,
  camera: THREE.Camera,
  handles: Handles,
  labels: (HTMLElement | null)[],
  ground: number, // the lowest height of the model
) {
  const { dimensions, held, lit, outline } = handles;
  const ctx = canvas.getContext("2d");
  const w = canvas.clientWidth,
    h = canvas.clientHeight;
  if (!ctx || !w || !h) return;
  camera.updateMatrixWorld();
  const point = new THREE.Vector3();
  const flat = (p: THREE.Vector3) => {
    point.copy(p).project(camera);
    return point.z > -1 && point.z < 1
      ? new THREE.Vector2(((1 + point.x) * w) / 2, ((1 - point.y) * h) / 2)
      : undefined;
  };
  // Pixels for a metre that is seen from the front at a place.
  const scaleAt = (p: THREE.Vector3) =>
    ((h / 2) * camera.projectionMatrix.elements[5]) /
    -point.copy(p).applyMatrix4(camera.matrixWorldInverse).z;
  const object = flat(vector(handles.centre));
  const taken: { x: number; y: number; w: number; h: number }[] = [];
  const colour = getComputedStyle(canvas).getPropertyValue("--dim");
  ctx.setLineDash([]);
  ctx.lineCap = "butt";
  const corners = outline?.map((p) => flat(vector(p)));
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
      const place = placeOf(d, handles, camera.position, ground);
      const from = place && flat(place.a),
        to = place && flat(place.b);
      label.style.visibility = from && to ? "" : "hidden";
      if (!place || !from || !to) return;
      const { a, b, out, start } = place;
      const width = label.offsetWidth,
        high = label.offsetHeight;
      const free = (at: THREE.Vector2, x: THREE.Vector2, y: THREE.Vector2) => {
        const box = {
          x: at.x,
          y: at.y,
          w: Math.abs(x.x) * width + Math.abs(y.x) * high,
          h: Math.abs(x.y) * width + Math.abs(y.y) * high,
        };
        const hit = taken.some(
          (t) =>
            Math.abs(t.x - box.x) < (t.w + box.w) / 2 + 2 &&
            Math.abs(t.y - box.y) < (t.h + box.h) / 2 + 2,
        );
        return hit ? undefined : box;
      };
      const put = (at: THREE.Vector2, x: THREE.Vector2, y: THREE.Vector2) => {
        taken.push(free(at, x, y) ?? { x: at.x, y: at.y, w: width, h: high });
        label.style.transform = `matrix(${[x.x, x.y, y.x, y.y, at.x, at.y].map((v) => v.toFixed(4))})`;
      };
      const plain = [new THREE.Vector2(1, 0), new THREE.Vector2(0, 1)] as const;
      if (from.distanceTo(to) < 4) {
        // A length of nothing, or one seen from its end, is only its number.
        const beside = start + gap / scaleAt(a);
        const at = flat(a.clone().addScaledVector(out, beside)) ?? from;
        while (!free(at, ...plain) && at.y > from.y - 8 * gap) at.y -= 20;
        return put(at, ...plain);
      }
      const along = b.clone().sub(a).normalize();
      const middle = a.clone().add(b).multiplyScalar(0.5);
      const scale = scaleAt(middle);
      // How the two directions of the plane look on the page.
      const seen = (v: THREE.Vector3) =>
        flat(middle.clone().addScaledVector(v, 1 / scale))!.sub(flat(middle)!);
      let x = seen(along),
        y = seen(out);
      const short = Math.max(0.3, y.length());
      x.normalize();
      y.normalize();
      // The number reads from the left, or from below, and is never mirrored.
      const back = Math.abs(x.x) < 0.1 ? x.y > 0 : x.x < 0;
      if (back) x.negate();
      if (x.cross(y) < 0) y.negate();
      // In a plane seen from its edge it would be too slanted to read.
      const slant = x.cross(y);
      if (slant < level) {
        const upright = new THREE.Vector2(-x.y, x.x);
        y.lerp(upright, (level - slant) / level).normalize();
      }
      const lineAt = (off: number) => {
        const far = start + off / scale / short;
        const ends = [a, b].map((p) => p.clone().addScaledVector(out, far));
        return { ends, flat: ends.map(flat) };
      };
      // Where the number can be: on its line, or past either end of a line that
      // is too short for it, first the end away from the object.
      const labelsAt = (off: number) => {
        const [p, q] = lineAt(off).flat;
        if (!p || !q) return [];
        const at = p.clone().add(q).multiplyScalar(0.5);
        const long = p.distanceTo(q);
        if (long >= width + 2 * tick) return [at];
        const past = (long + width) / 2 + 2 * tick;
        const left = object && at.clone().sub(object).dot(x) < 0;
        return (left ? [-past, past] : [past, -past]).map((far) =>
          at.clone().addScaledVector(x, far),
        );
      };
      let off = gap,
        at: THREE.Vector2 | undefined;
      for (; off < 6 * gap; off += 20) {
        at = labelsAt(off).find((at) => free(at, x, y));
        if (at) break;
      }
      if (!at) [at] = labelsAt((off = gap));
      if (!at) return void (label.style.visibility = "hidden");
      const path = new Path2D();
      const stroke = (p: THREE.Vector3, q: THREE.Vector3) => {
        const s = flat(p),
          t = flat(q);
        if (!s || !t) return;
        path.moveTo(s.x, s.y);
        path.lineTo(t.x, t.y);
      };
      const { ends } = lineAt(off);
      const size = tick / scale;
      const across = along.clone().add(out).multiplyScalar(size);
      for (const [n, end] of ends.entries()) {
        // From the object out to the line, and a stroke across where they meet.
        stroke(
          [a, b][n].clone().addScaledVector(out, start + size),
          end.clone().addScaledVector(out, size),
        );
        stroke(end.clone().sub(across), end.clone().add(across));
      }
      stroke(ends[0], ends[1]);
      // The next numbers stay off this line.
      const [p, q] = lineAt(off).flat;
      const parts = p && q ? Math.ceil(p.distanceTo(q) / (2 * tick)) : 0;
      for (let n = 0; n <= parts && p && q; n++) {
        const { x, y } = p.clone().lerp(q, n / parts);
        taken.push({ x, y, w: 2 * tick, h: 2 * tick });
      }
      ctx.save();
      // The line stops at its number, which is see-through.
      const around = new Path2D();
      around.rect(0, 0, w, h);
      for (const [n, [u, v]] of [
        [-1, -1],
        [1, -1],
        [1, 1],
        [-1, 1],
      ].entries()) {
        const corner = at
          .clone()
          .addScaledVector(x, (u * width) / 2)
          .addScaledVector(y, (v * high) / 2);
        if (n) around.lineTo(corner.x, corner.y);
        else around.moveTo(corner.x, corner.y);
      }
      around.closePath();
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
      put(at, x, y);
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
