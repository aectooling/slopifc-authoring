import * as THREE from "three";
import type { GeometricReference, Scene } from "./scene";
import type { XYZ } from "./datums";

type Choice = Pick<GeometricReference, "name" | "feature">;
export type ReferenceProps = {
  pickReference?: (reference: GeometricReference) => void;
  referenceFeatures?: string[];
  selectedReferences?: (Choice | undefined)[];
};

type Target = GeometricReference & { corner?: XYZ };
type Segment = { ref: GeometricReference; a: THREE.Vector3; b: THREE.Vector3 };
type Visible = (at: THREE.Vector3, name: string) => boolean;
function matches(ref: GeometricReference, choice?: Choice) {
  return ref.name === choice?.name && ref.feature === choice.feature;
}

// Some pickable openings have no mesh of their own. Include them in the wall
// view, but honour stage visibility and the isolated rooms view.
export function referencesIn(
  scene: Scene,
  hidden: Set<string>,
  rooms: boolean,
  only?: ReferenceProps["selectedReferences"],
  features?: string[],
) {
  const names = new Set<string>();
  for (const p of scene.products)
    if (p.anchor && !hidden.has(p.guid) && (p.kind === "IfcSpace") === rooms)
      names.add(p.anchor);
  // Corner points are defined on the wall baseline, often inside the frame.
  // Let either visible jamb endpoint select the same authored point. Keep
  // the reference's actual coordinates intact for the constraint.
  const jambs = new Map<string, GeometricReference[]>();
  for (const r of scene.references) {
    if (r.feature !== "start_jamb" && r.feature !== "end_jamb") continue;
    const list = jambs.get(r.name);
    if (list) list.push(r);
    else jambs.set(r.name, [r]);
  }
  const targets: Target[] = [];
  for (const r of scene.references) {
    if (
      !names.has(r.name) ||
      (features && !features.includes(r.feature)) ||
      (only && !only.some((c) => matches(r, c)))
    )
      continue;
    targets.push(r);
    const edges = jambs.get(r.name);
    if (!edges) continue;
    for (const edge of edges) {
      const end = edge.feature === "start_jamb" ? "start" : "end";
      if (r.feature === end + "_sill") targets.push({ ...r, corner: edge.a });
      if (r.feature === end + "_head") targets.push({ ...r, corner: edge.b });
    }
  }
  return targets;
}

// Clip before projecting. Otherwise an edge crossing the near plane can
// turn around behind the camera, or the user can pick a removed upper floor.
export function projectReferences(
  references: Target[],
  camera: THREE.PerspectiveCamera,
  width: number,
  height: number,
  cut = Infinity,
) {
  const segments: Segment[] = [];
  const a = new THREE.Vector3(),
    b = new THREE.Vector3();
  const clip = (da: number, db: number) => {
    if (da < 0 && db < 0) return false;
    if (da < 0) a.lerp(b, da / (da - db));
    if (db < 0) b.lerp(a, db / (db - da));
    return true;
  };
  const screen = (p: THREE.Vector3) => {
    p.applyMatrix4(camera.projectionMatrix);
    return p.set(((p.x + 1) * width) / 2, ((1 - p.y) * height) / 2, p.z);
  };
  for (const ref of references) {
    a.fromArray(ref.corner ?? ref.a);
    b.fromArray(ref.corner ?? ref.b);
    if (!clip(cut - a.z, cut - b.z)) continue;
    a.applyMatrix4(camera.matrixWorldInverse);
    b.applyMatrix4(camera.matrixWorldInverse);
    if (
      !clip(-camera.near - a.z, -camera.near - b.z) ||
      !clip(camera.far + a.z, camera.far + b.z)
    )
      continue;
    screen(a);
    screen(b);
    if (
      !clip(a.x, b.x) ||
      !clip(a.y, b.y) ||
      !clip(width - a.x, width - b.x) ||
      !clip(height - a.y, height - b.y)
    )
      continue;
    segments.push({ ref, a: a.clone(), b: b.clone() });
  }
  return segments;
}

