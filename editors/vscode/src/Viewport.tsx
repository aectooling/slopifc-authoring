import {
  Canvas,
  events,
  useFrame,
  useThree,
  type ThreeEvent,
} from "@react-three/fiber";
import { useCallback, useLayoutEffect, useMemo, useRef } from "react";
import { OrbitControls } from "three/examples/jsm/controls/OrbitControls.js";
import * as THREE from "three";
import type { Scene } from "./scene";
import { drawFlow, type Arrows } from "./flow";
import { drawGuides, type Guides, type XYZ } from "./datums";
type Props = {
  guides: Guides;
  scene: Scene;
  model: string;
  fit: number;
  cut?: number;
  hidden: Set<string>; // products that do not stand at the chosen stage
  selected: string[];
  chain?: Set<string>; // what is upstream and downstream, drawn dark
  arrows: Arrows; // what feeds what, drawn over the model
  pick: (guid?: string, point?: XYZ) => void;
  rendered?: (camera: number[]) => void;
};
// Materials outlive the scenes. A new one for each build would compile anew.
const solids = new Map<number, THREE.MeshStandardMaterial>();
function solidOf(opacity: number) {
  let material = solids.get(opacity);
  if (!material) {
    const clear = opacity < 1;
    material = new THREE.MeshStandardMaterial({
      roughness: 0.8,
      transparent: clear,
      opacity,
      depthWrite: !clear,
      side: THREE.DoubleSide,
    });
    solids.set(opacity, material);
  }
  return material;
}
// Behind each pixel, count the back faces less the front faces that the cut
// left. Anything but zero is inside a solid, and the section is filled there.
const counts = [
  { side: THREE.BackSide, stencilZPass: THREE.IncrementWrapStencilOp },
  { side: THREE.FrontSide, stencilZPass: THREE.DecrementWrapStencilOp },
].map(
  (face) =>
    new THREE.MeshBasicMaterial({
      ...face,
      colorWrite: false,
      depthWrite: false,
      depthTest: false,
      stencilWrite: true,
    }),
);
const pale = new THREE.Color("#f2f2f2");
const ink = new THREE.Color("#111111");

// Equal parts share one mesh, so that thousands of them are one draw call.
type Part = Scene["parts"][number];
function groupsOf(scene: Scene) {
  const groups = new Map<string, Part[]>();
  for (const part of scene.parts) {
    const key = part.geometry.uuid + part.opacity;
    const group = groups.get(key);
    if (group) group.push(part);
    else groups.set(key, [part]);
  }
  return [...groups];
}
function Copies({
  parts: all,
  hidden,
  chain,
  selected,
  cut,
  pick,
}: {
  parts: Part[];
  hidden: Set<string>;
  chain?: Set<string>;
  selected: Set<string>;
  cut: boolean;
  pick: Props["pick"];
}) {
  const { geometry, opacity } = all[0];
  const parts = useMemo(
    () => all.filter((p) => !hidden.has(p.product.guid)),
    [all, hidden],
  );
  const material = solidOf(opacity);
  const solid = useRef<THREE.InstancedMesh>(null);
  const place = useCallback(
    (mesh: THREE.InstancedMesh | null) => {
      if (!mesh) return;
      parts.forEach(({ matrix }, i) => mesh.setMatrixAt(i, matrix));
      mesh.instanceMatrix.needsUpdate = true;
      mesh.count = parts.length;
      mesh.visible = parts.length > 0;
    },
    [parts],
  );
  useLayoutEffect(() => {
    const mesh = solid.current!;
    place(mesh);
    mesh.computeBoundingSphere();
  }, [place]);
  useLayoutEffect(() => {
    const mesh = solid.current!;
    const color = new THREE.Color();
    parts.forEach((part, i) => {
      color.copy(part.color);
      const { guid } = part.product;
      if (selected.has(guid)) return mesh.setColorAt(i, color);
      if (chain?.has(guid)) color.lerp(ink, 0.75);
      else if (selected.size) color.lerp(pale, 0.72);
      mesh.setColorAt(i, color);
    });
    if (mesh.instanceColor) mesh.instanceColor.needsUpdate = true;
  }, [parts, selected, chain]);
  return (
    <>
      <instancedMesh
        ref={solid}
        args={[geometry, material, all.length]}
        onClick={(e: ThreeEvent<MouseEvent>) => {
          e.stopPropagation();
          if (e.delta < 4)
            pick(parts[e.instanceId!].product.guid, e.point.toArray());
        }}
      />
      {cut &&
        opacity === 1 &&
        counts.map((count, i) => (
          <instancedMesh
            key={i}
            ref={place}
            args={[geometry, count, all.length]}
            renderOrder={-2}
          />
        ))}
    </>
  );
}

