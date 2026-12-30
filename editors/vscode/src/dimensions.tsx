import { useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import * as THREE from "three";
import { gesture } from "./gesture.mjs";
import type { XYZ } from "./datums";
import type { Behind } from "./depth";

// The dimensions of an object, in strings from edge to edge or from centre to
// centre. Whoever mounts the view finds them and changes the text. The view
// only draws them and says what the user did.
export type Mark = { id: string; at: number; name: string };
type Calculation = {
  name: string;
  result: number;
  rows: [string, number][];
  note: string;
};
type DimensionLock = {
  locked: boolean;
  from: string;
  to: string;
  line?: number;
  run: () => Promise<string | undefined>;
};
type Checked = {
  after?: string;
  error?: string;
  preview?: () => (() => void) | undefined;
  apply?: () => string | undefined;
};
type Edit = {
  reading?: string;
  suggestion?: string;
  error?: string;
  wanted?: number;
  name?: string;
  file?: string;
  external?: boolean;
  row?: number;
  before?: string;
  after?: string;
  step?: number;
  check?: () => Promise<Checked>;
};
export type Part = {
  key: string;
  text: string; // in millimetres
  title: string;
  number?: string; // the number of the code that sets it
  others: string[]; // the other products which that changes
  ready: boolean; // it can be typed
  fixed: boolean; // it follows from other numbers
  pending: boolean; // not measured for the text as it is now
  explain?: (input?: string) => Calculation | undefined;
  // Values on the drawing are millimetres, whatever the source unit.
  step?: (input: string, count: number) => string | undefined;
  plan?: (text: string) => Edit;
  variants?: {
    key: string;
    name: string;
    row: number;
    title: string;
    select: () => Part;
  }[];
  minimum?: {
    mm: string;
    line: number;
    first: string;
    second: string;
    projected: boolean;
    axis: string;
  };
  lock?: DimensionLock;
};
export type DimensionString = {
  key: string;
  along: XYZ;
  lines: XYZ[]; // where it can be drawn, as the place on each line at 0
  // The box to stay clear of: its middle and half its size along the axes.
  centre: XYZ;
  half: XYZ;
  row: number; // 1 for the string outside of another
  marks: Mark[];
  parts: Part[]; // one between each two marks
};
export type Target = { id: string; side: number; at: number; name: string };
export type Handles = {
  axes: XYZ[];
  strings: DimensionString[];
  // The numbers that move the object, and the way it goes when they grow.
  ways: { key: string; along: XYZ; others: string[] }[];
  shift?: XYZ; // the object is drawn moved by this until the model is built
  outline?: XYZ[]; // the corners of its box where a drag has it now
  held?: string; // the number that a drag is changing
  lit?: string; // the one that is used in the text
  // Says which number is used here, and whether it should be in sight.
  point: (key?: string, scroll?: boolean) => void;
  describe?: (calculation?: Calculation, checked?: boolean) => void;
  // What else sets it.
  also: { key: string; text: string; title: string; go: () => void }[];
  note?: string;
  more?: () => void; // look at more numbers
  reset?: () => void; // put the ends of the strings back
  preview?: ArrayBuffer; // checked draft, before the user accepts it
  previewHeader?: ReturnType<typeof import("./scene").header>;
  // `metres` is how far the object was dragged along the way.
  drag: (key: string) => {
    to: (metres: number, coarse: boolean) => void;
    end: (cancelled: boolean) => void;
  };
  // Where the ends of a string can go, and what a grip does with one.
  targets: (string: string) => Target[];
  put: (string: string, mark: string, target: Target) => void;
  turn: (string: string, mark: string) => void;
};
// An end of a string in the hand.
export type Gripped = { string: string; mark: string; target?: Target };
// What is on the page for the strings, by key, where a place along a string is
// on the page, and where the strings of each direction were drawn last.
export type Placed = {
  elements: Map<string, HTMLElement>;
  tracks: Map<string, (at: number) => THREE.Vector2 | undefined>;
  places: Map<string, string>;
  centres: WeakMap<HTMLElement, THREE.Vector2>;
};
export const gripKey = (string: string, mark: string) =>
  `grip ${string} ${mark}`;

// In pixels, at the size that something at that distance has.
const gap = 22; // between the object and a dimension
const tick = 5;
const level = 0.85; // how square to its line a number stays
const faint = 0.3; // what is behind the model, as in the style of the numbers
const slack = 4; // the model can be this much in front of a dimension
const up = new THREE.Vector3(0, 0, 1);
const vector = (p: XYZ) => new THREE.Vector3(...p);
type Place = {
  id: string;
  score: number;
  a: THREE.Vector3;
  b: THREE.Vector3;
  out: THREE.Vector3; // from the line away from the object
  start: number; // how far out the object ends
};

// Where to draw a string: along which of its lines and to which side. The first
// plane is seen from the front and leads away from the object. A length in plan
// lies on the ground or stands on a face, a height stands on a face.
function placesOf(
  { lines, along: way, marks, half, ...box }: DimensionString,
  axes: XYZ[],
  eye: THREE.Vector3,
  ground: number,
): Place[] {
  const centre = vector(box.centre);
  const found: Place[] = [];
  for (const [l, line] of lines.entries()) {
    const on = (at: number) => vector(line).addScaledVector(vector(way), at);
    const a = on(marks[0].at),
      b = on(marks.at(-1)!.at);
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
        found.push({ id: `${l} ${n} ${sign}`, score, a, b, out, start });
      }
  }
  return found;
}

