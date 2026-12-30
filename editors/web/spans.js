// The strings of dimensions for an object: which edges, centres and grid lines
// they go through, and which number of the code sets each part of them.
// See "Dimensions on the model" in docs/editor-tooling.md.
import { measuredBox, isOpening } from "./drivers.js";

const same = 1e-3; // metres. Two places this close are one.
const near = 0.03; // a smaller rate is none
const noise = 0.0001; // preserve shallow slopes such as cos(4°)
const row = 12; // members on each side, at most
const [low, middle, high] = [0, 1, 2]; // the sides of an item

const isWall = (kind) => kind.startsWith("IfcWall");
const isMember = (kind) => /^Ifc(Column|Beam|Member|Pile)$/.test(kind);

// What a string can go through: a whole door, a wall, a post, a grid line.
export function itemsOf(products, model, room) {
  const items = new Map();
  for (const p of products) {
    if (model.get(p.guid)?.room !== room) continue;
    let up = p;
    while (up && !isOpening(up.kind)) up = products[up.parent];
    const { guid, name, kind, width, height, anchor } = up ?? p;
    const item = items.get(guid) ?? { id: guid, guids: [], name, kind, anchor };
    if (up) Object.assign(item, { width, height });
    else item.parent = p.parent ?? undefined;
    item.guids.push(p.guid);
    items.set(guid, item);
  }
  for (const [id, { grid }] of model)
    if (grid) items.set(id, { id, guids: [id], name: grid, kind: "grid" });
  return items;
}

// Walk back from the opening to the nearest wall in its path. Index each
// selection once, even when hundreds of openings share a building.
const wallNames = new WeakMap();
function hostOf(item, items) {
  let walls = wallNames.get(items);
  if (!walls) {
    walls = new Map();
    for (const w of items.values())
      if (isWall(w.kind) && !walls.has(w.name)) walls.set(w.name, w);
    wallNames.set(items, walls);
  }
  let path = item.name;
  while (path.includes("/")) {
    path = path.slice(0, path.lastIndexOf("/"));
    if (walls.has(path)) return walls.get(path);
  }
}
// The product that gives a string its directions.
export const leading = (item, items) =>
  isOpening(item.kind) ? (hostOf(item, items) ?? item) : item;

