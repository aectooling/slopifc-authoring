// Link the projected marks on a dimension string to authored geometric
// references. A pick on glass or a frame belongs to the opening itself.
import { rate } from "./spans.js";
import { isOpening } from "./drivers.js";

const dot = (a, b) => a.reduce((sum, x, i) => sum + x * b[i], 0);
const diff = (a, b) => a.map((x, i) => x - b[i]);
const near = (a, b) => Math.abs(a - b) < 0.00005; // mesh coordinates are Float32
const mm = (m) => Number((m * 1000).toFixed(4));
const xyz = ["x", "y", "z"];
const jamb = ["start_jamb", "end_jamb"];
const opening = (item) => isOpening(item.kind);
const caption = (item) =>
  item.kind === "IfcOpeningElement"
    ? "Opening"
    : item.kind === "IfcDoor"
      ? "Door"
      : "Window";
const normalized = (dir) => {
  const length = Math.hypot(...dir);
  if (length > 1e-8) return dir.map((n) => n / length);
};

// Two different spellings of the same plane should show a single lock.
function matches(side, name, feature) {
  if (side.name !== name) return false;
  if (!feature) return false;
  if (feature === side.feature || feature === side.bound) return true;
  const aliases = {
    start_jamb: ["left", "left_jamb"],
    end_jamb: ["right", "right_jamb"],
    sill: ["base", "bottom", "min_z"],
    head: ["top", "max_z"],
    min_x: ["left"],
    max_x: ["right"],
    min_y: ["front"],
    max_y: ["back"],
    top: ["max_z"],
    base: ["bottom", "min_z"],
  };
  return (
    aliases[side.feature]?.includes(feature) ||
    (side.point && aliases[side.bound]?.includes(feature))
  );
}
function lockedBy(r, a, b) {
  if (r.kind === "lock")
    return (
      matches(a, r.first, r.side + "_" + r.axis) &&
      matches(b, r.second, r.target + "_" + r.axis)
    );
  return (
    ["align", "constrain", "coincident"].includes(r.kind) &&
    matches(a, r.first, r.first_feature) &&
    matches(b, r.second, r.second_feature)
  );
}

export function referencesOf(scene) {
  const byName = new Map();
  for (const r of scene?.references ?? []) {
    if (!byName.has(r.name)) byName.set(r.name, new Map());
    byName.get(r.name).set(r.feature, r);
  }
  return byName;
}

function onWall(byName, name) {
  const wall = name.slice(0, name.lastIndexOf("/"));
  const start = byName.get(wall)?.get("start")?.a;
  const end = byName.get(wall)?.get("end")?.a;
  const point = byName.get(name)?.get("centre")?.a;
  if (!start || !end || !point) return;
  const normal = normalized(diff(end, start));
  if (!normal) return;
  const project = (p) => dot(diff(p, start), normal);
  const centre = project(point);
  return { wall, normal, centre, project };
}

// Follow horizontal ties along one wall. If the wall anchors the door and
// the door anchors the window, locking the far margin too would prevent
// changing the gap or either width. Keep the existing locks accessible.
function wallTies(rules) {
  const links = new Map();
  const connect = (a, b) => {
    if (!links.has(a)) links.set(a, new Set());
    links.get(a).add(b);
  };
  for (const r of rules ?? []) {
    const along =
      r.kind === "lock"
        ? r.axis !== "z"
        : ["constrain", "align", "coincident"].includes(r.kind) &&
          [r.first_feature, r.second_feature].every((f) =>
            /jamb|_(x|y)$|^(left|right|start|end)$/.test(f),
          );
    if (!along) continue;
    connect(r.first, r.second);
    connect(r.second, r.first);
  }
  return (a, b, wall) => {
    if (links.get(a)?.has(b)) return true;
    if (!wall) return false;
    const onWall = (name) =>
      name === wall ||
      (name.startsWith(wall + "/") && name.lastIndexOf("/") === wall.length);
    if (!onWall(a) || !onWall(b)) return false;
    const seen = new Set([a]);
    for (const name of seen) {
      for (const next of links.get(name) ?? []) {
        if (next === b) return true;
        if (onWall(next)) seen.add(next);
      }
    }
    return false;
  };
}

// What keeps an element where it is along an axis. The compiler answers from
// its solver whether one more rule could move it. An opening that stands on
// the base of its wall could only leave the floor, a decision for Code.
function holding(products, byName) {
  const free = new Map(
    products.filter((p) => p.free).map((p) => [p.anchor, p.free]),
  );
  const grounded = (name) => {
    const sill = byName.get(name)?.get("sill")?.a;
    const wall = name.slice(0, name.lastIndexOf("/"));
    const base = byName.get(wall)?.get("start")?.a;
    return sill && base && near(sill[2], base[2]);
  };
  return (name, axis) =>
    !(free.get(name) ?? [axis]).some((d) => Math.abs(dot(d, axis)) > 1e-6)
      ? "solver"
      : Math.abs(axis[2]) > 1 - 1e-9 && grounded(name)
        ? "floor"
        : undefined;
}

