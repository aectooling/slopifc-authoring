// The strings of dimensions for an object: which edges, centres and grid lines
// they go through, and which number of the code sets each part of them.
// See "Dimensions on the model" in docs/editor-tooling.md.
import { boxIn } from "./drivers.js";

const same = 1e-3; // metres. Two places this close are one.
const near = 0.03; // a smaller rate is none
const noise = 0.005; // how far from a round rate a measured one may be
const row = 12; // members on each side, at most
const [low, middle, high] = [0, 1, 2]; // the sides of an item

const isOpening = (kind) => kind === "IfcDoor" || kind === "IfcWindow";
const isWall = (kind) => kind.startsWith("IfcWall");
const isMember = (kind) => /^Ifc(Column|Beam|Member|Pile)$/.test(kind);

// What a string can go through: a whole door, a wall, a post, a grid line.
export function itemsOf(products, model, room) {
  const items = new Map();
  for (const p of products) {
    if (model.get(p.guid)?.room !== room) continue;
    let up = p;
    while (up && !isOpening(up.kind)) up = products[up.parent];
    const { guid, name, kind, width, height } = up ?? p;
    const item = items.get(guid) ?? { id: guid, guids: [], name, kind };
    if (up) Object.assign(item, { width, height });
    else item.parent = p.parent ?? undefined;
    item.guids.push(p.guid);
    items.set(guid, item);
  }
  for (const [id, { grid }] of model)
    if (grid) items.set(id, { id, guids: [id], name: grid, kind: "grid" });
  return items;
}

// The wall that a door or a window is in. Its name leads to the opening.
const hostOf = (item, items) =>
  [...items.values()]
    .filter((w) => isWall(w.kind) && item.name.startsWith(w.name + "/"))
    .sort((a, b) => b.name.length - a.name.length)[0];
// The product that gives a string its directions.
export const leading = (item, items) =>
  isOpening(item.kind) ? (hostOf(item, items) ?? item) : item;

// Where things are along the directions of `frame`.
export function placing(model, frame) {
  const boxes = new Map();
  const box = (item) => {
    let b = boxes.get(item.id);
    if (!b) boxes.set(item.id, (b = boxIn(model, item.guids, frame)));
    return b;
  };
  const size = (item, k) => box(item).max[k] - box(item).min[k];
  // A sill may be wider than its window and hang below it. The opening counts.
  const at = ({ item, side }, k) => {
    let { min, max } = box(item);
    [min, max] = [min[k], max[k]];
    const own = k === 2 ? item.height : item.width;
    if (own && max - min > own && max - min < own + 0.5) {
      const over = max - min - own;
      min += k === 2 ? over : over / 2;
      max -= k === 2 ? 0 : over / 2;
    }
    return side === low ? min : side === high ? max : (min + max) / 2;
  };
  return { box, size, at };
}

