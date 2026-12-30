import * as THREE from "three";
import type { XYZ } from "./datums";

export type Source = { path: string; line: number; column: number };
// Stable, authored names. A point repeats its location, and one feature may
// have several pickable segments (e.g. both sides of a window jamb).
export type GeometricReference = {
  name: string;
  feature: string;
  a: XYZ;
  b: XYZ;
};
export type Product = {
  id: number;
  guid: string;
  name: string;
  kind: string;
  source: Source | null;
  caller: Source | null; // the user's call, when a library made the product
  exact: boolean;
  anchor?: string | null;
  dimensions?: string[] | null;
  // Unit directions in which one more rule could still move it. None if held.
  free?: XYZ[] | null;
  width?: number | null;
  height?: number | null;
  built?: number | null; // the stages that build and remove it, by index
  removed?: number | null;
  parent?: number | null; // the whole it is part of, by index
};
export type Stage = {
  name: string;
  days?: number | null;
  start?: string | null;
  finish?: string | null;
};
type RoomInfo = {
  name: string;
  area: number; // drawn footprint in m²
  label: import("./datums").XYZ;
};
export type Room = RoomInfo & {
  product: Product;
  floor: number;
  color: THREE.Color;
};
type Part = {
  geometry: THREE.BufferGeometry;
  product: Product;
  matrix: THREE.Matrix4;
  color: THREE.Color;
  opacity: number;
};
const roomColors = [0x408d9e, 0xe3a054, 0x859d65, 0xb08db5, 0x728dc8];
// Whether a product stands once the first `done` stages are finished.
export const stands = ({ built, removed }: Product, done: number) =>
  (built ?? -1) < done && (removed ?? Infinity) >= done;
// Where the user made a product. The library line behind it is in `source`.
export const placeOf = (p: Product) =>
  p.exact ? (p.caller ?? p.source) : null;
// The products made at a place in the text. With several calls on one line,
// take the last that starts before the cursor.
export function madeAt(
  products: Product[],
  { path, line, column }: Source,
  first?: string,
) {
  const here = products
    .filter((p) => p.exact)
    .flatMap((p) => {
      const at = [p.caller, p.source].find(
        (s) => s?.path === path && s.line === line,
      );
      return at ? [{ guid: p.guid, column: at.column }] : [];
    });
  const starts = here.map((x) => x.column).sort((a, b) => a - b);
  const start = starts.filter((c) => c <= column).pop() ?? starts[0];
  return here
    .filter((x) => x.column === start)
    .map((x) => x.guid)
    .sort((a, b) => Number(b === first) - Number(a === first));
}
interface Header {
  coordinates?: import("./datums").Coordinates;
  version: number;
  vertices: number;
  indices: number;
  lengths: number[];
  meshes: [number, number, number, number, number, number][];
  products: Product[];
  references?: GeometricReference[];
  constraints?: {
    kind?: string;
    first_feature?: string | null;
    second_feature?: string | null;
    centre_of?: string | null;
    centre_binding?: { path: string; line: number; column: number } | null;
    centre_use?: { path: string; line: number; column: number } | null;
    distance_source?: { path: string; line: number; column: number } | null;
    first: string;
    second: string;
    axis: string;
    side: string;
    target: string;
    minimum: boolean;
    distance: number;
    file: string;
    line: number;
  }[];
  stages: Stage[];
  feeds: import("./flow").Feed[];
  rooms?: (RoomInfo & { product: number })[];
  overlaps?: { first: number; second: number; area: number }[];
  fallbacks: number;
}
export function header(data: ArrayBuffer): Header {
  const size = new DataView(data).getUint32(0, true);
  const h: Header = JSON.parse(
    new TextDecoder().decode(new Uint8Array(data, 4, size)),
  );
  if (
    h.version !== 1 ||
    size % 4 ||
    h.lengths.length !== h.vertices + h.indices + 5 ||
    4 + size + h.lengths.reduce((sum, n) => sum + 4 * n, 0) !== data.byteLength
  )
    throw Error("Invalid preview frame");
  return h;
}