// Build once per selection, not on every probe of a possible source number.
export function measurements(scene, byName = referencesOf(scene)) {
  if (!scene?.references?.length) return () => undefined;
  const tied = wallTies(scene.constraints);
  const held = holding(scene.products, byName);
  const connected = new Set(
    (scene.feeds ?? []).flatMap((pair) =>
      pair.map((i) => scene.products[i]?.guid),
    ),
  );
  const walls = new Map(
    scene.products
      .filter((p) => p.kind.startsWith("IfcWall"))
      .map((p) => [p.anchor, p]),
  );
  function resolve(mark, axis) {
    const { item, side, at } = mark,
      name = item.anchor;
    const refs = byName.get(name);
    const wall = item.kind.startsWith("IfcWall");
    if (
      !refs ||
      item.kind === "grid" ||
      (item.parent !== undefined && !(wall && item.anchor === item.name))
    )
      return;
    const k = axis.findIndex((n) => Math.abs(Math.abs(n) - 1) < 1e-9);
    const bound =
      k < 0
        ? undefined
        : ["min", "centre", "max"][axis[k] > 0 ? side : 2 - side] +
          "_" +
          xyz[k];
    // A reversed view swaps the low and high marks, but the jamb names
    // always follow the original direction of the wall.
    const startsAt = (normal) =>
      dot(axis, normal) > 0 ? side === 0 : side === 2;
    const plane = (feature, normal, point) => {
      if (
        !point ||
        !normal ||
        Math.abs(dot(axis, normal)) < 1 - 1e-9 ||
        !near(at, dot(point, axis))
      )
        return;
      return { name, feature, bound, normal, at: dot(point, axis) };
    };
    if (opening(item) && side !== 1) {
      if (k === 2) {
        const feature = startsAt([0, 0, 1]) ? "sill" : "head";
        return plane(feature, [0, 0, 1], refs.get(feature)?.a);
      }
      const position = onWall(byName, name);
      if (!position) return;
      const { wall, normal, centre, project } = position;
      const edge = startsAt(normal) ? 0 : 1;
      const feature = jamb[edge];
      const ref = plane(feature, normal, refs.get(feature)?.a);
      if (!ref) return;
      return {
        ...ref,
        wall,
        centre,
        half: Math.abs(project(refs.get(feature).a) - centre),
        edge,
        label: caption(item),
        item,
        host: { id: walls.get(wall)?.guid },
        sense: Math.sign(dot(axis, normal)),
      };
    }
    if (wall && side !== 1) {
      if (k === 2) {
        // A roof cut has no single top plane. Only offer compiled datums.
        const feature = bound === "min_z" ? "base" : "top";
        return plane(feature, [0, 0, 1], refs.get(feature)?.a);
      }
      const start = refs.get("start")?.a,
        end = refs.get("end")?.a;
      if (start && end) {
        const normal = normalized(diff(end, start));
        if (normal && Math.abs(dot(axis, normal)) > 1 - 1e-9) {
          const feature = startsAt(normal) ? "start" : "end";
          // A wall endpoint is a point. It needs a plane on the other end.
          const ref = plane(feature, normal, refs.get(feature).a);
          return (
            ref && {
              ...ref,
              point: true,
              centre: feature === "start" ? 0 : dot(diff(end, start), normal),
            }
          );
        }
      }
    }
    if (!bound) return;
    const normal = [0, 0, 0];
    normal[k] = 1;
    const feature =
      bound === "min_z" ? "base" : bound === "max_z" ? "top" : bound;
    // The mesh uses Float32 world coordinates. At site scale even two
    // identical widths can differ there. Prefer the compiler's own planes
    // when they coincide with the mark that the user actually picked.
    const lower = refs.get(k === 2 ? "base" : "min_" + xyz[k])?.a;
    const upper = refs.get(k === 2 ? "top" : "max_" + xyz[k])?.a;
    const lo = lower && dot(lower, axis);
    const hi = upper && dot(upper, axis);
    const exact =
      side === 1 ? (lo + hi) / 2 : (side === 0) === axis[k] > 0 ? lo : hi;
    const close =
      Math.abs(at - exact) <= Math.max(0.00005, Math.abs(at) * 1e-7);
    return { name, feature, bound, normal, at: close ? exact : at };
  }
  return (left, right, axis, own) => {
    if (left.item.id === right.item.id) return;
    let a = resolve(left, axis),
      b = resolve(right, axis);
    if (!a || !b || a.name === b.name || (a.point && b.point)) return;
    // Keep the host or the other element still by default.
    const leftWall = left.item.kind.startsWith("IfcWall"),
      rightWall = right.item.kind.startsWith("IfcWall");
    if (
      b.point ||
      (!a.point && (leftWall !== rightWall ? rightWall : left.item === own))
    )
      [a, b] = [b, a];
    const rule = scene.constraints?.find(
      (r) => lockedBy(r, a, b) || lockedBy(r, b, a),
    );
    // A lock that can move neither side holds today's distance and then
    // refuses every later edit of the plan. One already in Code stays, so
    // that it can be unlocked.
    if (!rule) {
      const { normal } = a.point ? b : a;
      const still = held(b.name, normal);
      if (still && held(a.name, normal)) return;
      // The solver does not know of the floor and moves the second side first.
      if (still === "floor") [a, b] = [b, a];
    }
    const direction = dot(axis, a.point ? b.normal : a.normal);
    const distance = mm((b.at - a.at) * direction);
    // A feed-connected part is fixed by its ports. An extra lock can be
    // satisfied now yet leave the system impossible to adjust afterwards.
    if (!rule && (connected.has(left.item.id) || connected.has(right.item.id)))
      return;
    if (
      !rule &&
      (a.wall || b.wall || (opening(left.item) && opening(right.item))) &&
      Math.abs(axis[2]) < 1e-9 &&
      tied(a.name, b.name, a.wall ?? b.wall)
    )
      return;
    return { first: a, second: b, distance, rule };
  };
}

