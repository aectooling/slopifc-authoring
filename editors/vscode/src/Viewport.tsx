import { Canvas, useThree, useFrame } from "@react-three/fiber";
import { useLayoutEffect, useRef } from "react";
import { OrbitControls } from "three/examples/jsm/controls/OrbitControls.js";
import * as THREE from "three";
import type { Scene } from "./scene";

import { drawGuides, type Guides, type XYZ } from "./datums";
type Props = {
  guides: Guides;
  scene: Scene;
  selected?: string;
  fit: number;
  select: (id?: string, point?: XYZ) => void;
  rendered: (camera: number[]) => void;
};

function View({
  scene,
  selected,
  fit,
  select,
  rendered,
  guides,
  overlay,
}: Props & { overlay: React.RefObject<HTMLCanvasElement | null> }) {
  const { camera, gl, invalidate } = useThree();
  const orbit = useRef<OrbitControls | null>(null);
  const fitted = useRef(-1);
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
    const { center, radius } = scene.bounds.getBoundingSphere(
      new THREE.Sphere(),
    );
    if (fitted.current !== fit) {
      // Fit the transformed mesh bounds in both screen directions. Retain
      // the current viewing angle when the user asks to reframe.
      const back =
        fitted.current < 0
          ? new THREE.Vector3(0.8, -1.35, 0.85).normalize()
          : lens.position.clone().sub(control.target).normalize();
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
      fitted.current = fit;
      control.update();
    }
    lens.near = Math.max(0.00001, radius / 5000);
    lens.far = Math.max(
      radius * 500,
      lens.position.distanceTo(center) + radius * 4,
    );
    lens.updateProjectionMatrix();
    report.current = true;
    invalidate();
  }, [scene, fit, camera, invalidate]);
  useLayoutEffect(() => {
    invalidate();
  }, [guides, invalidate]);
  useFrame(() => {
    if (overlay.current) drawGuides(overlay.current, camera, scene, guides);
    if (!report.current) return;
    report.current = false;
    const pose = [
      ...camera.position.toArray(),
      ...orbit.current!.target.toArray(),
    ];
    requestAnimationFrame(() => rendered(pose));
  });
  return (
    <>
      <hemisphereLight
        args={["#ffffff", "#dae1eb", 1.75]}
        position={[0, 0, 10]}
      />
      <directionalLight position={[6, -9, 13]} intensity={2.05} />
      <directionalLight position={[-8, 3, 5]} intensity={0.65} />
      {scene.parts.map(({ geometry, matrix, product, color, opacity }, i) => (
        <mesh
          key={i}
          geometry={geometry}
          matrix={matrix}
          matrixAutoUpdate={false}
          onClick={(e) => {
            e.stopPropagation();
            if (e.delta < 4) select(product.guid, e.point.toArray());
          }}
        >
          <meshStandardMaterial
            color={product.guid === selected ? "#ffb53e" : color}
            emissive={product.guid === selected ? "#9b4100" : "#000000"}
            roughness={0.8}
            transparent={opacity < 1}
            opacity={opacity}
            depthWrite={opacity >= 1}
            side={THREE.DoubleSide}
          />
        </mesh>
      ))}
    </>
  );
}

export function Viewport(props: Props) {
  const overlay = useRef<HTMLCanvasElement>(null);
  return (
    <>
      <Canvas
        frameloop="demand"
        dpr={[1, 2]}
        camera={{ fov: 38, up: [0, 0, 1] }}
        gl={{ antialias: true, alpha: true, toneMapping: THREE.NoToneMapping }}
        onPointerMissed={() => props.select()}
        fallback={<p>WebGL 2 is required for IFC preview.</p>}
      >
        <View {...props} overlay={overlay} />
      </Canvas>
      <canvas className="guides" ref={overlay} aria-hidden="true" />
    </>
  );
}