// Draws the strings and puts each number and grip on its place, all in the
// space of the model: a string lies in a plane, with its strokes and numbers.
export function drawDimensions(
  canvas: HTMLCanvasElement,
  camera: THREE.Camera,
  handles: Handles,
  { elements, tracks, places, centres }: Placed,
  ground: number, // the lowest height of the model
  behind: Behind,
  gripped?: Gripped,
) {
  const { axes, strings, lit, outline } = handles;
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
  // Whether the model is in front of each place from one to another, in steps of
  // some pixels.
  const covered = (p: THREE.Vector3, q: THREE.Vector3, step = 4) => {
    const [s, t] = [p, q].map((p) => {
      const nearer = slack / scaleAt(p) / camera.position.distanceTo(p);
      const at = p.clone().lerp(camera.position, nearer).project(camera);
      return at.set(((1 + at.x) * w) / 2, ((1 - at.y) * h) / 2, at.z);
    });
    const length = Math.hypot(t.x - s.x, t.y - s.y) / step;
    const count = Math.min(1000, Math.ceil(length)) || 1;
    return Array.from({ length: count }, (_, n) => {
      const { x, y, z } = point.lerpVectors(s, t, (n + 0.5) / count);
      return behind(x, y, z);
    });
  };
  type Box = { x: number; y: number; w: number; h: number };
  const compact = w <= 540 || h <= 540;
  const inside = (b: Box) =>
    b.x >= b.w / 2 + 7 &&
    b.x + b.w / 2 + 7 <= w &&
    b.y >= b.h / 2 + (compact ? 52 : 7) &&
    b.y + b.h / 2 + (compact ? 46 : 7) <= h;
  const taken: Box[] = [],
    labels: Box[] = [];
  const free = (box: Box, occupied = taken) =>
    !occupied.some(
      (t) =>
        Math.abs(t.x - box.x) < (t.w + box.w) / 2 + 2 &&
        Math.abs(t.y - box.y) < (t.h + box.h) / 2 + 2,
    );
  const colour = getComputedStyle(canvas).getPropertyValue("--dim");
  ctx.setLineDash([]);
  ctx.lineCap = "butt";
  const draw = (path: Path2D, thick = 1) => {
    ctx.lineWidth = thick + 2;
    ctx.strokeStyle = "#ffffff50";
    ctx.stroke(path);
    ctx.lineWidth = thick;
    ctx.strokeStyle = colour;
    ctx.stroke(path);
  };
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
  // Temporarily hiding a focused field can make the browser blur it during
  // layout. Keep it live through redraws, even while measuring other strings.
  const reserved: Box[] = [];
  let field: HTMLElement | undefined;
  let pinned: THREE.Vector2 | undefined;
  for (const element of elements.values()) {
    const input = element.querySelector("input");
    if (!input) {
      element.style.visibility = "hidden";
      element.removeAttribute("data-above");
      continue;
    }
    field = element;
    const centre = centres.get(element);
    if (!centre) continue;
    // Reserve the actual, level field and its padlock before laying out
    // other labels. Use the position where the edit began as a fraction
    // of the viewport, so a resize can reserve it on the first frame too.
    const width = input.offsetWidth + 4;
    const pad = Math.max(32, width / 2 + 6);
    pinned = new THREE.Vector2(centre.x * w, centre.y * h).clamp(
      new THREE.Vector2(pad, 62),
      new THREE.Vector2(w - pad, h - (compact ? 71 : 33)),
    );
    reserved.push({
      x: pinned.x,
      y: pinned.y,
      w: width,
      h: input.offsetHeight + 4,
    });
    const lock = element.querySelector<HTMLElement>(".dim-lock");
    if (lock)
      reserved.push({
        x: pinned.x,
        y:
          pinned.y +
          lock.offsetTop +
          (lock.offsetHeight - element.offsetHeight) / 2,
        w: lock.offsetWidth,
        h: lock.offsetHeight,
      });
  }
  tracks.clear();
  const busy = handles.held || gripped || field;
  for (const string of strings) {
    const along = vector(string.along);
    const first = string.marks[0].at,
      end = string.marks.at(-1)!.at;
    const marks = string.marks.map((m) =>
      gripped?.string === string.key && gripped.mark === m.id && gripped.target
        ? { ...m, at: gripped.target.at }
        : m,
    );
    const least = gap + 24 * string.row;
    // The best place is one that the model does not cover, and rather the last
    // one, so that it does not jump about.
    // Nested clearances can share an endpoint. They may need opposite
    // sides of the worktop, without moving the main dimension string.
    const clearance = string.parts.some((p) => p.minimum);
    const way = string.along.join() + (clearance ? string.key : "");
    const last = places.get(way);
    const tried = placesOf(string, axes, camera.position, ground)
      .flatMap((place) => layOut(place) ?? [])
      .map((laid) => {
        const { far, onScreen } = laid.lineAt(least);
        const all = covered(laid.on(first, far), laid.on(end, far), 12);
        const part = all.filter(Boolean).length / all.length;
        const kept = laid.id === last ? 0.3 : 0;
        const under = part > 0.4 + kept ? 1 : 0;
        return {
          ...laid,
          onScreen,
          score: laid.score - under + kept - (onScreen ? 0 : 3),
        };
      })
      .sort((a, b) => b.score - a.score);
    // Another one that is nearly as good will do where the best is taken. A
    // height can be on any corner. The string outside of another stays with it,
    // and all stay while one is in the hand or typed in.
    const less = Math.abs(string.along[2]) > 0.9 ? 0.8 : 0.3;
    let laid =
      ((string.row || busy) &&
        tried.find((t) => t.id === last && (busy || t.onScreen))) ||
      (tried.find(
        (t) => t.score >= tried[0].score - less && t.lineAt(least).clear,
      ) ??
        tried[0]);
    if (!laid) continue;
    let line = laid.lineAt(least);
    for (let off = least + 12; !line.clear && off < 7 * gap; off += 12)
      line = laid.lineAt(off);
    if (!line.clear) {
      if (clearance && !busy)
        laid = tried.find((t) => t.lineAt(least).clear) ?? laid;
      line = laid.lineAt(least);
    }
    places.set(way, laid.id);
    const { a, b, out, start, x, y, outwards, scale, parts, on, lineAt } = laid;
    const size = tick / scale;
    const { far, spots } = line;
    // The numbers that fit first, then the others beside their part.
    const put = new Map<number, THREE.Vector2>();
    // Fitting labels share the string's angle. Their screen-aligned boxes
    // can overlap even though the text fits between its own two ticks.
    const previous = taken.concat(reserved);
    const order = parts
      .map((_, n) => n)
      .sort((m, n) => Number(spots[n]?.fits) - Number(spots[m]?.fits));
    for (const n of order) {
      const spot = spots[n],
        { box, label, width, high, part } = parts[n];
      if (!spot || !label) continue;
      // Its length is only known once the grip is let go.
      const { string: held, mark, target } = gripped ?? {};
      const ends = [string.marks[n].id, string.marks[n + 1].id];
      if (target && held === string.key && ends.includes(mark!)) continue;
      const editing = label === field;
      const fixed = editing && pinned;
      let at = fixed || spot.at;
      const displaced = fixed
        ? at.distanceTo(spot.at) > 1
        : !spot.fits || !inside(box(at)) || !free(box(at), previous);
      if (displaced && !fixed) {
        const beside = [1, 2, -1, 3, -2].map((k) =>
          at.clone().addScaledVector(outwards, k * (high / 2 + 7)),
        );
        // At the end of the string there is room past it.
        const [p, q] = parts[n].ends.map((m) => flat(on(m.at, far))!);
        const way = q.clone().sub(p).normalize();
        const room = width / 2 + 2 * tick;
        const past = [
          ...(n === parts.length - 1
            ? [q.clone().addScaledVector(way, room)]
            : []),
          ...(n === 0 ? [p.clone().addScaledVector(way, -room)] : []),
        ];
        if (p.distanceTo(q) < width / 2) beside.unshift(...past);
        else beside.push(...past);
        // A short clearance beside a longer one can exhaust both ends
        // and all five side positions. Look along adjacent parallel rows
        // before allowing a fine witness line to pass behind a number.
        const clear = (p: THREE.Vector2) =>
          inside(box(p)) && free(box(p), reserved);
        let chosen = beside.find((p) => clear(p) && free(box(p)));
        if (!chosen) {
          for (const j of [1, -1, 2, -2, 3, -3]) {
            for (const i of [0, 1, -1, 2, -2]) {
              const p = at
                .clone()
                .addScaledVector(way, j * (width + 6))
                .addScaledVector(outwards, i * (high + 6));
              if (inside(box(p))) beside.push(p);
            }
          }
          const available = beside
            .filter(clear)
            .sort((a, b) => a.distanceToSquared(at) - b.distanceToSquared(at));
          chosen =
            available.find((p) => free(box(p))) ??
            available.find((p) => free(box(p), labels)) ??
            available[0];
        }
        at = chosen ?? beside[0];
      }
      taken.push(box(at));
      labels.push(box(at));
      if (!displaced) put.set(n, at);
      else if (at.distanceTo(spot.at) > high) {
        const leader = new Path2D();
        leader.moveTo(spot.at.x, spot.at.y);
        const stop = at
          .clone()
          .lerp(spot.at, Math.min(0.8, (high * 0.62) / at.distanceTo(spot.at)));
        leader.lineTo(stop.x, stop.y);
        draw(leader, 0.7);
      }
      label.style.visibility = "";
      // The drawing can be oblique or vertical. Keep the text field level
      // at the same centre, with its original footprint in the drawing.
      if (editing) {
        label.toggleAttribute("data-above", at.y < h / 2);
        if (!pinned)
          at = at
            .clone()
            .clamp(
              new THREE.Vector2(32, 62),
              new THREE.Vector2(w - 32, h - (compact ? 63 : 26)),
            );
      }
      if (!fixed) centres.set(label, new THREE.Vector2(at.x / w, at.y / h));
      const basis = editing ? [1, 0, 0, 1] : [x.x, x.y, y.x, y.y];
      label.style.transform = `matrix(${[...basis, at.x, at.y].map((v) => v.toFixed(4))})`;
      label.classList.toggle("lit", !!part.number && part.number === lit);
      const [p, q] = parts[n].ends.map((m) => on(m.at, far));
      const reach = Math.min(0.5, width / 2 / flat(p)!.distanceTo(flat(q)!));
      const under = covered(
        p.clone().lerp(q, 0.5 - reach),
        p.clone().lerp(q, 0.5 + reach),
      );
      label.classList.toggle(
        "behind",
        under.filter(Boolean).length > under.length / 2,
      );
    }
    taken.push(...line.line);
    // The line stops at its numbers, which are see-through.
    ctx.save();
    const around = new Path2D();
    around.rect(0, 0, w, h);
    for (const [n, at] of put) {
      const { width, high } = parts[n];
      for (const [i, [u, v]] of [
        [-1, -1],
        [1, -1],
        [1, 1],
        [-1, 1],
      ].entries()) {
        const corner = at
          .clone()
          .addScaledVector(x, (u * width) / 2)
          .addScaledVector(y, (v * high) / 2);
        if (i) around.lineTo(corner.x, corner.y);
        else around.moveTo(corner.x, corner.y);
      }
      around.closePath();
    }
    ctx.clip(around, "evenodd");
    // What is in the open, and what is behind the model.
    const path = [new Path2D(), new Path2D()],
      strong = [new Path2D(), new Path2D()];
    const stroke = (p: THREE.Vector3, q: THREE.Vector3, to = path) => {
      const s = flat(p),
        t = flat(q);
      if (!s || !t) return;
      const under = covered(p, q);
      for (let n = 0, m = 0; n < under.length; n = m) {
        while (m < under.length && under[m] === under[n]) m++;
        const [from, end] = [n, m].map((k) =>
          s.clone().lerp(t, k / under.length),
        );
        to[Number(under[n])].moveTo(from.x, from.y);
        to[Number(under[n])].lineTo(end.x, end.y);
      }
    };
    const across = along.clone().add(out).multiplyScalar(size);
    for (const { at } of marks) {
      // From the object out to the line, and a stroke across where they meet.
      stroke(on(at, start + size), on(at, far + size));
      stroke(on(at, far).sub(across), on(at, far).add(across));
    }
    for (const { part, ends } of parts)
      stroke(
        on(ends[0].at, far),
        on(ends[1].at, far),
        part.number && part.number === lit ? strong : path,
      );
    for (const [n, alpha] of [1, faint].entries()) {
      ctx.globalAlpha = alpha * (string.parts.some((p) => p.pending) ? 0.4 : 1);
      draw(path[n]);
      draw(strong[n], 2);
    }
    ctx.restore();
    // The grips, in the middle of the lines that lead out to the string. For the
    // outer of two strings that is the middle between them.
    const { far: inner } = string.row ? lineAt(least - 24) : { far: start };
    const middle = (at: number) => on(at, (inner + far) / 2);
    const track = (at: number) => flat(middle(at));
    tracks.set(string.key, track);
    for (const m of marks) {
      const grip = elements.get(gripKey(string.key, m.id)),
        at = track(m.at);
      if (!grip || !at) continue;
      grip.style.visibility = "";
      grip.style.transform = `translate(${at.x}px, ${at.y}px)`;
      const [under] = covered(middle(m.at), middle(m.at));
      grip.classList.toggle("behind", under);
    }
    const name = elements.get("name"),
      at = gripped?.target && track(gripped.target.at);
    if (name && at && gripped?.string === string.key) {
      name.style.visibility = "";
      name.style.transform = `translate(${at.x}px, ${at.y - 20}px)`;
    }

    function layOut({ a, b, out, start, id, score }: Place) {
      if (!flat(a) || !flat(b)) return;
      // A place on the string, `far` out from the object.
      const on = (at: number, far: number) =>
        a
          .clone()
          .addScaledVector(along, at - first)
          .addScaledVector(out, far);
      const middle = a.clone().add(b).multiplyScalar(0.5);
      const scale = scaleAt(middle);
      // How the two directions of the plane look on the page.
      const seen = (v: THREE.Vector3) => {
        const from = flat(middle);
        const to = flat(middle.clone().addScaledVector(v, 1 / scale));
        return from && to?.sub(from);
      };
      const x = seen(along),
        y = seen(out);
      if (!x || !y) return; // too near to the camera
      if (x.length() < 0.12 || flat(a)!.distanceTo(flat(b)!) < 1) return; // seen from its end
      const short = Math.max(0.3, y.length());
      x.normalize();
      y.normalize();
      const outwards = y.clone();
      // The number reads from the left, or from below, and is never mirrored.
      if (Math.abs(x.x) < 0.1 ? x.y > 0 : x.x < 0) x.negate();
      if (x.cross(y) < 0) y.negate();
      // In a plane seen from its edge it would be too slanted to read.
      const slant = x.cross(y);
      if (slant < level) {
        const upright = new THREE.Vector2(-x.y, x.x);
        y.lerp(upright, (level - slant) / level).normalize();
      }
      const parts = string.parts.map((part, n) => {
        const label = elements.get(part.key);
        const width = label?.offsetWidth ?? 0,
          high = label?.offsetHeight ?? 0;
        const box = (at: THREE.Vector2) => ({
          x: at.x,
          y: at.y,
          w: Math.abs(x.x) * width + Math.abs(y.x) * high,
          h: Math.abs(x.y) * width + Math.abs(y.y) * high,
        });
        return {
          part,
          label,
          width,
          high,
          box,
          ends: [marks[n], marks[n + 1]],
        };
      });
      // The line with the numbers that fit on it, so far out that they are free.
      const lineAt = (off: number) => {
        const far = start + off / scale / short;
        const spots = parts.map(({ width, ends }) => {
          const [p, q] = ends.map((m) => flat(on(m.at, far)));
          if (!p || !q) return;
          const at = p.clone().add(q).multiplyScalar(0.5);
          return { at, fits: p.distanceTo(q) >= width };
        });
        const p = flat(on(marks[0].at, far)),
          q = flat(on(marks.at(-1)!.at, far));
        const count = p && q ? Math.ceil(p.distanceTo(q) / (2 * tick)) : 0;
        const line = Array.from({ length: count + 1 }, (_, n) => {
          const { x, y } =
            p && q ? p.clone().lerp(q, n / count) : { x: -9, y: -9 };
          return { x, y, w: 2, h: 2 };
        });
        const onScreen = spots.every(
          (s, n) => !!s && inside(parts[n].box(s.at)),
        );
        const clear =
          onScreen &&
          line.every((box) => free(box)) &&
          spots.every((s, n) => !s?.fits || free(parts[n].box(s.at)));
        return { far, spots, line, clear, onScreen };
      };
      return {
        id,
        score,
        a,
        b,
        out,
        start,
        x,
        y,
        outwards,
        scale,
        parts,
        on,
        lineAt,
      };
    }
  }
}