// Positions are relative to the host's start, including on a reversed wall.
// A width change isn't a translation and needs a different explanation.
function translation(side, driver, k) {
  if (!driver || !side.item) return;
  const { answer } = driver;
  const low = rate(answer, { item: side.item, side: 0 }, k);
  const high = rate(answer, { item: side.item, side: 2 }, k);
  if (Math.abs(low - high) > 0.005) return;
  const origin = rate(
    answer,
    { item: side.host, side: side.sense > 0 ? 0 : 2 },
    k,
  );
  return side.sense * (low - origin);
}

// Explain gaps between jambs or between a jamb and the end of its wall.
export function centreBreakdown(pair, driver, k, wanted, change) {
  if (!pair) return;
  let { first: a, second: b } = pair;
  if (a.point && a.name === b.wall && pair.rule?.centre_of === b.name) {
    const sign = a.feature === "start" ? 1 : -1;
    const gap = Math.abs(pair.distance) / 1000;
    if (
      b.edge !== (sign > 0 ? 0 : 1) ||
      !near(a.centre + sign * (gap + b.half), b.centre)
    )
      return;
    if (
      wanted !== undefined &&
      (!driver || !near(translation(b, driver, k), sign * driver.grows))
    )
      return;
    return {
      name: b.label + " centre",
      opening: b.name,
      binding: pair.rule.centre_binding,
      rule: pair.rule,
      result: a.centre + sign * ((wanted ?? gap) + b.half),
      rows: [
        ["Wall " + a.feature, a.centre],
        ["Measured gap", sign * (wanted ?? gap)],
        ["Half " + b.label.toLowerCase() + " width", sign * b.half],
      ],
      note: "From the wall start · gap locked on line " + pair.rule.line,
    };
  }
  if (!a.wall || a.wall !== b.wall || a.edge === b.edge) return;
  if (a.centre > b.centre) [a, b] = [b, a];
  if (a.edge !== 1 || b.edge !== 0) return;
  // A pin (or selecting the other opening after locking) can reverse the
  // direction. Ask the measured edit which opening actually translates.
  const left = translation(a, driver, k),
    right = translation(b, driver, k);
  const translates =
    driver &&
    left !== undefined &&
    right !== undefined &&
    near(right - left, driver.grows) &&
    (pair.rule?.centre_of || Math.min(Math.abs(left), Math.abs(right)) < 0.005);
  const fromRight = pair.rule?.centre_of
    ? pair.rule.centre_of === a.name
    : translates
      ? Math.abs(left) > Math.abs(right)
      : pair.second === a;
  const [fixed, moving] = fromRight ? [b, a] : [a, b];
  // Two windows on the same facade need distinct labels in the breakdown.
  const label = (side) => {
    if (fixed.label !== moving.label) return side.label;
    const local = side.name.split("/").pop().replaceAll("_", " ");
    return (
      local.charAt(0).toUpperCase() +
      local.slice(1) +
      " " +
      side.label.toLowerCase()
    );
  };
  const sign = fromRight ? -1 : 1;
  const gap = b.centre - b.half - (a.centre + a.half);
  if (!near(gap, Math.abs(pair.distance) / 1000)) return;
  // Use the solved gap for the resting label, not a rounded display value.
  const editing = wanted !== undefined;
  if (!editing) wanted = gap;
  else if (!translates) return;
  // A shared distance may move BOTH openings. For example the second
  // window follows the first by another copy of the very same pier.
  const by =
    change ?? (translates && driver.grows ? (wanted - gap) / driver.grows : 0);
  const start = fixed.centre + (by ? (fromRight ? right : left) * by : 0);
  const centre = start + sign * (fixed.half + wanted + moving.half);
  const length = driver?.answer.length;
  const driven =
    translates &&
    !pair.rule &&
    near(length.si, moving.centre) &&
    near(driver.grows, sign);
  // On a repeated facade the edit can be to a pitch or to an upstream
  // opening. In that case let the dimension explain the actual input.
  if (editing && !pair.rule && !driven) return;
  return {
    name: driven ? length.name : label(moving) + " centre",
    binding:
      pair.rule?.centre_of === moving.name
        ? pair.rule.centre_binding
        : driven && length.name === length.statement?.name
          ? { path: length.file, line: length.row }
          : undefined,
    rule: pair.rule,
    opening: moving.name,
    result: centre,
    rows: [
      [label(fixed) + " centre", start],
      ["Half " + label(fixed).toLowerCase() + " width", sign * fixed.half],
      ["Measured gap", sign * wanted],
      ["Half " + label(moving).toLowerCase() + " width", sign * moving.half],
    ],
    note:
      "From the wall start · " +
      (driven
        ? "line " + length.row
        : pair.rule
          ? "gap locked on line " + pair.rule.line
          : "solved position"),
  };
}

