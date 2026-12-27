import {
  Canvas,
  events,
  useFrame,
  useThree,
  type ThreeEvent,
} from "@react-three/fiber";
import { Fragment, useLayoutEffect, useMemo, useRef } from "react";
import { OrbitControls } from "three/examples/jsm/controls/OrbitControls.js";
import * as THREE from "three";
import type { Scene } from "./scene";
import { drawGuides, type Guides, type XYZ } from "./datums";
type Props = {
  guides: Guides;
  scene: Scene;
  model: string;
  fit: number;
  cut?: number;
  selected: string[];
  pick: (guid?: string, point?: XYZ) => void;
  rendered?: (camera: number[]) => void;
};
// Behind each pixel, count the back faces less the front faces that the cut
// left. Anything but zero is inside a solid, and the section is filled there.
const count = {
  colorWrite: false,
  depthWrite: false,
  depthTest: false,
  stencilWrite: true,
};
const pale = new THREE.Color("#f2f2f2");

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
  selected,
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
  }, [guides, invalidate]);
  useFrame(() => {
    // Keep the depth range tight, or thin boards show their dark insides.
    const lens = camera as THREE.PerspectiveCamera;
    const distance = lens.position.distanceTo(center);
    lens.near = Math.max(radius / 5000, 0.9 * (distance - radius));
    lens.far = distance + 2 * radius;
    lens.updateProjectionMatrix();
    if (overlay.current) drawGuides(overlay.current, camera, scene, guides);
    if (!report.current) return;
    report.current = false;
    const pose = [
      ...camera.position.toArray(),
      ...orbit.current!.target.toArray(),
    ];
    requestAnimationFrame(() => rendered?.(pose));
  });
  const planes = useMemo(
    () =>
      cut == null ? [] : [new THREE.Plane(new THREE.Vector3(0, 0, -1), cut)],
    [cut],
  );
  return (
    <>
      <hemisphereLight
        args={["#ffffff", "#dae1eb", 1.75]}
        position={[0, 0, 10]}
      />
      <directionalLight position={[6, -9, 13]} intensity={2.05} />
      <directionalLight position={[-8, 3, 5]} intensity={0.65} />
      {scene.parts.map(({ geometry, matrix, product, color, opacity }, i) => {
        const hit = selected.includes(product.guid);
        const faded = selected.length > 0 && !hit;
        const clear = opacity < 1;
        const mesh = {
          geometry,
          matrix,
          matrixAutoUpdate: false,
          onClick: (e: ThreeEvent<MouseEvent>) => {
            e.stopPropagation();
            if (e.delta < 4) pick(product.guid, e.point.toArray());
          },
        };
        return (
          <Fragment key={i}>
            <mesh {...mesh}>
              <meshStandardMaterial
                color={faded ? color.clone().lerp(pale, 0.72) : color}
                roughness={0.8}
                transparent={clear}
                opacity={opacity}
                depthWrite={!clear}
                side={THREE.DoubleSide}
                clippingPlanes={planes}
              />
            </mesh>
            {cut != null && !clear && (
              <>
                <mesh {...mesh} onClick={undefined} renderOrder={-2}>
                  <meshBasicMaterial
                    {...count}
                    side={THREE.BackSide}
                    stencilZPass={THREE.IncrementWrapStencilOp}
                    clippingPlanes={planes}
                  />
                </mesh>
                <mesh {...mesh} onClick={undefined} renderOrder={-2}>
                  <meshBasicMaterial
                    {...count}
                    side={THREE.FrontSide}
                    stencilZPass={THREE.DecrementWrapStencilOp}
                    clippingPlanes={planes}
                  />
                </mesh>
              </>
            )}
          </Fragment>
        );
      })}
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
