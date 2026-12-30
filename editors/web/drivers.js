// What a number of the code is for an object, read from how the box around the
// object answers when the number is changed a little. Nothing here knows a
// function of the language. See "Dimensions on the model" in editor-tooling.md.
import { nudged } from "./lengths.js";

const noise = 2e-4; // metres. A box that changes by less has not changed.
const near = 0.03; // how far from one to one a response may be

const axes = [0, 1, 2];
export const isOpening = (kind) =>
  kind === "IfcDoor" || kind === "IfcWindow" || kind === "IfcOpeningElement";
const dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
const cross = (a, b) => [
  a[1] * b[2] - a[2] * b[1],
  a[2] * b[0] - a[0] * b[2],
  a[0] * b[1] - a[1] * b[0],
];

// The clicked product with the other parts of its whole. A wall is one object,
// a door is its frame and its leaf.
export function elementOf(products, guid) {
  const at = products.findIndex((p) => p.guid === guid);
  const whole = products[at]?.parent;
  if (whole == null) return at < 0 ? [] : [guid];
  const inside = (p) => {
    for (let up = p.parent; up != null; up = products[up].parent)
      if (up === whole) return true;
    return false;
  };
  return products.filter(inside).map((p) => p.guid);
}

// The same directions for every mesh that stands upright: the third points up.
function upright(frame) {
  const up = frame.findIndex((axis) => Math.abs(axis[2]) > 0.999);
  if (up < 0) return frame;
  const first = frame[(up + 1) % 3];
  const big = axes.reduce((a, b) =>
    Math.abs(first[b]) > Math.abs(first[a]) + 1e-9 ? b : a,
  );
  const x = first.map((v) => (first[big] < 0 ? -v : v));
  const z = [0, 0, 1];
  return [x, cross(z, x), z];
}
function boxOf(points, frame, box = { min: [], max: [] }) {
  for (const k of axes) {
    let low = box.min[k] ?? Infinity,
      high = box.max[k] ?? -Infinity;
    const [x, y, z] = frame[k];
    for (let i = 0; i < points.length; i += 3) {
      const at = points[i] * x + points[i + 1] * y + points[i + 2] * z;
      if (at < low) low = at;
      if (at > high) high = at;
    }
    box.min[k] = low;
    box.max[k] = high;
  }
  return box;
}
// The box around some products of a measured model, or nothing if one is gone.
export function boxIn(model, guids, frame) {
  const box = { min: [], max: [] };
  for (const guid of guids) {
    const product = model.get(guid);
    if (!product) return null;
    boxOf(product.points, frame, box);
  }
  return box;
}
// Measure the same references both when placing a label and when looking
// for the number that moves it. A casing's edge need not follow the jamb.
export function measuredBox(model, item, frame) {
  const box = boxIn(model, item.guids, frame);
  if (!box || !isOpening(item.kind)) return box;
  const opening = model.get(item.guids[0])?.opening;
  for (const k of axes) {
    const ends = k === 2 ? opening?.start_jamb : opening?.sill;
    if (!ends) continue;
    const length = Math.hypot(...ends[0].map((v, i) => v - ends[1][i]));
    const [a, b] = ends.map((p) => dot(p, frame[k]));
    if (length > 0 && Math.abs(b - a) >= length * (1 - 1e-9)) {
      box.min[k] = Math.min(a, b);
      box.max[k] = Math.max(a, b);
      (box.measured ??= [])[k] = true;
    }
  }
  return box;
}
// The directions in which the box around the products is smallest, of those
// that their meshes have. The first product's are taken when they are as good.
// A few are enough to choose from: the parts of one object mostly agree.
export function frameOf(model, guids) {
  let best, least;
  const seen = new Set();
  for (const guid of guids) {
    const frame = upright(model.get(guid).frame);
    const key = frame
      .flat()
      .map((v) => v.toFixed(3))
      .join();
    if (seen.has(key)) continue;
    if (seen.size >= 6) break;
    seen.add(key);
    const { min, max } = boxIn(model, guids, frame);
    const volume = axes.reduce((v, k) => v * (max[k] - min[k] + 1e-6), 1);
    if (least !== undefined && volume > least * 0.999) continue;
    best = frame;
    least = volume;
  }
  return best;
}

const moved = (a, b) =>
  axes.some(
    (k) =>
      Math.abs(a.min[k] - b.min[k]) > noise ||
      Math.abs(a.max[k] - b.max[k]) > noise,
  );
// The products that are not as they were, each seen in its own directions.
function changed(before, after, room) {
  const found = [];
  for (const [guid, product] of before) {
    if (product.grid || product.referenceOnly || product.room !== room)
      continue;
    const now = after.get(guid);
    if (now === product) continue;
    product.own ??= upright(product.frame);
    product.box ??= boxOf(product.points, product.own);
    if (
      !now ||
      now.room !== room ||
      moved(product.box, boxOf(now.points, product.own))
    )
      found.push(guid);
  }
  for (const [guid, product] of after)
    if (
      !product.grid &&
      !product.referenceOnly &&
      product.room === room &&
      before.get(guid)?.room !== room
    )
      found.push(guid);
  return found;
}

