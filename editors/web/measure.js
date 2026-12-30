// Where each product of a preview frame is: the corners of its meshes in the
// model, and the directions of its first mesh. See scene.ts for the frame.
const few = 256; // a larger mesh counts as the box around it

// A different selection needs different axes and witness lines, but trying
// the same source edit still produces the same measured model. Keep only the
// changes to this build. Repeated bays often make the same edit to hundreds
// of meshes. Share the change when it reproduces every coordinate exactly.
const samePoints = (a, b) => {
  if (a === b) return true;
  if (!a || !b || a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) if (!Object.is(a[i], b[i])) return false;
  return true;
};
const sameRows = (a, b) =>
  a === b ||
  (a && b && a.length === b.length && a.every((v, i) => samePoints(v, b[i])));
function sameInfo(a, b) {
  return (
    ["grid", "room", "referenceOnly"].every(
      (k) => Object.hasOwn(a, k) === Object.hasOwn(b, k),
    ) &&
    a.grid === b.grid &&
    a.room === b.room &&
    a.referenceOnly === b.referenceOnly &&
    sameRows(a.frame, b.frame)
  );
}
function sameOpening(a, b) {
  const x = a.opening,
    y = b.opening;
  if (Object.hasOwn(a, "opening") !== Object.hasOwn(b, "opening")) return false;
  return (
    x === y ||
    (!!x &&
      !!y &&
      ["sill", "start_jamb"].every(
        (k) =>
          Object.hasOwn(x, k) === Object.hasOwn(y, k) && sameRows(x[k], y[k]),
      ))
  );
}
const absent = Symbol("no opening");

function restored(base, { delta, indices }) {
  if (indices) {
    const points = base.slice();
    for (let j = 0; j < indices.length; j++) points[indices[j]] += delta[j];
    return points;
  }
  const points = new Float64Array(base.length);
  for (let i = 0; i < points.length; i++)
    points[i] = base[i] + delta[i % delta.length];
  return points;
}

// A repeated translation costs three doubles, even on a detailed mesh.
// For a change of shape, repeated instances may share a longer sequence.
// The first point is just a lookup key. Check every coordinate before
// sharing, including rounding at large offsets and the sign of zero.
function movement(a, b, byStart, groups) {
  if (a.length !== b.length || a.length < 3) return;
  const shift = [b[0] - a[0], b[1] - a[1], b[2] - a[2]];
  const key = a.length + "/" + shift.join("/");
  const fits = (delta) => {
    for (let i = 0; i < a.length; i++) {
      const by = delta[i % delta.length];
      if (!Object.is(a[i] + by, b[i]) || (by === 0 && !Object.is(a[i], b[i])))
        return false;
    }
    return true;
  };
  const known = byStart.get(key);
  if (known && fits(known.delta)) return known;
  const delta = fits(shift) ? shift : b.map((v, i) => v - a[i]);
  if (delta !== shift && !fits(delta)) return;
  const entry = { ids: [], delta };
  byStart.set(key, entry);
  groups.push(entry);
  return entry;
}

function changes(base, after, budget) {
  const deleted = [],
    changed = [],
    groups = [],
    byStart = new Map(),
    openings = new Map(),
    planes = new Set();
  let size = 256;
  for (const id of base.keys())
    if (!after.has(id)) {
      deleted.push(id);
      size += 32;
    }
  for (const [id, p] of after) {
    if (size > budget) return;
    const was = base.get(id);
    if (was === p) continue;
    const same = was && samePoints(was.points, p.points);
    if (was && sameInfo(was, p)) {
      if (!sameOpening(was, p)) {
        // The jamb references of a whole opening are shared by its parts.
        const cut = p.opening;
        if (cut && !planes.has(cut)) {
          size += 512;
          planes.add(cut);
        }
        openings.set(id, Object.hasOwn(p, "opening") ? cut : absent);
        size += 48;
      }
      if (same) continue;
      const entry = movement(was.points, p.points, byStart, groups);
      if (entry) {
        if (!entry.ids.length) size += 256 + entry.delta.length * 8;
        size += 16;
        entry.ids.push(id);
        continue;
      }
    }
    // Keep changed planes even on identical meshes. If subtraction lost
    // precision or the topology changed, retain the worker's exact values.
    const points = same ? was.points : p.points;
    const frame = was && sameRows(was.frame, p.frame) ? was.frame : p.frame;
    changed.push([id, { ...p, points, frame }]);
    size +=
      256 +
      (same ? 0 : points.byteLength) +
      (frame === was?.frame ? 0 : 384) +
      (p.opening ? 512 : 0);
  }
  // A line of bays can resize just one face of each box. Keep the
  // coordinates that move, leaving every other point in the base buffer.
  for (const g of groups) {
    const { delta } = g;
    if (delta.length < 48) continue;
    const count = delta.reduce((n, d) => n + Number(d !== 0), 0);
    const Index = delta.length <= 65536 ? Uint16Array : Uint32Array;
    const smaller = count * (8 + Index.BYTES_PER_ELEMENT) + 128;
    if (smaller >= delta.byteLength) continue;
    size -= delta.byteLength - smaller;
    g.indices = new Index(count);
    g.delta = new Float64Array(count);
    for (let i = 0, j = 0; i < delta.length; i++)
      if (delta[i] !== 0) {
        g.indices[j] = i;
        g.delta[j++] = delta[i];
      }
  }
  if (size > budget) return;
  return { size, deleted, changed, groups, openings, hits: 0 };
}

