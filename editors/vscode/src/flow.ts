import * as THREE from "three";
import type { Product, Scene } from "./scene";

export type Feed = [from: number, to: number]; // places in the products

// The product that states what feeds it: itself, or the whole it is part of.
export function linkedOf(
  products: Product[],
  feeds: Feed[],
  guid: string | undefined,
) {
  let at: number | null | undefined = products.findIndex(
    (p) => p.guid === guid,
  );
  while (at != null && at >= 0) {
    const here: number = at;
    if (feeds.some((f) => f.includes(here))) return here;
    at = products[here].parent;
  }
}
// Everything upstream of a product and everything downstream of it.
export function chainOf(feeds: Feed[], start: number) {
  const links = new Set<Feed>();
  const members = new Set([start]);
  for (const [near, far] of [
    [0, 1],
    [1, 0],
  ]) {
    const next = new Map<number, Feed[]>();
    for (const f of feeds) {
      const list = next.get(f[near]);
      if (list) list.push(f);
      else next.set(f[near], [f]);
    }
    const seen = new Set([start]);
    // A set grows while it is walked, so this reaches the whole chain.
    for (const at of seen)
      for (const f of next.get(at) ?? []) {
        links.add(f);
        seen.add(f[far]);
        members.add(f[far]);
      }
  }
  return { links: [...links], members };
}
// The members and all their parts.
export const withParts = (products: Product[], members: Set<number>) =>
  products.filter((p, i) => {
    for (let at: number | null | undefined = i; at != null;)
      if (members.has(at)) return true;
      else at = products[at].parent;
    return false;
  });

// Where each link crosses from one product into the next, and which way.
export function arrowsOf(scene: Scene, links: Feed[]) {
  const boxes = new Map<number, THREE.Box3>();
  const places = new Map(scene.products.map((p, i) => [p, i]));
  for (const { geometry, matrix, product } of scene.parts) {
    const box = geometry.boundingBox!.clone().applyMatrix4(matrix);
    let at: number | null | undefined = places.get(product);
    for (; at != null; at = scene.products[at].parent)
      boxes.set(at, (boxes.get(at) ?? new THREE.Box3()).union(box));
  }
  return links.flatMap(([from, to]) => {
    const a = boxes.get(from),
      b = boxes.get(to);
    if (!a || !b) return [];
    const joint = a.min
      .clone()
      .max(b.min)
      .add(a.max.clone().min(b.max))
      .multiplyScalar(0.5);
    const middle = () => new THREE.Vector3();
    return [{ joint, from: a.getCenter(middle()), to: b.getCenter(middle()) }];
  });
}
export type Arrows = ReturnType<typeof arrowsOf>;

const size = 11; // pixels
export function drawFlow(
  canvas: HTMLCanvasElement,
  camera: THREE.Camera,
  arrows: Arrows,
) {
  const ctx = canvas.getContext("2d");
  if (!ctx || !arrows.length) return;
  const w = canvas.clientWidth,
    h = canvas.clientHeight;
  camera.updateMatrixWorld();
  const flat = (v: THREE.Vector3) => {
    const p = v.clone().project(camera);
    const seen = p.z >= -1 && p.z <= 1;
    return seen
      ? new THREE.Vector2(((1 + p.x) * w) / 2, ((1 - p.y) * h) / 2)
      : undefined;
  };
  const heads = new Path2D(),
    drawn: THREE.Vector2[] = [];
  for (const arrow of arrows) {
    const joint = flat(arrow.joint),
      from = flat(arrow.from),
      to = flat(arrow.to);
    if (!joint || !from || !to) continue;
    // Seen from afar, one arrow stands for its neighbours.
    if (drawn.some((p) => p.distanceTo(joint) < 3 * size)) continue;
    // Along the longer of the two, which is the run and not its short tee.
    const before = joint.clone().sub(from),
      after = to.sub(joint);
    const along = before.length() > after.length() ? before : after;
    if (along.length() < size / 2) continue;
    drawn.push(joint);
    along.normalize().multiplyScalar(size / 2);
    const side = new THREE.Vector2(-along.y, along.x);
    const back = joint.clone().sub(along);
    heads.moveTo(joint.x + along.x, joint.y + along.y);
    heads.lineTo(back.x + side.x, back.y + side.y);
    heads.lineTo(back.x - side.x, back.y - side.y);
    heads.closePath();
  }
  ctx.setLineDash([]);
  ctx.lineJoin = "round";
  ctx.lineWidth = 4;
  ctx.strokeStyle = "#fff";
  ctx.stroke(heads);
  ctx.fillStyle = "#111";
  ctx.fill(heads);
}