const stationary = { min: [0, 0, 0], max: [0, 0, 0] };
const still = (move) =>
  axes.every((k) => move.min[k] === 0 && move.max[k] === 0);

// How an object answers to one length that was changed by `by`. `min` and `max`
// are how far the faces of its box went, in metres. `moves` has the same for
// each of `items`, for a metre of the length. `lost` when the object is not all
// there any more.
export function answer(
  before,
  after,
  { guids, frame, items, guide },
  length,
  by,
) {
  // A changed wall angle can look like a different opening size when
  // projected on yesterday's axes. Don't use it to drive a distance.
  const nextFrame =
    guide && guide.every((g) => after.has(g)) ? frameOf(after, guide) : frame;
  const rotates = nextFrame.some((a, i) => dot(a, frame[i]) < 1 - 1e-9);
  const went = (guids, item) => {
    // Even a tiny tilt can add millimetres to a long mast's apparent
    // diameter. Measure its dimensions along its own axes in both builds.
    // A drag, in contrast, needs displacement in the original frame.
    const now = item
      ? measuredBox(after, item, nextFrame)
      : boxIn(after, guids, frame);
    if (!now) return null;
    const was = item
      ? measuredBox(before, item, frame)
      : boxIn(before, guids, frame);
    return {
      min: axes.map((k) => now.min[k] - was.min[k]),
      max: axes.map((k) => now.max[k] - was.max[k]),
    };
  };
  const own = new Set(guids);
  const mine = went(guids);
  let unchanged = mine && still(mine);
  const moves = new Map();
  const sizesOpening = new Set();
  for (const item of items) {
    const m = went(item.guids, item);
    if (!m) continue;
    if (still(m)) {
      // Keep the key. A stationary mark is different from a missing one.
      moves.set(item.id, stationary);
      continue;
    }
    unchanged = false;
    if (isOpening(item.kind))
      for (const k of axes)
        if (Math.abs((m.max[k] - m.min[k]) / by) > near) sizesOpening.add(k);
    moves.set(item.id, {
      min: m.min.map((d) => d / by),
      max: m.max.map((d) => d / by),
    });
  }
  // An edit elsewhere in the project can leave every mark exactly where
  // it was. Nothing here uses that number, even for an alternative input.
  if (unchanged && moves.size === items.length) return;
  return {
    length,
    by,
    lost: !mine,
    min: mine?.min ?? [0, 0, 0],
    max: mine?.max ?? [0, 0, 0],
    moves,
    rotates,
    sizesOpening,
    others: changed(before, after, before.get(guids[0]).room).filter(
      (guid) => !own.has(guid),
    ),
  };
}

// Asks what one length is for the object `{ guids, frame, items }`: builds the
// text with the length a little longer, or shorter where that does not build.
// `build` makes the measured model of a text. Nothing if neither builds.
export async function asked(
  build,
  before,
  sources,
  object,
  length,
  live = () => true,
) {
  // A test move can cut a member away at a hole in a repeated layout.
  // Prefer the opposite direction, then a small step, to keep both ends
  // of the measurements. A survey mark may need an even smaller step.
  const tolerance = object.survey?.tolerance;
  let survey = false;
  let partial;
  for (const small of [false, true]) {
    if (small && !partial && !(survey && tolerance > 0)) break;
    const cap = survey && tolerance > 0 ? tolerance / 2 : 0.0005;
    for (const back of [false, true]) {
      if (!live()) return;
      const tried = nudged(
        sources[length.file],
        length,
        back,
        small ? cap : undefined,
      );
      if (!tried) continue;
      const text = { ...sources, [length.file]: tried.text };
      const after = await build(text, tried.by).catch((error) => {
        if (error?.message?.includes("Survey check:")) survey = true;
        return null;
      });
      if (after) {
        const result = answer(before, after, object, length, tried.by);
        if (!result) return;
        if (small && survey) result.survey = true;
        if (!result.lost && result.moves.size === object.items.length)
          return result;
        if (
          !partial ||
          (partial.lost && !result.lost) ||
          (partial.lost === result.lost &&
            result.moves.size > partial.moves.size)
        )
          partial = result;
      }
    }
  }
  return partial;
}

// Whether a length changes the object at all.
export const sets = ({ lost, min, max }) =>
  lost || [...min, ...max].some((d) => Math.abs(d) > noise);
// The way the object goes as a whole, metre for metre with the length.
export function wayOf(
  { length, by, lost, min, max, sizesOpening, survey },
  frame,
) {
  if (lost || survey || !Number.isFinite(length.si)) return;
  // Moving a linked window by resizing the door is not a translation grip.
  if (sizesOpening?.size) return;
  if (axes.some((k) => Math.abs((max[k] - min[k]) / by) > near)) return;
  const way = axes.map((i) =>
    dot(min, [frame[0][i], frame[1][i], frame[2][i]]),
  );
  const far = Math.hypot(...way) / Math.abs(by);
  if (Math.abs(far - 1) > near) return;
  return way.map((v) => v / by / far);
}