function replay(base, entry) {
  const { changed, deleted, groups } = entry;
  if (
    !changed.length &&
    !deleted.length &&
    !groups.length &&
    !entry.openings.size
  )
    return base;
  const next = new Map(base);
  for (const id of deleted) next.delete(id);
  for (const [id, p] of changed) next.set(id, p);
  for (const group of groups)
    for (const id of group.ids) {
      // The base model may already have cached bounds in its own axes.
      const { box, own, points, ...info } = base.get(id);
      next.set(id, { ...info, points: restored(points, group) });
    }
  for (const [id, cut] of entry.openings) {
    const { box, own, opening, ...info } = next.get(id);
    if (cut !== absent) info.opening = cut;
    next.set(id, info);
  }
  return next;
}

export function reuseMeasurements(base, budget = 16 * 1024 * 1024) {
  const saved = new Map(),
    pending = new Map();
  let room = budget;
  function save(key, entry) {
    // On repeated scans an LRU can evict each answer just before we use
    // it. Prefer entries saving more builds for the same space.
    if (room < entry.size) {
      const weight = ([, e]) => e.size / (1 + e.hits);
      const victims = [...saved]
        .filter((v) => weight(v) > entry.size)
        .sort((a, b) => weight(b) - weight(a));
      if (victims.reduce((s, [, v]) => s + v.size, room) < entry.size) return;
      for (const [k, v] of victims) {
        saved.delete(k);
        room += v.size;
        if (room >= entry.size) break;
      }
    }
    room -= entry.size;
    saved.set(key, entry);
  }
  async function measured(key, build) {
    const after = await build();
    if (!(after instanceof Map) || !(budget > 0)) return after;
    const entry = changes(base, after, budget);
    if (entry) {
      entry.size += String(key).length * 2;
      if (entry.size <= budget) save(key, entry);
    }
    return after;
  }
  // Join an in-flight trial even if another product was clicked. A failed
  // trial can be retried and is never stored as a successful measurement.
  return (key, build) => {
    const known = saved.get(key);
    if (known) {
      known.hits++;
      return Promise.resolve(replay(base, known));
    }
    if (!pending.has(key))
      pending.set(
        key,
        measured(key, build).finally(() => pending.delete(key)),
      );
    return pending.get(key);
  };
}

// A trial can return a complete measurement or just replacement groups.
// Grids are project datums, so they are always sent afresh.
export function measuredChanges(data) {
  const size = new DataView(data).getUint32(0, true);
  const h = JSON.parse(new TextDecoder().decode(new Uint8Array(data, 4, size)));
  const products = measure(data, h);
  return h.removed ? { removed: h.removed, products } : products;
}

export function overlay(base, trial) {
  if (trial instanceof Map) return trial;
  const next = new Map(base);
  for (const id of trial.removed) next.delete(id);
  for (const [id, product] of base) if (product.grid) next.delete(id);
  for (const [id, product] of trial.products) next.set(id, product);
  // If only datums and openings survive, let the full measurement report
  // the empty drawing, just as a normal preview would.
  for (const p of next.values()) if (!p.grid && !p.referenceOnly) return next;
}