// SDK geometry is shared across placements. Its triangle indices are absolute
// within each chunk, while a Three.js attribute begins at the mesh offset.
export function decode(data: ArrayBuffer, h = header(data)) {
  let offset = 4 + new DataView(data).getUint32(0, true);
  const blocks = h.lengths.map((n) => {
    const start = offset;
    offset += n * 4;
    return start;
  });
  const uint = (i: number) => new Uint32Array(data, blocks[i], h.lengths[i]);
  const floats = (i: number) => new Float32Array(data, blocks[i], h.lengths[i]);
  const base = h.vertices + h.indices;
  const geo = uint(base),
    mat = uint(base + 1),
    entity = uint(base + 2),
    transforms = floats(base + 3),
    rgba = floats(base + 4);
  if (
    geo.length !== entity.length ||
    geo.length !== mat.length ||
    geo.length * 16 !== transforms.length
  )
    throw Error("Invalid instance data");
  const geometries = h.meshes.map(([vc, v, n, ic, i, count]) => {
    const vertices = floats(vc).subarray(6 * v, 6 * (v + n));
    const indices = uint(h.vertices + ic).slice(i, i + count);
    if (vertices.length !== n * 6 || count !== indices.length || count % 3)
      throw Error("Invalid mesh");
    for (let k = 0; k < indices.length; k++) {
      indices[k] -= v;
      if (indices[k] >= n) throw Error("Index outside mesh");
    }
    const g = new THREE.BufferGeometry();
    const buffer = new THREE.InterleavedBuffer(vertices, 6);
    g.setAttribute(
      "position",
      new THREE.InterleavedBufferAttribute(buffer, 3, 0),
    );
    g.setAttribute(
      "normal",
      new THREE.InterleavedBufferAttribute(buffer, 3, 3),
    );
    g.setIndex(new THREE.BufferAttribute(indices, 1));
    g.computeBoundingBox();
    return g;
  });
  const rooms = new Map<number, Room>();
  for (const [i, info] of (h.rooms ?? []).entries()) {
    const product = h.products[info.product];
    if (product?.kind !== "IfcSpace") throw Error("Missing room product");
    const color = new THREE.Color(roomColors[i % roomColors.length]);
    rooms.set(info.product, { ...info, product, floor: Infinity, color });
  }
  const overlaps = (h.overlaps ?? []).map(({ first, second, area }) => {
    const a = rooms.get(first),
      b = rooms.get(second);
    if (!a || !b) throw Error("Missing room in overlap");
    return { a, b, area };
  });
  const bounds = new THREE.Box3(),
    roomBounds = new THREE.Box3();
  const parts: Part[] = [],
    roomParts: Part[] = [];
  geo.forEach((mesh, i) => {
    const geometry = geometries[mesh],
      product = h.products[entity[i]];
    if (!product || !geometry) throw Error("Missing IFC product or geometry");
    const matrix = new THREE.Matrix4().fromArray(transforms, i * 16);
    const box = geometry.boundingBox!.clone().applyMatrix4(matrix);
    const room = rooms.get(entity[i]);
    if (room) {
      roomBounds.union(box);
      room.floor = Math.min(room.floor, box.min.z);
      roomParts.push({
        geometry,
        product,
        matrix,
        color: room.color,
        opacity: 0.56,
      });
      return;
    }
    bounds.union(box);
    const k = mat[i] * 4;
    const color =
      k + 3 < rgba.length
        ? new THREE.Color().setRGB(
            rgba[k],
            rgba[k + 1],
            rgba[k + 2],
            THREE.SRGBColorSpace,
          )
        : new THREE.Color(0xbfc6cb);
    const opacity = rgba[k + 3] ?? 1;
    parts.push({ geometry, product, matrix, color, opacity });
  });
  // Keep room meshes out of the normal camera fit and picking pass. In a
  // space-only design there is no building layer to switch back to.
  const roomsOnly = !parts.length;
  const finite = (box: THREE.Box3) =>
    !box.isEmpty() &&
    Number.isFinite(box.getSize(new THREE.Vector3()).length());
  if (
    (!roomsOnly && !finite(bounds)) ||
    ((rooms.size || roomsOnly) && !finite(roomBounds))
  )
    throw Error("No finite bounds");
  return {
    parts: roomsOnly ? roomParts : parts,
    bounds: roomsOnly ? roomBounds : bounds,
    roomLayer: { parts: roomParts, bounds: roomBounds },
    roomsOnly,
    rooms: [...rooms.values()],
    overlaps,
    coordinates: h.coordinates,
    products: h.products,
    references: h.references ?? [],
    constraints: h.constraints ?? [],
    stages: h.stages,
    feeds: h.feeds,
    fallbacks: h.fallbacks,
    dispose: () => geometries.forEach((g) => g.dispose()),
  };
}
export type Scene = ReturnType<typeof decode>;