// Only ray-test candidates within a short screen-space distance. Point
// references should win near a corner shared with two or more segments.
export function closestReference(
  segments: Segment[],
  x: number,
  y: number,
  visible: Visible,
  radius = 9,
) {
  const candidates = [];
  for (const segment of segments) {
    const { a, b } = segment;
    const dx = b.x - a.x,
      dy = b.y - a.y;
    const n = dx * dx + dy * dy;
    const t = n
      ? THREE.MathUtils.clamp(((x - a.x) * dx + (y - a.y) * dy) / n, 0, 1)
      : 0;
    const distance = Math.hypot(a.x + t * dx - x, a.y + t * dy - y);
    if (distance > radius) continue;
    const at = a.clone().lerp(b, t);
    // A door sill can coincide with the wall base, and the wall centre
    // can fall on a jamb. Prefer a visible opening edge in those ties.
    const feature = segment.ref.feature;
    let rank = distance;
    if (n < 0.01) rank -= feature === "centre" ? 1 : radius * 0.55;
    else if (
      feature === "sill" ||
      feature === "head" ||
      feature.endsWith("_jamb")
    )
      rank -= 2;
    candidates.push({ segment, at, rank });
  }
  return candidates
    .sort((a, b) => a.rank - b.rank || a.at.z - b.at.z)
    .find(({ segment, at }) => visible(at, segment.ref.name))?.segment;
}

// Compare against the nearest actual product at the snap point. A solid can
// own an internal reference (e.g. a centre or axis), but cannot expose an edge
// of an unrelated wall behind it.
export function visibility(
  world: THREE.Scene,
  camera: THREE.Camera,
  width: number,
  height: number,
  cut = Infinity,
): Visible {
  const ray = new THREE.Raycaster();
  const ndc = new THREE.Vector2();
  const products = world.children.filter(
    (m) => m.userData.others !== undefined,
  );
  return (at, name) => {
    ndc.set((2 * at.x) / width - 1, 1 - (2 * at.y) / height);
    ray.setFromCamera(ndc, camera);
    const hit = ray
      .intersectObjects(products, false)
      .find((h) => h.point.z <= cut);
    if (!hit) return true;
    const owner = hit.object.userData.parts[hit.instanceId!]?.product.anchor;
    return owner === name || hit.point.project(camera).z + 1e-6 >= at.z;
  };
}

export function drawReferences(
  canvas: HTMLCanvasElement,
  segments: Segment[],
  selected: ReferenceProps["selectedReferences"],
  hover: Segment | undefined,
  visible: Visible,
) {
  const ctx = canvas.getContext("2d");
  if (!ctx) return;
  ctx.save();
  ctx.setLineDash([]);
  ctx.lineCap = "round";
  ctx.font = "600 12px " + getComputedStyle(canvas).fontFamily;
  ctx.textBaseline = "middle";
  ctx.textAlign = "center";
  const width = canvas.clientWidth,
    height = canvas.clientHeight;
  const labels: { x: number; y: number; half: number }[] = [];
  const mark = ({ a, b, ref }: Segment, colour: string, title: string) => {
    ctx.beginPath();
    ctx.moveTo(a.x, a.y);
    ctx.lineTo(b.x, b.y);
    ctx.lineWidth = 6;
    ctx.strokeStyle = "#fff";
    ctx.stroke();
    ctx.lineWidth = 3;
    ctx.strokeStyle = colour;
    ctx.stroke();
    for (const p of [a, b]) {
      ctx.beginPath();
      ctx.arc(p.x, p.y, 4, 0, Math.PI * 2);
      ctx.fillStyle = colour;
      ctx.fill();
      ctx.lineWidth = 1.5;
      ctx.strokeStyle = "#fff";
      ctx.stroke();
    }
    const text = title + " · " + ref.feature.replaceAll("_", " ");
    const half = Math.min(ctx.measureText(text).width / 2 + 9, width / 2 - 4);
    if (half < 10) return;
    const x = THREE.MathUtils.clamp(
      (a.x + b.x) / 2,
      half + 3,
      width - half - 3,
    );
    for (const dy of [-23, 23, -50, 50]) {
      const y = (a.y + b.y) / 2 + dy;
      if (
        y < 14 ||
        y > height - 14 ||
        labels.some(
          (l) =>
            Math.abs(l.y - y) < 25 && Math.abs(l.x - x) < l.half + half + 3,
        )
      )
        continue;
      labels.push({ x, y, half });
      ctx.fillStyle = colour;
      ctx.beginPath();
      ctx.roundRect(x - half, y - 11, 2 * half, 22, 5);
      ctx.fill();
      ctx.fillStyle = "#fff";
      ctx.fillText(text, x, y, 2 * half - 12);
      break;
    }
  };
  if (hover) mark(hover, "#274eaa", hover.ref.name.split("/").at(-1)!);
  selected?.forEach((choice, i) => {
    if (!choice || (hover && matches(hover.ref, choice))) return;
    const found = segments
      .filter((s) => matches(s.ref, choice))
      .sort((m, n) => m.a.z + m.b.z - n.a.z - n.b.z)
      .find((s) => visible(s.a.clone().lerp(s.b, 0.5), s.ref.name));
    if (found) mark(found, i ? "#ad4e0b" : "#00746f", i ? "B" : "A");
  });
  ctx.restore();
}