// The strings for `own`, each as { key, k, marks, around, row }. A mark is an
// item and one of its sides, `k` the direction, `around` the box to stay clear
// of, and `row` 1 for the string outside of another.
export function stringsOf(own, items, place, upright) {
  const { box, size, at } = place;
  const all = [...items.values()].filter((i) => i.id !== own.id);
  const mid = (item, k) => at({ item, side: middle }, k);
  const mark = (item, side) => ({ item, side });
  const edges = (item) => [mark(item, low), mark(item, high)];
  const overlap = (a, b, k) =>
    Math.min(box(a).max[k], box(b).max[k]) -
    Math.max(box(a).min[k], box(b).min[k]);
  const longer = (item) => (size(item, 0) >= size(item, 1) ? 0 : 1);
  const mine = box(own);
  const strings = [];
  const add = (key, k, marks, around = mine, row = 0) =>
    strings.push({ key, k, marks, around, row });
  // The nearest face of a wall on either side.
  const between = (k, fits) => {
    const walls = all.filter((w) => isWall(w.kind) && fits(w));
    const nearest = (side, far) =>
      walls
        .map((w) => ({ m: mark(w, side), d: far(w) }))
        .filter(({ d }) => d > -same && d < 12)
        .sort((a, b) => a.d - b.d)
        .slice(0, 1)
        .map(({ m }) => m);
    return [
      ...nearest(high, (w) => mine.min[k] - box(w).max[k]),
      ...edges(own),
      ...nearest(low, (w) => box(w).min[k] - mine.max[k]),
    ];
  };
  const upwards = (item) =>
    size(item, 2) > 2 * Math.max(size(item, 0), size(item, 1));
  // Centre to centre, with the grid lines that have no member of their own.
  const centres = (k, fits) => {
    const members = all.filter(
      (m) => isMember(m.kind) && m.parent === own.parent && fits(m),
    );
    const from = mid(own, k);
    const sorted = (list) =>
      list.sort(
        (a, b) => Math.abs(mid(a, k) - from) - Math.abs(mid(b, k) - from),
      );
    const before = sorted(members.filter((m) => mid(m, k) < from - same)),
      after = sorted(members.filter((m) => mid(m, k) > from + same));
    const some = [...before.slice(0, row), own, ...after.slice(0, row)];
    const places = some.map((m) => mid(m, k));
    const lines = all.filter(
      (g) =>
        g.kind === "grid" &&
        size(g, k) < same &&
        size(g, 1 - k) > same &&
        places.every((p) => Math.abs(p - mid(g, k)) > 5 * same),
    );
    const inside = (g) =>
      mid(g, k) > Math.min(...places) && mid(g, k) < Math.max(...places);
    const beyond = (side, taken) =>
      taken.length ? [] : sorted(lines.filter(side)).slice(0, 1);
    return [
      ...some,
      ...lines.filter(inside),
      ...beyond((g) => mid(g, k) < from, before),
      ...beyond((g) => mid(g, k) > from, after),
    ].map((item) => mark(item, middle));
  };

  const host = isWall(own.kind)
    ? own
    : isOpening(own.kind) && hostOf(own, items);
  if (host && upright) {
    const k = longer(host),
      wall = box(host);
    const all = [...items.values()]
      .filter((i) => isOpening(i.kind) && hostOf(i, items) === host)
      .sort((a, b) => box(a).min[2] - box(b).min[2]);
    // Those of one storey: beside the object, or the lowest of a wall.
    const first = own === host ? all[0] : own;
    const openings = all.filter((i) => overlap(i, first, 2) > same);
    add("along", k, [...edges(host), ...openings.flatMap(edges)], wall);
    if (openings.length) add("whole", k, edges(host), wall, 1);
    if (own === host) {
      add("up", 2, edges(host));
      add(
        "across",
        1 - k,
        between(
          1 - k,
          (w) =>
            size(w, 1 - k) < size(w, k) &&
            overlap(w, own, k) > 0.1 &&
            overlap(w, own, 2) > 0.1,
        ),
      );
    } else {
      // Beside the opening, on the face of the wall.
      const around = { min: [...mine.min], max: [...mine.max] };
      around.min[1 - k] = wall.min[1 - k];
      around.max[1 - k] = wall.max[1 - k];
      add("up", 2, [...edges(host), ...edges(own)], around);
    }
  } else if (isMember(own.kind) && upright && upwards(own)) {
    for (const k of [0, 1])
      add(
        "row" + k,
        k,
        centres(
          k,
          (m) =>
            upwards(m) &&
            overlap(m, own, 2) > 0.1 &&
            Math.abs(mid(m, 1 - k) - mid(own, 1 - k)) <
              Math.max(0.05, size(own, 1 - k) / 2),
        ),
      );
    add("up", 2, edges(own));
  } else if (
    isMember(own.kind) &&
    upright &&
    size(own, longer(own)) > 2 * size(own, 2)
  ) {
    const k = longer(own);
    // From post to post, if it lies on some.
    const posts = all.filter(
      (m) =>
        isMember(m.kind) &&
        upwards(m) &&
        overlap(m, own, 1 - k) > 0 &&
        box(m).max[2] > mine.min[2] - 0.3 &&
        box(m).min[2] < mine.min[2] &&
        mid(m, k) > mine.min[k] - 0.3 &&
        mid(m, k) < mine.max[k] + 0.3,
    );
    add(
      "along",
      k,
      posts.length > 1 ? posts.map((m) => mark(m, middle)) : edges(own),
    );
    add(
      "row",
      1 - k,
      centres(
        1 - k,
        (m) =>
          longer(m) === k &&
          !upwards(m) &&
          overlap(m, own, k) > 0.1 &&
          Math.abs(mid(m, 2) - mid(own, 2)) < 0.1,
      ),
    );
  } else {
    const large = /^Ifc(Slab|Roof|Covering|CurtainWall)/.test(own.kind);
    for (const k of [0, 1])
      add(
        "side" + k,
        k,
        upright && !large && size(own, k) < 5
          ? between(
              k,
              (w) => overlap(w, own, 1 - k) > same && overlap(w, own, 2) > same,
            )
          : edges(own),
      );
    add("up", 2, edges(own));
  }
  return strings;
}