// The preview tells us which opening was solved, even when the requested
// gap was already satisfied. This works without selecting an object first.
export function solvedCentres(scene) {
  const rules =
    scene?.constraints?.filter((r) => r.centre_of && r.centre_binding) ?? [];
  if (!rules.length) return [];
  const refs = referencesOf(scene);
  const fills = new Map(
    scene.products.filter(opening).map((p) => [p.anchor, p]),
  );
  const side = (name, feature) => {
    const pos = onWall(refs, name);
    if (!pos) return;
    const { wall, centre, project } = pos;
    const label = fills.has(name) ? caption(fills.get(name)) : name;
    // Legacy locks name a world bounding face, including on reversed
    // walls. It is a jamb only where the wall runs along that axis.
    const edge = jamb.findIndex((f, i) => {
      const k = pos.normal.findIndex((x) => Math.abs(x) > 1 - 1e-9);
      const bound =
        k < 0
          ? undefined
          : ((i === 0) === pos.normal[k] > 0 ? "min_" : "max_") + xyz[k];
      return matches({ name, feature: f, bound }, name, feature);
    });
    const point = refs.get(name)?.get(jamb[edge])?.a;
    return {
      name,
      wall,
      centre,
      label,
      edge,
      half: point ? Math.abs(project(point) - centre) : undefined,
    };
  };
  const result = [];
  for (const rule of rules) {
    const first = side(
        rule.first,
        rule.first_feature ?? rule.side + "_" + rule.axis,
      ),
      second = side(
        rule.second,
        rule.second_feature ?? rule.target + "_" + rule.axis,
      );
    const moving = rule.centre_of === rule.first ? first : second;
    if (!moving) continue;
    const distance = mm(rule.distance);
    const calc =
      first &&
      second &&
      first.edge >= 0 &&
      second.edge >= 0 &&
      centreBreakdown({ first, second, rule, distance });
    // A wall end is measured from the same origin as the opening. Use
    // signed terms so the formula also reads correctly from the far end.
    const rows = [];
    const other = moving === first ? rule.second : rule.first;
    const end = moving === first ? rule.second_feature : rule.first_feature;
    if (
      other === moving.wall &&
      ["start", "end"].includes(end) &&
      moving.half !== undefined
    ) {
      const base = onWall(refs, moving.name).project(
        refs.get(other).get(end).a,
      );
      const half = moving.edge === 0 ? moving.half : -moving.half;
      const gap = moving.centre - base - half;
      if (near(Math.abs(gap), Math.abs(rule.distance))) {
        rows.push(
          ["Wall " + end, base],
          ["Measured gap", gap],
          ["Half " + moving.label.toLowerCase() + " width", half],
        );
      }
    }
    result.push(
      calc || {
        name: moving.label + " centre",
        opening: moving.name,
        binding: rule.centre_binding,
        rule,
        result: moving.centre,
        rows,
        note: "From the wall start · locked on line " + rule.line,
      },
    );
  }
  return result;
}
