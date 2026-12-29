// Where each product of a preview frame is: the corners of its meshes in the
// model, and the directions of its first mesh. See scene.ts for the frame.
const few = 256; // a larger mesh counts as the box around it

export function measure(data) {
  const size = new DataView(data).getUint32(0, true);
  const h = JSON.parse(new TextDecoder().decode(new Uint8Array(data, 4, size)));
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
  const found = new Map();
  for (let i = 0; i < geo.length; i++) {
    const m = matrices.subarray(i * 16, i * 16 + 16);
    const { guid, kind } = h.products[entity[i]];
    let product = found.get(guid);
    if (!product) {
      const axis = (k) => {
        const v = [m[4 * k], m[4 * k + 1], m[4 * k + 2]];
        const length = Math.hypot(...v) || 1;
        return v.map((x) => x / length);
      };
      product = {
        points: [],
        frame: [axis(0), axis(1), axis(2)],
        room: kind === "IfcSpace",
      };
      found.set(guid, product);
    }
    const local = meshes[geo[i]];
    for (let k = 0; k < local.length; k += 3) {
      const x = local[k],
        y = local[k + 1],
        z = local[k + 2];
      product.points.push(
        m[0] * x + m[4] * y + m[8] * z + m[12],
        m[1] * x + m[5] * y + m[9] * z + m[13],
        m[2] * x + m[6] * y + m[10] * z + m[14],
      );
    }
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
        points,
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
  // Typed arrays cross from the worker to the page quickly.
  for (const product of found.values())
    product.points = Float64Array.from(product.points);
  return found;
}
