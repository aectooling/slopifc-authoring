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
const pale = new THREE.Color("#f2f2f2");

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
  const fitted = useRef({ model: "", fit: -1 });
  const report = useRef(false);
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
    const center = scene.bounds.getCenter(new THREE.Vector3());
    const known = fitted.current.model === model && fitted.current.fit >= 0;
    if (!known || fitted.current.fit !== fit) {
      // Fit the transformed mesh bounds in both screen directions. Retain
      // the current viewing angle when the user asks to reframe.
      const back = known
        ? lens.position.clone().sub(control.target).normalize()
        : new THREE.Vector3(0.8, -1.35, 0.85).normalize();
      const right = new THREE.Vector3().crossVectors(lens.up, back).normalize();
      const up = new THREE.Vector3().crossVectors(back, right);
      const tan = Math.tan(THREE.MathUtils.degToRad(lens.fov / 2));
      const point = new THREE.Vector3();
      let distance = 0;
      for (const { geometry, matrix } of scene.parts) {
        const { min, max } = geometry.boundingBox!;
        for (let i = 0; i < 8; i++) {
          point
            .set(
              i & 1 ? min.x : max.x,
              i & 2 ? min.y : max.y,
              i & 4 ? min.z : max.z,
            )
            .applyMatrix4(matrix)
            .sub(center);
          const extent = Math.max(
            Math.abs(right.dot(point)) / lens.aspect,
            Math.abs(up.dot(point)),
          );
          distance = Math.max(
            distance,
            back.dot(point) + (extent * 1.12) / tan,
          );
        }
      }
      control.target.copy(center);
      lens.position.copy(center).addScaledVector(back, distance);
      fitted.current = { model, fit };
      control.update();
    }
    report.current = true;
    invalidate();
  }, [scene, model, fit, camera, invalidate]);
  useLayoutEffect(() => {
    invalidate();
  }, [guides, invalidate]);
  useFrame(() => {
    // Keep the depth range tight, or thin boards show their dark insides.
    const lens = camera as THREE.PerspectiveCamera;
    const { center, radius } = scene.bounds.getBoundingSphere(
      new THREE.Sphere(),
    );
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
                key={cut == null ? "whole" : "cut"}
                color={faded ? color.clone().lerp(pale, 0.72) : color}
                roughness={0.8}
                transparent={clear}
                opacity={opacity}
                depthWrite={!clear}
                side={cut == null ? THREE.DoubleSide : THREE.FrontSide}
                clippingPlanes={planes}
              />
            </mesh>
            {/* Through the cut one sees the far inside of a solid. Flat and
                dark, that reads as the filled section. */}
            {cut != null && !clear && (
              <mesh {...mesh}>
                <meshBasicMaterial
                  color={hit ? "#000" : faded ? "#8a8a8a" : "#1a1a1a"}
                  side={THREE.BackSide}
                  clippingPlanes={planes}
                />
              </mesh>
            )}
          </Fragment>
        );
      })}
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