const inMetres = (n: number) => Number(n.toFixed(6)) + " m";

function Breakdown({
  calc,
  edit,
  preview,
  problem,
  minimum,
  value,
  editing,
  chooseSource,
  tryLimit,
  apply,
  cancel,
}: {
  calc?: Calculation;
  edit?: Edit;
  preview: boolean;
  problem?: string;
  minimum?: Part["minimum"];
  value?: string;
  editing?: Part;
  chooseSource: (part: Part) => void;
  tryLimit: () => void;
  apply: () => void;
  cancel: () => void;
}) {
  const [expanded, expand] = useState(false);
  const variants = editing?.variants;
  useEffect(() => expand(false), [editing?.key]);
  return (
    <div className="dim-calc" onMouseDown={(e) => e.preventDefault()}>
      {editing && (
        <div className="dim-actions">
          <button
            type="button"
            tabIndex={-1}
            aria-label="Cancel dimension change"
            onClick={cancel}
          >
            ×
          </button>
          <button
            type="button"
            tabIndex={-1}
            aria-label="Apply dimension change"
            disabled={!!problem}
            onClick={apply}
          >
            ✓
          </button>
        </div>
      )}
      {edit?.name && (
        <>
          <div className="dim-origin">
            {variants ? (
              <button
                className="dim-driver"
                title="Choose which value to change · Alt + ↑ ↓"
                type="button"
                tabIndex={-1}
                aria-expanded={expanded}
                aria-label={"Change source parameter, currently " + edit.name}
                onMouseDown={(e) => e.preventDefault()}
                onClick={() => expand(!expanded)}
              >
                <code>{edit.name}</code> ▾
              </button>
            ) : (
              <code>{edit.name}</code>
            )}
            <span title={edit.file}>
              {edit.external && edit.file
                ? edit.file
                    .split("/")
                    .pop()!
                    .replace(/\.slopifc$/, "") +
                  " · " +
                  edit.row
                : "Line " + edit.row}
            </span>
          </div>
          {expanded && variants && (
            <section className="dim-choices">
              {variants.map((v) => (
                <button
                  key={v.key}
                  type="button"
                  title={v.title}
                  tabIndex={-1}
                  aria-pressed={v.key === editing?.number}
                  onMouseDown={(e) => e.preventDefault()}
                  onClick={() => {
                    expand(false);
                    chooseSource(v.select());
                  }}
                >
                  <code>{v.name}</code>
                  <span>Line {v.row}</span>
                </button>
              ))}
            </section>
          )}
          {edit.after && (
            <div className="dim-change">
              <span>
                {edit.before} → {edit.after}
              </span>
              <span>
                {preview ? "Preview" : "Proposed"}
                {edit.reading && " · " + edit.reading}
              </span>
            </div>
          )}
        </>
      )}
      {minimum && (
        <>
          <div className="dim-measured">
            <span>
              {minimum.projected ? "Projected gap" : "Clearance"} ·{" "}
              {minimum.axis}
            </span>
            <strong>{value} mm</strong>
          </div>
          <div>
            <span>Minimum · line {minimum.line}</span>
            <span>{minimum.mm} mm</span>
          </div>
          {minimum.projected && (
            <small className="dim-names">
              The parts are offset. This rule checks only the {minimum.axis}{" "}
              direction.
            </small>
          )}
          <small className="dim-names">
            {minimum.first} ↔ {minimum.second}
          </small>
        </>
      )}
      {calc && !problem && !minimum && (
        <>
          <div className="dim-equation">
            <span>
              {calc.rows.map(([name, n], i) => (
                <span
                  key={i}
                  className={name === "Measured gap" ? "dim-measured" : ""}
                >
                  {n < 0 ? " − " : i ? " + " : ""}
                  {Number(Math.abs(n).toFixed(6))}
                </span>
              ))}
            </span>
            <strong>
              {calc.rows.length > 0 && "= "}
              {inMetres(calc.result)}
            </strong>
          </div>
          {calc.rows.map(([label, value], i) => (
            <div
              key={i}
              className={
                label === "Measured gap" ? "dim-term dim-measured" : "dim-term"
              }
            >
              <span>{label}</span>
              <span>
                {value < 0 ? "− " : i ? "+ " : ""}
                {inMetres(Math.abs(value))}
              </span>
            </div>
          ))}
          <div className="dim-sum">
            <code>{calc.name}</code>
            <strong>= {inMetres(calc.result)}</strong>
          </div>
          <small>{calc.note}</small>
        </>
      )}
      {problem && (
        <p className="dim-problem" role="alert">
          {problem}
          {edit?.suggestion && (
            <button
              type="button"
              className="dim-try"
              tabIndex={-1}
              title="Preview this value · Alt+Enter"
              aria-keyshortcuts="Alt+Enter"
              onClick={tryLimit}
            >
              Try {edit.suggestion.replace(/mm$/, " mm")}
            </button>
          )}
        </p>
      )}
      {!!editing?.others.length && !problem && (
        <small>
          Also affects {editing.others.length} other{" "}
          {editing.others.length === 1 ? "part" : "parts"}
        </small>
      )}
      {edit && (
        <small className="dim-help">
          {problem
            ? edit.suggestion
              ? "Alt+Enter to preview · Esc cancel"
              : "Change the value · Esc cancel"
            : `↑ ↓ ${edit.step ?? ""} mm · Enter apply · Esc cancel`}
        </small>
      )}
    </div>
  );
}