function* corners(scene: Scene) {
  const point = new THREE.Vector3();
  for (const { geometry, matrix } of scene.parts) {
    const { min, max } = geometry.boundingBox!;
    for (let i = 0; i < 8; i++)
      yield point
        .set(
          i & 1 ? min.x : max.x,
          i & 2 ? min.y : max.y,
          i & 4 ? min.z : max.z,
        )
        .applyMatrix4(matrix);
  }
}
function inView(scene: Scene, camera: THREE.Camera) {
  for (const p of corners(scene)) {
    p.project(camera);
    if (Math.abs(p.x) > 1 || Math.abs(p.y) > 1 || p.z > 1) return false;
  }
  return true;
}
// Someone looking at a detail keeps that view. Follow the model only when all
// of it was in view and no longer is, or when nothing of it is left to see.
function hasLeft(before: Scene, now: Scene, camera: THREE.Camera) {
  camera.updateMatrixWorld();
  const view = new THREE.Frustum().setFromProjectionMatrix(
    new THREE.Matrix4().multiplyMatrices(
      camera.projectionMatrix,
      camera.matrixWorldInverse,
    ),
  );
  return (
    !view.intersectsBox(now.bounds) ||
    (inView(before, camera) && !inView(now, camera))
  );
}

function View({
  scene,
  model,
  fit,
  cut,
  hidden,
  selected,
  chain,
  arrows,
  pick,
  rendered,
  guides,
  overlay,
}: Props & { overlay: React.RefObject<HTMLCanvasElement | null> }) {
  const { camera, gl, invalidate } = useThree();
  const orbit = useRef<OrbitControls | null>(null);
  const fitted = useRef<{ model: string; fit: number; scene: Scene }>(
    undefined,
  );
  const report = useRef(false);
  const { center, radius } = useMemo(
    () => scene.bounds.getBoundingSphere(new THREE.Sphere()),
    [scene],
  );
  useLayoutEffect(() => {
    camera.up.set(0, 0, 1);
    const control = new OrbitControls(camera, gl.domElement);
    orbit.current = control;
    const redraw = () => invalidate();
    control.addEventListener("change", redraw);
    return () => {
      control.removeEventListener("change", redraw);
      control.dispose();
    };
  }, [camera, gl, invalidate]);
  useLayoutEffect(() => {
    const lens = camera as THREE.PerspectiveCamera;
    const control = orbit.current!;
    const last = fitted.current;
    const known = last?.model === model;
    if (!known || last.fit !== fit || hasLeft(last.scene, scene, lens)) {
      // Fit the transformed mesh bounds in both screen directions. Retain
      // the current viewing angle when the user asks to reframe.
      const back = known
        ? lens.position.clone().sub(control.target).normalize()
        : new THREE.Vector3(0.8, -1.35, 0.85).normalize();
      const right = new THREE.Vector3().crossVectors(lens.up, back).normalize();
      const up = new THREE.Vector3().crossVectors(back, right);
      const tan = Math.tan(THREE.MathUtils.degToRad(lens.fov / 2));
      let distance = 0;
      for (const point of corners(scene)) {
        point.sub(center);
        const extent = Math.max(
          Math.abs(right.dot(point)) / lens.aspect,
          Math.abs(up.dot(point)),
        );
        distance = Math.max(distance, back.dot(point) + (extent * 1.12) / tan);
      }
      control.target.copy(center);
      lens.position.copy(center).addScaledVector(back, distance);
      control.update();
    }
    fitted.current = { model, fit, scene };
    report.current = true;
    invalidate();
  }, [scene, center, model, fit, camera, invalidate]);
  useLayoutEffect(() => {
    invalidate();
  }, [guides, hidden, arrows, invalidate]);
  useFrame(() => {
    // Keep the depth range tight, or thin boards show their dark insides.
    const lens = camera as THREE.PerspectiveCamera;
    const distance = lens.position.distanceTo(center);
    lens.near = Math.max(radius / 5000, 0.9 * (distance - radius));
    lens.far = distance + 2 * radius;
    lens.updateProjectionMatrix();
    if (overlay.current) {
      drawGuides(overlay.current, camera, scene, guides);
      drawFlow(overlay.current, camera, arrows);
    }
    if (!report.current) return;
    report.current = false;
    const pose = [
      ...camera.position.toArray(),
      ...orbit.current!.target.toArray(),
    ];
    requestAnimationFrame(() => rendered?.(pose));
  });
  const groups = useMemo(() => groupsOf(scene), [scene]);
  const chosen = useMemo(() => new Set(selected), [selected]);
  useLayoutEffect(() => {
    const planes =
      cut == null ? null : [new THREE.Plane(new THREE.Vector3(0, 0, -1), cut)];
    for (const material of [...solids.values(), ...counts])
      material.clippingPlanes = planes;
    invalidate();
  }, [groups, cut, invalidate]);
  return (
    <>
      {/* A face turned up shows about its own colour, so that white stays
          visible on the white page. */}
      <hemisphereLight
        args={["#ffffff", "#dae1eb", 1.45]}
        position={[0, 0, 10]}
      />
      <directionalLight position={[6, -9, 13]} intensity={1.7} />
      <directionalLight position={[-8, 3, 5]} intensity={0.55} />
      {groups.map(([key, parts]) => (
        <Copies
          key={key}
          parts={parts}
          hidden={hidden}
          chain={chain}
          selected={chosen}
          cut={cut != null}
          pick={pick}
        />
      ))}
      {cut != null && (
        <mesh position={[center.x, center.y, cut]} renderOrder={-1}>
          <planeGeometry args={[4 * radius, 4 * radius]} />
          <meshBasicMaterial
            color={selected.length > 0 ? "#8a8a8a" : "#1a1a1a"}
            side={THREE.DoubleSide}
            stencilWrite
            stencilFunc={THREE.NotEqualStencilFunc}
          />
        </mesh>
      )}
    </>
  );
}

export function Viewport(props: Props) {
  const overlay = useRef<HTMLCanvasElement>(null);
  const cut = useRef<number>(undefined);
  cut.current = props.cut;
  return (
    <>
      <Canvas
        frameloop="demand"
        dpr={[1, 2]}
        camera={{ fov: 38, up: [0, 0, 1] }}
        gl={{
          antialias: true,
          alpha: true,
          toneMapping: THREE.NoToneMapping,
          localClippingEnabled: true,
          stencil: true,
        }}
        // What the cut took away cannot be picked.
        events={(store) => ({
          ...events(store),
          filter: (hits) =>
            hits.filter((h) => h.point.z <= (cut.current ?? Infinity)),
        })}
        onPointerMissed={() => props.pick()}
        fallback={<p>WebGL 2 is required to show the model.</p>}
      >
        <View {...props} overlay={overlay} />
      </Canvas>
      <canvas className="guides" ref={overlay} aria-hidden="true" />
    </>
  );
}