const idOf = ({ item, side }) => item.id + "@" + side;
// In order, and each place once: the side of the object itself before others.
export function sorted(marks, k, { at }, own) {
  const all = marks
    .map((m) => ({ ...m, id: idOf(m), at: at(m, k) }))
    .sort((a, b) => a.at - b.at);
  const kept = [];
  for (const m of all) {
    const last = kept.at(-1);
    if (!last || m.at - last.at > same) kept.push(m);
    else if (m.item === own && last.item !== own) kept[kept.length - 1] = m;
  }
  return kept;
}
// Everything that a string can be moved to, the nearest to the object first
// where several are at one place.
export function targets(own, items, k, place) {
  const { box, at } = place;
  const mine = box(own);
  const far = (item) =>
    [0, 1, 2].reduce((sum, a) => {
      const b = box(item);
      return (
        sum +
        (a === k
          ? 0
          : Math.max(0, b.min[a] - mine.max[a], mine.min[a] - b.max[a]))
      );
    }, 0);
  const whole = (i) =>
    i === own ||
    i.kind === "grid" ||
    isOpening(i.kind) ||
    isMember(i.kind) ||
    isWall(i.kind) ||
    i.kind === "IfcSpace" ||
    i.kind === "IfcSlab";
  const found = [...items.values()]
    .filter((i) => whole(i) && (i.parent === undefined || i === own))
    .filter((i) => k === 2 || i.kind === "grid" || beside(box(i), mine))
    .sort((a, b) => far(a) - far(b));
  const taken = new Set();
  return found
    .flatMap((item) => {
      const thin = box(item).max[k] - box(item).min[k] < same;
      return (thin ? [middle] : [low, middle, high]).map((side) => ({
        item,
        side,
        at: at({ item, side }, k),
      }));
    })
    .filter(({ at }) => {
      const key = Math.round(at / (5 * same));
      return !taken.has(key) && taken.add(key);
    });
}
const beside = (a, b) =>
  Math.min(a.max[2], b.max[2]) - Math.max(a.min[2], b.min[2]) > same;

// How far a mark goes for a metre that a number grows by.
export function rate(answer, { item, side }, k) {
  const move = answer.moves.get(item.id);
  if (!move) return 0;
  const by =
    side === low
      ? move.min[k]
      : side === high
        ? move.max[k]
        : (move.min[k] + move.max[k]) / 2;
  const round = Math.round(2 * by) / 2;
  return Math.abs(by - round) < noise ? round : by;
}
// The number to change when the part between two marks is typed, with how much
// the part grows for it. First comes one that moves the object itself and
// little else, one to one, and that is about as long as the part.
export function driverOf(answers, a, b, k, own) {
  let best,
    least = Infinity;
  for (const answer of answers) {
    if (answer.lost || !Number.isFinite(answer.length.si)) continue;
    const [from, to] = [rate(answer, a, k), rate(answer, b, k)];
    const grows = to - from;
    if (Math.abs(grows) < near) continue;
    const moves = [a, b].some(
      (m, i) => m.item === own && Math.abs([from, to][i]) > near,
    );
    const { si, order } = answer.length;
    const long = Math.abs(b.at - a.at);
    const cost =
      Math.min(1, Math.abs(long - Math.abs(si * grows)) / long) +
      (Math.abs(Math.abs(grows) - 1) < 1e-6 ? 0 : 1) +
      (moves ? 0 : 1) +
      Math.min(2.5, Math.log10(1 + answer.others.length)) +
      (order ?? 0) * 1e-6;
    if (cost < least) [best, least] = [{ answer, grows }, cost];
  }
  return best;
}