// Where things are along the directions of `frame`.
export function placing(model, frame) {
  const boxes = new Map();
  const box = (item) => {
    let b = boxes.get(item.id);
    if (!b) boxes.set(item.id, (b = measuredBox(model, item, frame)));
    return b;
  };
  const size = (item, k) => box(item).max[k] - box(item).min[k];
  // A sill may be wider than its window and hang below it. The opening counts.
  const at = ({ item, side }, k) => {
    let { min, max, measured } = box(item);
    [min, max] = [min[k], max[k]];
    const own = k === 2 ? item.height : item.width;
    if (!measured?.[k] && own && max - min > own && max - min < own + 0.5) {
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
    const prefix = host.name + "/";
    const all = [...items.values()]
      .filter(
        (i) =>
          isOpening(i.kind) &&
          i.name.startsWith(prefix) &&
          hostOf(i, items) === host,
      )
      .sort((a, b) => box(a).min[2] - box(b).min[2]);
    // Those of one storey: beside the object, or the lowest of a wall.
    const first = own === host ? all[0] : own;
    const openings = all.filter((i) => overlap(i, first, 2) > same);
    add("along", k, [...edges(host), ...openings.flatMap(edges)], wall);
    if (openings.length) add("whole", k, edges(host), wall, 1);
    if (own === host) {
      // Service holes can sit entirely above a door or a window.
      const holes = all.filter(
        (i) => i.kind === "IfcOpeningElement" && !openings.includes(i),
      );
      if (holes.length)
        add(
          "penetrations",
          k,
          [...edges(host), ...holes.flatMap(edges)],
          wall,
          2,
        );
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
// Bring authored clearances into the drawing. A minimum in world X/Y/Z
// only describes a span measured parallel to that axis. Keep a separate
// span if a nearer item would otherwise split or hide the required gap.
export function clearanceStrings(strings, own, items, frame, place, rules) {
  const checks = new Map();
  for (const r of rules ?? []) {
    if (r.kind !== "clearance" || !r.minimum) continue;
    const index = "xyz".indexOf(r.axis);
    const k = frame.findIndex((d) => Math.abs(d[index]) > 1 - 1e-9);
    if (k < 0) continue;
    const item = (name) =>
      [...items.values()].find((i) => i.name === name || i.anchor === name);
    const first = item(r.first),
      second = item(r.second);
    if (!first || !second || (first !== own && second !== own)) continue;
    const [a, b] = frame[k][index] > 0 ? [first, second] : [second, first];
    const marks = [
      { item: a, side: high },
      { item: b, side: low },
    ];
    const [from, to] = marks.map(idOf);
    const match = strings.some((s) => {
      if (s.k !== k) return false;
      const order = sorted(s.marks, k, place, own).map(idOf);
      const at = order.indexOf(from);
      return at !== -1 && order[at + 1] === to;
    });
    const id = k + " " + from + " " + to;
    if (!match)
      strings.push({
        key: "clearance " + id,
        k,
        marks,
        around: place.box(own),
        row: 1,
      });
    if (!checks.has(id) || checks.get(id).distance < r.distance) {
      // The rule measures along one axis. If the other extents are
      // disjoint, the gap is a projection, e.g. a tray above a pipe.
      const left = place.box(a),
        right = place.box(b);
      const projected = [0, 1, 2].some(
        (i) =>
          i !== k &&
          (left.max[i] < right.min[i] - same ||
            right.max[i] < left.min[i] - same),
      );
      checks.set(id, { ...r, projected });
    }
  }
  return (k, a, b) => checks.get(k + " " + a.id + " " + b.id);
}
// In order, and each place once: the side of the object itself before others.
export function sorted(marks, k, { at }, own) {
  const all = marks
    .map((m) => ({ ...m, id: idOf(m), at: at(m, k) }))
    .sort((a, b) => a.at - b.at);
  const kept = [];
  for (const m of all) {
    const last = kept.at(-1);
    if (!last || m.at - last.at > same) kept.push(m);
    // A jamb flush with its own wall end is still a measurable gap. Keep
    // the wall on the outside, including on a reversed host.
    else if (
      k !== 2 &&
      m.side === last.side &&
      m.side !== middle &&
      ((isWall(m.item.kind) &&
        isOpening(last.item.kind) &&
        last.item.anchor?.startsWith(m.item.anchor + "/")) ||
        (isWall(last.item.kind) &&
          isOpening(m.item.kind) &&
          m.item.anchor?.startsWith(last.item.anchor + "/")))
    ) {
      if (isWall(m.item.kind) === (m.side === low))
        kept.splice(kept.length - 1, 0, m);
      else kept.push(m);
    }
    // Touching jambs still define an editable gap of zero. Keep both,
    // with the ending edge of the earlier opening before the start edge.
    else if (
      k !== 2 &&
      m.side + last.side === 2 &&
      m.side !== middle &&
      isOpening(m.item.kind) &&
      isOpening(last.item.kind) &&
      m.item.id !== last.item.id &&
      m.item.anchor &&
      last.item.anchor &&
      m.item.anchor.split("/").slice(0, -1).join("/") ===
        last.item.anchor.split("/").slice(0, -1).join("/")
    ) {
      if (m.side === high) kept.splice(kept.length - 1, 0, m);
      else kept.push(m);
    } else if (m.item === own && last.item !== own) kept[kept.length - 1] = m;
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
    /^Ifc(Furniture|FurnishingElement|ElectricAppliance|SanitaryTerminal|Covering|DuctSegment|PipeSegment|CableCarrierSegment|AirTerminal|UnitaryEquipment|FlowSegment|Valve|Pump|Fan|Tank)$/.test(
      i.kind,
    ) ||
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
function resizes(answer, item, k) {
  return (
    Math.abs(
      rate(answer, { item, side: low }, k) -
        rate(answer, { item, side: high }, k),
    ) > near
  );
}
export function distanceOf(length, rule) {
  const source = rule?.distance_source;
  return (
    source &&
    length.file === source.path &&
    length.row === source.line &&
    (source.column === length.column ||
      // A unary minus is a separate token. The compiler points to the
      // digits, but editing a signed distance must replace the sign too.
      (length.digits.startsWith("-") && source.column === length.column + 1) ||
      (source.column === 1 && length.name === length.statement?.name))
  );
}

// A literal the same size as a dimension is a good question to ask the
// compiler. Equality alone never establishes which number to edit.
export const matchesSpan = (length, a, b) =>
  Math.abs(Math.abs(length.si) - (b.at - a.at)) < 0.00005;

// The solver already identified the source of this exact signed distance.
// Its magnitude is the dimension. At zero only the probe can tell which
// way to move. Don't infer translations or drag handles from the rule.
export function declaredDistance(length, rule, a, b) {
  if (
    !rule?.centre_of ||
    rule.minimum ||
    !distanceOf(length, rule) ||
    !matchesSpan(length, a, b) ||
    Math.abs(length.si) < same ||
    Math.abs(Math.abs(length.si) - Math.abs(rule.distance)) > 1e-9
  )
    return;
  return {
    declared: true,
    answer: { length, others: [], moves: new Map() },
    grows: Math.sign(length.si),
  };
}

// The number to change when the part between two marks is typed, with how much
// the part grows for it. First comes one that moves the object itself and
// little else, one to one, and that is about as long as the part.
export function driverOf(answers, a, b, k, own, pair) {
  const choices = [];
  for (const answer of answers) {
    if (answer.lost || answer.rotates || !Number.isFinite(answer.length.si))
      continue;
    // An absent edge is different from an edge which stayed put.
    if (!answer.moves.has(a.item.id) || !answer.moves.has(b.item.id)) continue;
    const [from, to] = [rate(answer, a, k), rate(answer, b, k)];
    const grows = to - from;
    if (Math.abs(grows) < near) continue;
    const moves = [a, b].some(
      (m, i) => m.item === own && Math.abs([from, to][i]) > near,
    );
    const { si, order, name, statement, offset, constrained } = answer.length;
    const named = name === statement?.name;
    // A gap that is already constrained belongs to its declared distance.
    // Otherwise prefer sliding an object to resizing it, and preserve the
    // origin and local offsets in expressions such as centre - 270mm.
    if (distanceOf(answer.length, pair?.rule)) return { answer, grows };
    const resize =
      k !== 2 &&
      a.item !== b.item &&
      (answer.sizesOpening?.has(k) ||
        (!isWall(own.kind) &&
          (a.item === own || b.item === own) &&
          resizes(answer, own, k)));
    const long = Math.abs(b.at - a.at);
    const cost =
      Math.min(
        1,
        Math.abs(long - Math.abs(si * grows)) / Math.max(long, same),
      ) +
      (Math.abs(Math.abs(grows) - 1) < 1e-6 ? 0 : 1) +
      (moves ? 0 : 1.25) +
      (resize ? 3 : 0) +
      (constrained ? 2 : 0) +
      (named ? 0 : 1.3) +
      (si === 0 && !named ? 3 : offset && k !== 2 ? 1.5 : 0) +
      Math.min(2.5, Math.log10(1 + answer.others.length)) +
      (order ?? 0) * 1e-6;
    choices.push({ answer, grows, cost, resize, moves });
  }
  if (!choices.length) return;
  choices.sort((a, b) => a.cost - b.cost);
  const [best, ...others] = choices;
  const alternatives = others
    .filter(({ answer }) => {
      const l = answer.length;
      return !l.constrained && (l.si !== 0 || l.name === l.statement?.name);
    })
    .slice(0, 5);
  return { ...best, alternatives };
}