// The page has already parsed this header to draw the scene. In large
// buildings it can contain tens of thousands of reference planes.
export function measure(data, header, { lazy = false } = {}) {
  const size = new DataView(data).getUint32(0, true);
  const h =
    header ??
    JSON.parse(new TextDecoder().decode(new Uint8Array(data, 4, size)));
  let offset = 4 + size;
  const blocks = h.lengths.map((n) => {
    const start = offset;
    offset += n * 4;
    return start;
  });
  const uint = (i) => new Uint32Array(data, blocks[i], h.lengths[i]);
  const floats = (i) => new Float32Array(data, blocks[i], h.lengths[i]);
  const base = h.vertices + h.indices;
  const geo = uint(base),
    entity = uint(base + 2),
    matrices = floats(base + 3);
  const chunks = [];
  // The points of each mesh, in its own directions.
  const meshes = h.meshes.map(([chunk, first, count]) => {
    const all = (chunks[chunk] ??= floats(chunk));
    const points = [];
    if (count <= few)
      for (let i = first; i < first + count; i++)
        points.push(all[6 * i], all[6 * i + 1], all[6 * i + 2]);
    else {
      const min = [Infinity, Infinity, Infinity],
        max = [-Infinity, -Infinity, -Infinity];
      for (let i = first; i < first + count; i++)
        for (let k = 0; k < 3; k++) {
          min[k] = Math.min(min[k], all[6 * i + k]);
          max[k] = Math.max(max[k], all[6 * i + k]);
        }
      for (let c = 0; c < 8; c++)
        points.push(
          (c & 1 ? max : min)[0],
          (c & 2 ? max : min)[1],
          (c & 4 ? max : min)[2],
        );
    }
    return points;
  });
  // Retain the actual wall cut in probes too. Their mesh bounds can include
  // projecting sills, shutters or a swung leaf.
  const openings = new Map();
  for (const { name, feature, a, b } of h.references ?? []) {
    if (feature !== "sill" && feature !== "start_jamb") continue;
    if (!openings.has(name)) openings.set(name, {});
    openings.get(name)[feature] = [a, b];
  }
  // Link each product's instances in draw order. A selection usually needs
  // only a few of them, even when the building contains thousands of copies.
  const first = new Int32Array(h.products.length).fill(-1);
  const next = new Int32Array(geo.length);
  const sizes = new Uint32Array(h.products.length);
  for (let i = geo.length - 1; i >= 0; i--) {
    const id = entity[i];
    next[i] = first[id];
    first[id] = i;
    sizes[id] += meshes[geo[i]].length;
  }
  const frameOf = (i) => {
    const axis = (k) => {
      const at = 16 * i + 4 * k;
      const v = [matrices[at], matrices[at + 1], matrices[at + 2]];
      const length = Math.hypot(...v) || 1;
      return v.map((x) => x / length);
    };
    return [axis(0), axis(1), axis(2)];
  };
  const pointsOf = (i) => {
    const points = new Float64Array(sizes[entity[i]]);
    let at = 0;
    for (; i !== -1; i = next[i]) {
      const m = matrices.subarray(i * 16, i * 16 + 16);
      const local = meshes[geo[i]];
      for (let k = 0; k < local.length; k += 3) {
        const x = local[k],
          y = local[k + 1],
          z = local[k + 2];
        points[at++] = m[0] * x + m[4] * y + m[8] * z + m[12];
        points[at++] = m[1] * x + m[5] * y + m[9] * z + m[13];
        points[at++] = m[2] * x + m[6] * y + m[10] * z + m[14];
      }
    }
    return points;
  };
  const deferred = (i) => {
    let points, frame;
    return {
      get points() {
        return (points ??= pointsOf(i));
      },
      get frame() {
        return (frame ??= frameOf(i));
      },
    };
  };
  const found = new Map();
  for (let i = 0; i < geo.length; i++) {
    if (first[entity[i]] !== i) continue;
    const { guid, kind, anchor } = h.products[entity[i]];
    const product = lazy
      ? deferred(i)
      : { points: pointsOf(i), frame: frameOf(i) };
    product.room = kind === "IfcSpace";
    if (openings.has(anchor)) product.opening = openings.get(anchor);
    found.set(guid, product);
  }
  // Unfilled passages and service penetrations have no visible mesh. Use
  // their jambs as reference geometry, once per cut even if it has a fill.
  const fills = new Set(
    h.products
      .filter((p) => p.kind === "IfcDoor" || p.kind === "IfcWindow")
      .map((p) => p.anchor),
  );
  for (const { guid, kind, anchor } of h.products) {
    if (kind !== "IfcOpeningElement" || fills.has(anchor) || found.has(guid))
      continue;
    const opening = openings.get(anchor);
    if (!opening?.sill || !opening.start_jamb) continue;
    const [a, b] = opening.sill;
    const [c, d] = opening.start_jamb;
    const offset = d.map((v, i) => v - c[i]);
    const angle = Math.atan2(b[1] - a[1], b[0] - a[0]);
    const x = Math.cos(angle),
      y = Math.sin(angle);
    found.set(guid, {
      points: Float64Array.of(
        ...a,
        ...b,
        ...a.map((v, i) => v + offset[i]),
        ...b.map((v, i) => v + offset[i]),
      ),
      frame: [
        [x, y, 0],
        [-y, x, 0],
        [0, 0, 1],
      ],
      opening,
      room: false,
      referenceOnly: true,
    });
  }
  // A grid line is a thing to measure from, as its two ends.
  for (const g of h.coordinates?.grids ?? []) {
    const [u, v] = g.x_axis;
    const at = (x, y) => [
      g.origin[0] + u * x - v * y,
      g.origin[1] + v * x + u * y,
      g.elevation,
    ];
    const put = (family, tag, points) =>
      found.set(`grid:${g.name}/${family}/${tag}`, {
        points: Float64Array.from(points),
        frame: [
          [u, v, 0],
          [-v, u, 0],
          [0, 0, 1],
        ],
        grid: "grid " + tag,
      });
    // The axes can go down as well as up.
    const ends = (axes) => {
      const all = axes.map((a) => a.offset);
      return [Math.min(...all) - 1, Math.max(...all) + 1];
    };
    if (!g.x.length || !g.y.length) continue;
    for (const { tag, offset } of g.x)
      put(
        "x",
        tag,
        ends(g.y).flatMap((y) => at(offset, y)),
      );
    for (const { tag, offset } of g.y)
      put(
        "y",
        tag,
        ends(g.x).flatMap((x) => at(x, offset)),
      );
  }
  return found;
}