function Padlock({ locked }: { locked: boolean }) {
  return (
    <svg
      aria-hidden="true"
      width="12"
      height="12"
      viewBox="0 0 20 20"
      fill="none"
      stroke="currentColor"
      strokeWidth="1.8"
      strokeLinecap="round"
    >
      <rect
        x="4"
        y="9"
        width="12"
        height="9"
        rx="1.6"
        fill={locked ? "currentColor" : "none"}
      />
      <path
        d={
          locked ? "M6.5 9V6a3.5 3.5 0 0 1 7 0v3" : "M6.5 9V6a3.5 3.5 0 0 1 7 0"
        }
      />
      {locked && <path stroke="white" d="M10 13v1.5" />}
    </svg>
  );
}

// The numbers and the grips. Click a number to type another length, which also
// shows the grips at its ends. Drag one to measure from something else, or click
// it for the centre or the other edge.
export function Labels({
  handles,
  at,
  hover,
  placed,
  gripped,
}: {
  handles: Handles;
  at: React.RefObject<Placed>;
  hover: (others?: string[]) => void; // the products to show with it
  placed: React.RefObject<(dimensions: Handles) => void>;
  gripped: React.RefObject<Gripped | undefined>;
}) {
  // With the number that was behind the part when it was clicked.
  const [typing, setTyping] = useState<{ part: Part; replace: boolean }>();
  const [draft, setDraft] = useState("");
  const [over, setOver] = useState<string>();
  const [checking, setChecking] = useState(false);
  const [notice, setNotice] = useState<string>();
  useEffect(() => {
    if (!notice || checking) return;
    const id = setTimeout(() => setNotice(undefined), 5000);
    return () => clearTimeout(id);
  }, [notice, checking]);
  const [wrong, setWrong] = useState<string>();
  const [grip, setGrip] = useState<Gripped>();
  // The part that was clicked. Its ends keep their names when they are moved.
  const [chosen, choose] = useState<{ string: string; ends: string[] }>();
  const back = useRef<string>(undefined); // the number that gets the keys again
  const root = useRef<HTMLDivElement>(null);
  const parts = handles.strings.flatMap((s) => s.parts);
  const open = parts.find((p) => p.key === typing?.part.key && !p.pending);
  const { elements } = at.current;
  const keep = (key: string) => (element: HTMLElement | null) => {
    if (element) elements.set(key, element);
    else elements.delete(key);
  };
  useEffect(() => {
    if (open || !back.current) return;
    // Not if the keys have gone elsewhere meanwhile.
    const active = document.activeElement;
    if (active && active !== document.body && !active.matches(".viewer"))
      return void (back.current = undefined);
    const label = elements
      .get(back.current)
      ?.querySelector<HTMLButtonElement>("button.dim");
    // A number that is measured again takes the keys once it is back.
    if (!label || label.disabled) return;
    back.current = undefined;
    label.focus({ preventScroll: true });
  });
  // Nothing is under the mouse any more.
  useEffect(() => () => hover(undefined), [hover]);
  // A click anywhere else takes the grips away.
  useEffect(() => {
    if (!chosen) return;
    const away = (e: PointerEvent) => {
      if (!root.current?.contains(e.target as Node)) choose(undefined);
    };
    addEventListener("pointerdown", away, true);
    return () => removeEventListener("pointerdown", away, true);
  }, [chosen]);
  // A label is new when it turns into a field and back.
  useLayoutEffect(() => {
    gripped.current = grip;
    // The WebGL canvas renders in a different React root. On Escape its
    // previous frame may still contain the draft's dimension marks.
    placed.current(handles);
  });
  const use = (p?: Part, scroll?: boolean) => {
    setOver(p?.key);
    hover(p?.others);
    handles.point(p?.number, scroll);
  };
  const close = (key?: string) => {
    back.current = key;
    setTyping(undefined);
    setWrong(undefined);
    setNotice(undefined);
  };
  // A worker may find another possible input after a click. Freeze the
  // offered input and its explanation together for this edit.
  const active = open ? typing!.part : parts.find((p) => p.key === over);
  const edit = useMemo(() => typing?.part.plan?.(draft), [typing, draft]);
  const tryLimit = () => {
    if (!edit?.suggestion) return;
    setWrong(undefined);
    setDraft(edit.suggestion);
    requestAnimationFrame(() => {
      root.current?.querySelector<HTMLInputElement>("input.dim")?.select();
    });
  };
  const chooseSource = (part: Part) => {
    setTyping({ part, replace: false });
    setWrong(undefined);
    use(part, true);
  };
  const currentEdit = useRef<Edit>(undefined);
  const previewed = useRef<{
    edit: Edit;
    after?: string;
    restore?: () => void;
  }>(undefined);
  const restore = () => {
    previewed.current?.restore?.();
    previewed.current = undefined;
  };
  useEffect(() => restore, [typing]);
  useLayoutEffect(() => {
    currentEdit.current = edit;
    return () => {
      currentEdit.current = undefined;
    };
  }, [edit]);
  // Do not preview a previous keystroke or let a pending Enter apply after
  // Escape. The model and all its other dimensions use the checked scene.
  useEffect(() => {
    if (!edit?.check && !edit?.error) return restore();
    const timer = setTimeout(async () => {
      const checked: Checked = edit.error
        ? { error: edit.error }
        : await edit.check!();
      if (currentEdit.current !== edit) return;
      if (checked.error) {
        restore();
        setWrong(checked.error);
      } else {
        // Replace a good draft directly. Returning to the committed position
        // between arrow presses would make the window jump back and forth.
        previewed.current = {
          edit,
          after: checked.after,
          restore: checked.preview?.(),
        };
      }
    }, 240);
    return () => {
      clearTimeout(timer);
    };
  }, [edit]);
  const accept = async (key: string) => {
    if (edit?.error) return setWrong(edit.error);
    if (edit?.check) {
      const checked = await edit.check();
      if (currentEdit.current !== edit) return;
      const error = checked.error ?? checked.apply?.();
      if (error) return setWrong(error);
      currentEdit.current = undefined;
    }
    close(key);
    choose(undefined);
  };
  useEffect(() => {
    if (typing && !open) close();
  }, [typing, open]);
  const begin = (part: Part, initial?: string) => {
    const s = handles.strings.find((s) => s.parts.includes(part))!;
    const n = s.parts.indexOf(part);
    choose({ string: s.key, ends: [s.marks[n].id, s.marks[n + 1].id] });
    if (!part.ready) return;
    setNotice(undefined);
    setWrong(undefined);
    setDraft(initial ?? part.text);
    setTyping({ part, replace: initial === undefined });
  };
  const calc = active?.explain?.(open ? draft : undefined);
  const { describe } = handles;
  useEffect(() => {
    if (!active) return;
    describe?.(
      open && wrong ? undefined : active.explain?.(open ? draft : undefined),
      !!handles.preview && previewed.current?.edit === edit,
    );
  }, [active, describe, open, draft, wrong, handles.preview, edit]);
  useEffect(() => {
    if (!active) return;
    return () => describe?.();
  }, [!!active, describe]);
  const toggleLock = async (lock: DimensionLock) => {
    if (checking) return;
    if (open && draft !== typing?.part.text) {
      setNotice("Apply or cancel the edit before changing the lock.");
      return;
    }
    // The lock changes which source number a subsequent edit must use.
    if (open) close();
    choose(undefined);
    setChecking(true);
    setNotice("Checking the constraint…");
    try {
      const error = await lock.run();
      setNotice(
        error ??
          (lock.locked ? "Constraint removed." : "Dimension locked in Code."),
      );
    } catch (e) {
      setNotice(
        e instanceof Error ? e.message : "Could not change the constraint.",
      );
    } finally {
      setChecking(false);
    }
  };
  const take = (
    e: React.PointerEvent<HTMLButtonElement>,
    string: string,
    mark: string,
  ) => {
    if (e.button !== 0) return;
    e.preventDefault();
    const { left, top } = root.current!.getBoundingClientRect();
    const from = new THREE.Vector2(e.clientX, e.clientY);
    const targets = handles.targets(string);
    let now: Gripped | undefined;
    const move = (e: PointerEvent) => {
      const mouse = new THREE.Vector2(e.clientX, e.clientY);
      if (!now && mouse.distanceTo(from) < 4) return;
      const track = at.current.tracks.get(string);
      if (!track) return;
      mouse.sub(new THREE.Vector2(left, top));
      // The place that is nearest along the string.
      let target: Target | undefined,
        least = Infinity;
      for (const t of targets) {
        const p = track(t.at),
          q = track(t.at + 0.1);
        if (!p || !q) continue;
        const way = q.sub(p).normalize();
        const far = Math.abs(mouse.clone().sub(p).dot(way));
        if (far < least) [target, least] = [t, far];
      }
      now = { string, mark, target };
      setGrip(now);
    };
    gesture(move, (cancelled) => {
      setGrip(undefined);
      if (cancelled) return;
      if (!now) handles.turn(string, mark);
      else if (now.target) handles.put(string, mark, now.target);
    });
  };
  return (
    <div
      className="dims"
      ref={root}
      onKeyDown={(e) => {
        if (e.key === "Escape" && chosen) {
          choose(undefined);
          e.stopPropagation();
        }
      }}
    >
      {!handles.held &&
        handles.strings.map((s) =>
          s.marks
            .filter(
              (m) => chosen?.string === s.key && chosen.ends.includes(m.id),
            )
            .map((m) => (
              <button
                key={gripKey(s.key, m.id)}
                ref={keep(gripKey(s.key, m.id))}
                className={grip?.mark === m.id ? "grip held" : "grip"}
                title={`${m.name}\nDrag to measure from something else, click for the centre or the other edge`}
                onPointerDown={(e) => take(e, s.key, m.id)}
                onClick={(e) => {
                  // From the keyboard. The mouse is dealt with above.
                  if (!e.detail) handles.turn(s.key, m.id);
                }}
                // The field beside it keeps the keys.
                onMouseDown={(e) => e.preventDefault()}
              />
            )),
        )}
      {grip?.target && (
        <span className="dim name" ref={keep("name")}>
          {grip.target.name}
        </span>
      )}
      {parts.map((p) => {
        const lock = p.lock;
        const label =
          lock &&
          (lock.locked ? "Unlock " : "Lock ") +
            p.text +
            " mm between " +
            lock.from +
            " and " +
            lock.to +
            (lock.line ? " · line " + lock.line : "");
        return (
          <span
            key={p.key}
            ref={keep(p.key)}
            className={p === open ? "dim-pair editing" : "dim-pair"}
            onPointerEnter={() => {
              if (!open) use(p);
            }}
            onPointerLeave={() => {
              if (!open) use();
            }}
          >
            {p === open ? (
              <>
                {/* Preserve the original label's dimensions. The wider input
                  floats above it and never pushes a neighbouring string. */}
                <span className="dim dim-spacer" aria-hidden="true">
                  {typing!.part.text}
                </span>
                <input
                  className="dim"
                  aria-label={"Edit dimension in mm · " + typing!.part.title}
                  aria-invalid={!!wrong}
                  title={wrong}
                  value={draft}
                  style={{
                    width: Math.min(18, Math.max(5, draft.length + 0.5)) + "ch",
                  }}
                  onChange={(e) => {
                    setDraft(e.currentTarget.value);
                    setWrong(undefined);
                  }}
                  autoComplete="off"
                  enterKeyHint="done"
                  spellCheck={false}
                  autoFocus
                  onFocus={(e) => {
                    if (typing!.replace) e.target.select();
                    else e.target.setSelectionRange(draft.length, draft.length);
                    use(typing!.part, true);
                  }}
                  onBlur={() => {
                    use();
                    close();
                  }}
                  onKeyDown={(e) => {
                    if (e.nativeEvent.isComposing) return;
                    const part = typing!.part;
                    if (e.key === "Escape") {
                      e.preventDefault();
                      close(p.key);
                      choose(undefined);
                    } else if (
                      e.altKey &&
                      e.key === "Enter" &&
                      edit?.suggestion
                    ) {
                      e.preventDefault();
                      tryLimit();
                    } else if (
                      part.variants &&
                      e.altKey &&
                      (e.key === "ArrowUp" || e.key === "ArrowDown")
                    ) {
                      e.preventDefault();
                      const options = part.variants;
                      const i = options.findIndex((v) => v.key === part.number);
                      chooseSource(
                        options[
                          (i +
                            (e.key === "ArrowUp" ? -1 : 1) +
                            options.length) %
                            options.length
                        ].select(),
                      );
                    } else if (
                      part.step &&
                      (e.key === "ArrowUp" || e.key === "ArrowDown")
                    ) {
                      e.preventDefault();
                      const count =
                        (e.key === "ArrowUp" ? 1 : -1) * (e.shiftKey ? 10 : 1);
                      const next = part.step(e.currentTarget.value, count);
                      if (next !== undefined) {
                        setDraft(next);
                        setWrong(undefined);
                        const field = e.currentTarget;
                        requestAnimationFrame(() => {
                          if (document.activeElement === field) field.select();
                        });
                      }
                    } else if (
                      e.key === "Enter" ||
                      // Tab goes on by itself if there is nothing to take over.
                      (e.key === "Tab" && e.currentTarget.value !== part.text)
                    ) {
                      // Or the key is typed where the focus goes next: the editor.
                      e.preventDefault();
                      // Tab takes the keys to the number beside it.
                      const seen = parts.filter(
                        (q) =>
                          q.ready &&
                          elements.get(q.key)?.style.visibility !== "hidden",
                      );
                      const to = seen.indexOf(p) + (e.shiftKey ? -1 : 1);
                      void accept((e.key === "Tab" && seen[to]?.key) || p.key);
                    } else return;
                    e.stopPropagation();
                  }}
                />
              </>
            ) : (
              <button
                className={
                  "dim" +
                  (p.minimum ? " clearance" : "") +
                  (p.pending ? " pending" : "") +
                  (p.fixed ? " fixed" : "")
                }
                title={
                  p.minimum
                    ? `Minimum ${p.minimum.mm} mm · ${p.title}`
                    : p.title
                }
                aria-label={
                  p.minimum
                    ? `${p.minimum.projected ? "Projected gap" : "Clearance"} ${p.text} mm along ${p.minimum.axis}, minimum ${p.minimum.mm} mm between ${p.minimum.first} and ${p.minimum.second}`
                    : undefined
                }
                disabled={(!p.ready && !p.fixed) || p.pending || !!handles.held}
                onClick={() => begin(p)}
                onKeyDown={(e) => {
                  if (
                    !p.ready ||
                    e.ctrlKey ||
                    e.altKey ||
                    e.metaKey ||
                    !/^[0-9.,+*/(-]$/.test(e.key)
                  )
                    return;
                  e.preventDefault();
                  e.stopPropagation();
                  begin(p, e.key);
                }}
                onFocus={() => use(p, true)}
                onBlur={() => use()}
              >
                {p.text}
              </button>
            )}
            {lock && (
              <button
                type="button"
                className="dim-lock"
                aria-label={label}
                title={label}
                aria-pressed={lock.locked}
                disabled={checking || p.pending || !!handles.held}
                onMouseDown={(e) => e.preventDefault()}
                onFocus={() => use(p, true)}
                onBlur={() => use()}
                onClick={() => void toggleLock(lock)}
              >
                <Padlock locked={lock.locked} />
              </button>
            )}
          </span>
        );
      })}
      {(calc || open || active?.minimum) && (
        <Breakdown
          calc={calc}
          minimum={active?.minimum}
          value={open?.text ?? active?.text}
          editing={open && active}
          chooseSource={chooseSource}
          tryLimit={tryLimit}
          apply={() => open && void accept(open.key)}
          cancel={() => {
            close(open?.key);
            choose(undefined);
          }}
          edit={
            open &&
            (edit && handles.preview && previewed.current?.edit === edit
              ? { ...edit, after: previewed.current.after ?? edit.after }
              : edit)
          }
          preview={!!handles.preview && previewed.current?.edit === edit}
          problem={open && wrong}
        />
      )}
      {notice && <div role="status">{notice}</div>}
    </div>
  );
}
