import * as THREE from "three";
import type { Room } from "./scene";
import type { XYZ } from "./datums";

export const squareMetres = (area: number) =>
  area > 0 && area < 0.01 ? "<0.01 m²" : Number(area.toFixed(2)) + " m²";

// Project the labels with the same camera as the meshes. Keep a selected room
// legible when several floors line up. The meshes themselves are always pickable.
export function placeRooms(
  canvas: HTMLCanvasElement,
  camera: THREE.Camera,
  labels: Map<string, HTMLButtonElement>,
  rooms: Room[],
  selected?: string,
  cut = Infinity,
  shift?: XYZ,
) {
  const width = canvas.clientWidth,
    height = canvas.clientHeight;
  camera.updateMatrixWorld();
  const point = new THREE.Vector3();
  const occupied: { x: number; y: number; w: number }[] = [];
  // Read sizes before updating positions to avoid forcing layout per label.
  const sizes = rooms.map(
    ({ product }) => labels.get(product.guid)?.offsetWidth ?? 0,
  );
  const place = (room: Room, i: number) => {
    const button = labels.get(room.product.guid);
    if (!button) return;
    const [u, v, z] = room.label;
    if (shift && room.product.guid === selected)
      point.set(u + shift[0], v + shift[1], z + shift[2]);
    else point.set(u, v, z);
    point.z = Math.min(cut, point.z);
    point.project(camera);
    const x = ((1 + point.x) * width) / 2,
      y = ((1 - point.y) * height) / 2;
    const w = sizes[i] / 2;
    const fits =
      point.z >= -1 &&
      point.z <= 1 &&
      x >= w &&
      x <= width - w &&
      y >= 22 &&
      y <= height - 22 &&
      !occupied.some(
        (p) => Math.abs(x - p.x) < w + p.w + 4 && Math.abs(y - p.y) < 46,
      );
    button.style.visibility = fits ? "visible" : "hidden";
    if (fits) {
      occupied.push({ x, y, w });
      button.style.left = x + "px";
      button.style.top = y + "px";
    }
  };
  const first = rooms.findIndex((room) => room.product.guid === selected);
  if (first >= 0) place(rooms[first], first);
  rooms.forEach((room, i) => {
    if (i !== first) place(room, i);
  });
}
