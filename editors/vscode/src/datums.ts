import * as THREE from "three";
import type { Scene } from "./scene";

type Axis = { tag: string; offset: number };
export type XYZ = [number, number, number];
// `building` counts in the list of buildings. Null where the model names none.
export type Level = {
  name: string;
  elevation: number;
  building?: number | null;
};
export interface Coordinates {
  grids: {
    name: string;
    x: Axis[];
    y: Axis[];
    origin: [number, number];
    x_axis: [number, number];
    extension: number;
    elevation: number;
  }[];
  buildings: string[];
  levels: Level[];
  survey: null | {
    crs: string;
    vertical_datum: string | null;
    grid_bearing: number;
    scale: number;
    origin: XYZ;
    x_axis: [number, number];
    checks: { name: string; residual: XYZ }[];
  };
}
export type Guides = { grids: boolean; survey: boolean };

// Cut 1.2 m above a level, as a plan does. Where less than twice that is left
// below the building's next level or the top of the model, cut halfway.
export function cutHeight(
  levels: Level[],
  level: Level | undefined,
  top: number,
) {
  if (!level) return;
  const above = levels
    .filter((l) => l.building === level.building)
    .map((l) => l.elevation)
    .filter((z) => z > level.elevation);
  const room = Math.min(top, ...above) - level.elevation;
  return level.elevation + Math.min(1.2, Math.max(0, room) / 2);
}
export function toSurvey(
  [x, y, z]: XYZ,
  s: NonNullable<Coordinates["survey"]>,
): XYZ {
  const [u, v] = s.x_axis,
    [e, n, h] = s.origin;
  return [
    e + s.scale * (u * x - v * y),
    n + s.scale * (v * x + u * y),
    h + s.scale * z,
  ];
}

const ink = "#111";
// The canvas sits outside the picking scene. Redraw only on demand with the
// same camera as the IFC geometry, including when the viewport is resized.
export function drawGuides(
  canvas: HTMLCanvasElement,
  camera: THREE.Camera,
  scene: Scene,
  flags: Guides,
) {
  const ctx = canvas.getContext("2d");
  if (!ctx) return;
  const w = canvas.clientWidth,
    h = canvas.clientHeight,
    dpr = Math.min(2, window.devicePixelRatio);
  if (!w || !h) return;
  if (
    canvas.width !== Math.round(w * dpr) ||
    canvas.height !== Math.round(h * dpr)
  ) {
    canvas.width = Math.round(w * dpr);
    canvas.height = Math.round(h * dpr);
  }
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, w, h);
  const data = scene.coordinates;
  if (!data || !flags.grids) return;
  camera.updateMatrixWorld();
  const project = (x: number, y: number, z: number) => {
    const p = new THREE.Vector3(x, y, z).project(camera);
    return {
      x: ((1 + p.x) * w) / 2,
      y: ((1 - p.y) * h) / 2,
      visible: p.z >= -1 && p.z <= 1,
    };
  };
  const boxes: { x: number; y: number; width: number }[] = [];
  const line = (
    a: ReturnType<typeof project>,
    b: ReturnType<typeof project>,
    label: string,
  ) => {
    if (!a.visible || !b.visible) return;
    ctx.beginPath();
    ctx.moveTo(a.x, a.y);
    ctx.lineTo(b.x, b.y);
    ctx.setLineDash([6, 4]);
    ctx.lineWidth = 2.5;
    ctx.strokeStyle = "#ffffff99";
    ctx.stroke();
    ctx.lineWidth = 1.2;
    ctx.strokeStyle = ink;
    ctx.stroke();
    ctx.font = "600 12px " + getComputedStyle(canvas).fontFamily;
    ctx.textAlign = "center";
    ctx.textBaseline = "middle";
    const width = Math.max(23, ctx.measureText(label).width + 14);
    if (boxes.length > 150 || width > w - 4) return;
    for (const p of [a, b]) {
      if (p.x < 0 || p.y < 0 || p.x > w || p.y > h) continue;
      const x = Math.min(w - width / 2 - 2, Math.max(width / 2 + 2, p.x)),
        y = Math.min(h - 13, Math.max(13, p.y));
      if (
        boxes.some(
          (q) =>
            Math.abs(q.x - x) < (q.width + width) / 2 + 2 &&
            Math.abs(q.y - y) < 24,
        )
      )
        continue;
      boxes.push({ x, y, width });
      ctx.fillStyle = ink;
      ctx.beginPath();
      ctx.roundRect(x - width / 2, y - 11, width, 22, 11);
      ctx.fill();
      ctx.fillStyle = "#fff";
      ctx.fillText(label, x, y);
      break;
    }
  };
  for (const g of data.grids) {
    const { x, y, extension: e, elevation: z } = g;
    const [u, v] = g.x_axis;
    const planar = (x: number, y: number) =>
      project(g.origin[0] + u * x - v * y, g.origin[1] + v * x + u * y, z);
    const tag = (a: Axis) =>
      data.grids.length > 1 ? g.name + " · " + a.tag : a.tag;
    // The axes can go down as well as up.
    const ends = (axes: Axis[]) => {
      const all = axes.map((a) => a.offset);
      return [Math.min(...all) - e, Math.max(...all) + e];
    };
    const [left, right] = ends(x),
      [front, back] = ends(y);
    for (const a of x)
      line(planar(a.offset, front), planar(a.offset, back), tag(a));
    for (const a of y)
      line(planar(left, a.offset), planar(right, a.offset), tag(a));
  }
}
