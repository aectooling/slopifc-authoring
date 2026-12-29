// What a number of the code is for an object, read from how the box around the
// object answers when the number is changed a little. Nothing here knows a
// function of the language. See "Dimensions on the model" in editor-tooling.md.
import { nudged } from "./lengths.js";

const noise = 2e-4; // metres. A box that changes by less has not changed.
const near = 0.03; // how far from one to one a response may be
const exact = 5e-4; // metres. Two places this close are one.
const most = 5; // dimensions on one object

const axes = [0, 1, 2];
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
export function changed(before, after) {
  const found = [];
  for (const [guid, product] of before) {
    product.own ??= upright(product.frame);
    product.box ??= boxOf(product.points, product.own);
    const now = after.get(guid);
    if (!now || moved(product.box, boxOf(now.points, product.own)))
      found.push(guid);
  }
  for (const guid of after.keys()) if (!before.has(guid)) found.push(guid);
  return found;
}

// How the box of the object answers to one length that was changed by `by`.
// `min` and `max` are how far its faces went, in metres. `lost` when the object
// is not all there any more.
export function answer(before, after, guids, frame, length, by) {
  const was = boxIn(before, guids, frame);
  const now = boxIn(after, guids, frame);
  const own = new Set(guids);
  return {
    length,
    by,
    lost: !now,
    min: now ? axes.map((k) => now.min[k] - was.min[k]) : [0, 0, 0],
    max: now ? axes.map((k) => now.max[k] - was.max[k]) : [0, 0, 0],
    others: changed(before, after).filter((guid) => !own.has(guid)),
  };
}

// Asks what one length is for the object `{ guids, frame }`: builds the text
// with the length a little longer, or shorter where that does not build.
// `build` makes the measured model of a text. Nothing if neither builds.
export async function asked(build, before, sources, { guids, frame }, length) {
  for (const back of [false, true]) {
    const tried = nudged(sources[length.file], length, back);
    if (!tried) continue;
    const text = { ...sources, [length.file]: tried.text };
    const after = await build(text).catch(() => null);
    if (after) return answer(before, after, guids, frame, length, tried.by);
  }
}

// Whether something is at a place along a direction: the origin of the model,
// or a face or the middle of a product that is not one of `guids`.
export function landmarks(model, guids) {
  const own = new Set(guids);
  return (place, along) => {
    const at = dot(place, along);
    if (Math.abs(at) < exact) return true;
    for (const [guid, { points }] of model) {
      if (own.has(guid)) continue;
      let low = Infinity,
        high = -Infinity;
      for (let i = 0; i < points.length; i += 3) {
        const p =
          points[i] * along[0] +
          points[i + 1] * along[1] +
          points[i + 2] * along[2];
        if (p < low) low = p;
        if (p > high) high = p;
      }
      if ([low, high, (low + high) / 2].some((p) => Math.abs(p - at) < exact))
        return true;
    }
    return false;
  };
}

// Sorts the answers into dimensions and into what else sets the object.
// A dimension has `lines`, the places in the model where it can be drawn. A
// position has `along`, the way the object goes when the number grows. It is
// drawn only if it starts from something, as `landmark` tells. One that is not
// drawn can still be dragged, unless it moves other objects too. `centre`,
// `axes`, `half` its size along them and `corners` are of the box, in the model.
export function read(box, frame, answers, landmark = () => true) {
  const extent = (k) => box.max[k] - box.min[k];
  const level = frame[2][2] > 0.999;
  const world = (c) =>
    axes.map((i) => dot(c, [frame[0][i], frame[1][i], frame[2][i]]));
  const centre = axes.map((k) => (box.min[k] + box.max[k]) / 2);
  const sizes = [],
    places = [],
    also = [];
  for (const a of answers) {
    const { length, by, min, max } = a;
    if (!a.lost && [...min, ...max].every((d) => Math.abs(d) < noise)) continue;
    const grow = (k) => (max[k] - min[k]) / by;
    if (!a.lost && Number.isFinite(length.si)) {
      const k = axes.find(
        (k) =>
          Math.abs(grow(k) - 1) < near &&
          Math.abs(extent(k) - length.si) < exact + 1e-5 * length.si,
      );
      if (k !== undefined) {
        sizes.push({ a, k });
        continue;
      }
      const way = world(min.map((d) => d / by));
      const far = Math.hypot(...way);
      if (
        axes.every((k) => Math.abs(grow(k)) < near) &&
        Math.abs(far - 1) < near
      ) {
        places.push({ a, along: way.map((v) => v / far) });
        continue;
      }
    }
    also.push(a);
  }
  // The part of the object that holds still on an axis when it grows there: 0
  // for its low face, 1 for its high face. The sizes on that axis say so first.
  const still = (k) => {
    const growing = [
      ...sizes.filter((s) => s.k === k).map((s) => s.a),
      ...also,
    ];
    for (const { min, max, lost } of growing) {
      const grown = max[k] - min[k];
      if (lost || Math.abs(grown) < noise) continue;
      const part = -min[k] / grown;
      if (part > -0.05 && part < 1.05) return Math.min(1, Math.max(0, part));
    }
    return 0.5;
  };
  const moves = places.map(({ a, along }) => {
    const local = frame.map((axis) => dot(axis, along));
    const k = axes.find((k) => Math.abs(local[k]) > 0.999);
    const at = [...centre];
    if (k !== undefined) at[k] = box.min[k] + still(k) * extent(k);
    // A length in plan is drawn at the foot.
    if (level && k !== 2 && Math.abs(along[2]) < 0.1) at[2] = box.min[2];
    const to = world(at);
    const from = to.map((v, i) => v - a.length.si * along[i]);
    const drawn = a.length.si > exact && landmark(from, along);
    return { ...a, along, to, lines: drawn ? [[from, to]] : [] };
  });
  const found = [
    ...moves.filter((m) => m.lines.length),
    ...sizes.map(({ a, k }) => {
      const [i, j] = axes.filter((axis) => axis !== k);
      const lines = [];
      for (const u of [box.min[i], box.max[i]])
        for (const v of [box.min[j], box.max[j]]) {
          const low = [],
            high = [];
          low[i] = high[i] = u;
          low[j] = high[j] = v;
          low[k] = box.min[k];
          high[k] = box.max[k];
          lines.push([world(low), world(high)]);
        }
      return { ...a, lines };
    }),
  ];
  return {
    dimensions: found.slice(0, most),
    also: [
      ...moves
        .filter((m) => !m.lines.length)
        .map((m) => ({ ...m, along: m.others.length ? undefined : m.along })),
      ...found.slice(most).map((d) => ({ ...d, lines: [] })),
      ...also.map((a) => ({ ...a, lines: [] })),
    ],
    centre: world(centre),
    axes: frame,
    half: axes.map((k) => extent(k) / 2),
    // The eight corners of the box. Two that differ in one bit share an edge.
    corners: Array.from({ length: 8 }, (_, n) =>
      world(axes.map((k) => ((n >> k) & 1 ? box.max[k] : box.min[k]))),
    ),
  };
}
