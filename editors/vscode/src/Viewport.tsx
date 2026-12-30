import {
  Canvas,
  events,
  useFrame,
  useThree,
  type ThreeEvent,
} from "@react-three/fiber";
import { useCallback, useLayoutEffect, useMemo, useRef, useState } from "react";
import { OrbitControls } from "three/examples/jsm/controls/OrbitControls.js";
import * as THREE from "three";
import type { Room, Scene } from "./scene";
import { placeRooms, squareMetres } from "./rooms";
import { drawFlow, type Arrows } from "./flow";
import { drawGuides, type Guides, type XYZ } from "./datums";
import {
  drawDimensions,
  Labels,
  type Gripped,
  type Handles,
  type Placed,
} from "./dimensions";
import { depthMaterial, depthOf, hiding } from "./depth";
import {
  closestReference,
  drawReferences,
  projectReferences,
  referencesIn,
  visibility,
  type ReferenceProps,
} from "./references";
import { gesture } from "./gesture.mjs";
export type Framing = { direction?: XYZ; selection?: string[] };
type Props = ReferenceProps & {
  colours?: Map<string, string>;
  guides: Guides;
  scene: Scene;
  model: string;
  fit: Framing;
  cut?: number;
  hidden: Set<string>; // products that do not stand at the chosen stage
  rooms?: Room[]; // visible labels in the isolated room view
  selected: string[];
  chain?: Set<string>; // what is upstream and downstream, drawn dark
  arrows: Arrows; // what feeds what, drawn over the model
  pick: (guid?: string, point?: XYZ) => void;
  rendered?: (camera: number[]) => void;
  handles?: Handles; // the dimensions of what is selected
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
  colours,
  hidden,
  chain,
  selected,
  also,
  shift,
  cut,
  pick,
}: {
  parts: Part[];
  colours?: Props["colours"];
  hidden: Set<string>;
  chain?: Set<string>;
  selected: Set<string>;
  also?: Set<string>; // what changes with the dimension under the mouse
  shift?: XYZ; // the selected are drawn moved by this
  cut: boolean;
  pick: Props["pick"];
}) {
  const { geometry, opacity } = all[0];
  // The selected come last, so that the others can be drawn without them.
  const [parts, others] = useMemo(() => {
    const parts = all.filter((p) => !hidden.has(p.product.guid));
    const is = (p: Part) => selected.has(p.product.guid);
    const others = parts.filter((p) => !is(p));
    return [[...others, ...parts.filter(is)], others.length];
  }, [all, hidden, selected]);
  const material = solidOf(opacity);
  const solid = useRef<THREE.InstancedMesh>(null);
  // Only a group with something selected in it follows a drag.
  const held = useMemo(
    () => parts.some((p) => selected.has(p.product.guid)) && selected,
    [parts, selected],
  );
  const by = held ? shift : undefined;
  const place = useCallback(
    (mesh: THREE.InstancedMesh | null) => {
      if (!mesh) return;
      const moved = new THREE.Matrix4();
      parts.forEach(({ matrix, product }, i) => {
        if (!by || !held || !held.has(product.guid))
          return mesh.setMatrixAt(i, matrix);
        moved.makeTranslation(...by).multiply(matrix);
        mesh.setMatrixAt(i, moved);
      });
      mesh.instanceMatrix.needsUpdate = true;
      mesh.count = parts.length;
      mesh.visible = parts.length > 0;
      mesh.userData.parts = parts;
    },
    [parts, held, by],
  );
  useLayoutEffect(() => {
    const mesh = solid.current!;
    place(mesh);
    mesh.userData.others = others;
    if (opacity === 1) mesh.layers.enable(hiding);
    mesh.computeBoundingSphere();
  }, [place, others, opacity]);
  useLayoutEffect(() => {
    const mesh = solid.current!;
    const color = new THREE.Color();
    parts.forEach((part, i) => {
      color.copy(part.color);
      const { guid } = part.product;
      if (colours) {
        const tint = colours.get(guid);
        if (tint) color.set(tint);
        else color.lerp(pale, 0.8);
      }
      if (selected.has(guid)) return mesh.setColorAt(i, color);
      if (chain?.has(guid)) color.lerp(ink, 0.75);
      else if (also?.has(guid)) color.lerp(pale, 0.25);
      else if (selected.size) color.lerp(pale, 0.72);
      mesh.setColorAt(i, color);
    });
    if (mesh.instanceColor) mesh.instanceColor.needsUpdate = true;
  }, [parts, selected, chain, also, colours]);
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

function* corners(scene: Scene, selected?: Set<string>) {
  const point = new THREE.Vector3();
  for (const { geometry, matrix, product } of scene.parts) {
    if (selected && !selected.has(product.guid)) continue;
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
  colours,
  scene,
  model,
  fit,
  cut,
  hidden,
  selected,
  chain,
  arrows,
  pick,
  pickReference,
  referenceFeatures,
  selectedReferences,
  rendered,
  guides,
  rooms,
  tags,
  overlay,
  handles,
  labels,
  gripped,
  placed,
  also,
}: Props & {
  overlay: React.RefObject<HTMLCanvasElement | null>;
  tags: React.RefObject<Map<string, HTMLButtonElement>>;
  labels: React.RefObject<Placed>;
  gripped: React.RefObject<Gripped | undefined>;
  placed: React.RefObject<(dimensions: Handles) => void>;
  also?: Set<string>;
}) {
  const { camera, gl, invalidate, scene: world } = useThree();
  const isolated = !!rooms;
  const references = useMemo(() => {
    if (!pickReference && !selectedReferences?.some(Boolean)) return;
    const refs = referencesIn(
      scene,
      hidden,
      isolated,
      pickReference ? undefined : selectedReferences,
      pickReference ? referenceFeatures : undefined,
    );
    if (!refs.length) return;
    const canvas = gl.domElement;
    let width = 0,
      height = 0;
    const last = new THREE.Matrix4(),
      current = new THREE.Matrix4();
    let segments: ReturnType<typeof projectReferences>;
    // The pointer moves more often than the camera. Only reproject the model
    // when a view, cut or scene change invalidates its screen coordinates.
    const at = (e?: MouseEvent) => {
      camera.updateMatrixWorld();
      current.multiplyMatrices(
        camera.projectionMatrix,
        camera.matrixWorldInverse,
      );
      if (
        !segments ||
        !last.equals(current) ||
        width !== canvas.clientWidth ||
        height !== canvas.clientHeight
      ) {
        width = canvas.clientWidth;
        height = canvas.clientHeight;
        last.copy(current);
        segments = projectReferences(
          refs,
          camera as THREE.PerspectiveCamera,
          width,
          height,
          cut,
        );
      }
      const visible = visibility(world, camera, width, height, cut);
      const box = canvas.getBoundingClientRect();
      const hover =
        e &&
        closestReference(
          segments,
          e.clientX - box.left,
          e.clientY - box.top,
          visible,
        );
      return { segments, visible, hover };
    };
    return at;
  }, [
    camera,
    gl,
    world,
    scene,
    cut,
    hidden,
    isolated,
    pickReference,
    referenceFeatures,
    selectedReferences,
  ]);
  const pointer = useRef<PointerEvent>(undefined);
  useLayoutEffect(() => {
    if (!references || !pickReference) return;
    const canvas = gl.domElement;
    let down: PointerEvent | undefined;
    const start = (e: PointerEvent) => {
      down = e;
    };
    const move = (e: PointerEvent) => {
      pointer.current = e.buttons || e.type === "pointerleave" ? undefined : e;
      invalidate();
    };
    const click = (e: MouseEvent) => {
      if (
        !down ||
        e.button !== 0 ||
        Math.hypot(e.clientX - down.clientX, e.clientY - down.clientY) >= 4
      )
        return;
      const { hover } = references(e);
      if (!hover) return; // ordinary product pick or click in empty space
      e.stopPropagation();
      pickReference(hover.ref);
    };
    canvas.addEventListener("pointerdown", start);
    canvas.addEventListener("pointermove", move);
    canvas.addEventListener("pointerleave", move);
    canvas.addEventListener("click", click, true);
    return () => {
      canvas.removeEventListener("pointerdown", start);
      canvas.removeEventListener("pointermove", move);
      canvas.removeEventListener("pointerleave", move);
      canvas.removeEventListener("click", click, true);
      canvas.style.cursor = "";
      pointer.current = undefined;
    };
  }, [gl, references, pickReference, invalidate]);
  // What is drawn over the model, with the camera as it is.
  const drawOver = (dimensions = handles) => {
    if (!overlay.current) return;
    drawGuides(overlay.current, camera, scene, guides);
    if (rooms)
      placeRooms(
        overlay.current,
        camera,
        tags.current,
        rooms,
        selected[0],
        cut,
        dimensions?.shift,
      );
    drawFlow(overlay.current, camera, arrows);
    if (dimensions)
      drawDimensions(
        overlay.current,
        camera,
        dimensions,
        labels.current,
        scene.bounds.min.z,
        depthOf(gl, world, camera),
        gripped.current,
      );
    if (references) {
      const { segments, visible, hover } = references(pointer.current);
      if (pickReference) gl.domElement.style.cursor = hover ? "crosshair" : "";
      drawReferences(
        overlay.current,
        segments,
        selectedReferences,
        hover,
        visible,
      );
    }
  };
  placed.current = drawOver;
  const which = selected.join();
  useLayoutEffect(() => labels.current.places.clear(), [which, labels]);
  const orbit = useRef<OrbitControls | null>(null);
  const fitted = useRef<{ model: string; fit: Framing; scene: Scene }>(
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
  const previewing = !!handles?.preview;
  useLayoutEffect(() => {
    // Previewing an edit must not move the camera or replace its last fit.
    if (previewing) return invalidate();
    const lens = camera as THREE.PerspectiveCamera;
    const control = orbit.current!;
    const last = fitted.current;
    const known = last?.model === model;
    if (!known || last.fit !== fit || hasLeft(last.scene, scene, lens)) {
      // Fit the transformed mesh bounds in both screen directions. Retain
      // the current viewing angle when the user asks to reframe.
      const request = known && last.fit !== fit ? fit : undefined;
      const back = request?.direction
        ? new THREE.Vector3(...request.direction).normalize()
        : known
          ? lens.position.clone().sub(control.target).normalize()
          : new THREE.Vector3(0.8, -1.35, 0.85).normalize();
      let target = center,
        selected: Set<string> | undefined;
      if (request?.selection?.length) {
        const ids = new Set(request.selection);
        const bounds = new THREE.Box3();
        for (const point of corners(scene, ids)) bounds.expandByPoint(point);
        if (!bounds.isEmpty()) {
          selected = ids;
          target = bounds.getCenter(new THREE.Vector3());
        }
      }
      const right = new THREE.Vector3().crossVectors(lens.up, back).normalize();
      const up = new THREE.Vector3().crossVectors(back, right);
      const tan = Math.tan(THREE.MathUtils.degToRad(lens.fov / 2));
      let distance = 0;
      for (const point of corners(scene, selected)) {
        point.sub(target);
        const extent = Math.max(
          Math.abs(right.dot(point)) / lens.aspect,
          Math.abs(up.dot(point)),
        );
        distance = Math.max(
          distance,
          back.dot(point) + (extent * (selected ? 1.45 : 1.12)) / tan,
        );
      }
      control.target.copy(target);
      lens.position.copy(target).addScaledVector(back, distance);
      control.update();
    }
    fitted.current = { model, fit, scene };
    report.current = true;
    invalidate();
  }, [scene, center, model, fit, camera, invalidate, previewing]);
  useLayoutEffect(() => {
    invalidate();
  }, [
    guides,
    colours,
    hidden,
    arrows,
    handles,
    also,
    rooms,
    selected,
    references,
    chain,
    invalidate,
  ]);
  useFrame(() => {
    // Keep the depth range tight, or thin boards show their dark insides.
    const lens = camera as THREE.PerspectiveCamera;
    const distance = lens.position.distanceTo(center);
    lens.near = Math.max(radius / 5000, 0.9 * (distance - radius));
    lens.far = distance + 2 * radius;
    lens.updateProjectionMatrix();
    drawOver();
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
  const [sx, sy, sz] = handles?.shift ?? [0, 0, 0];
  const shift = useMemo<XYZ | undefined>(
    () => (sx || sy || sz ? [sx, sy, sz] : undefined),
    [sx, sy, sz],
  );
  // Dragging on what is selected moves it. Anywhere else the view turns.
  const live = useRef({ handles, chosen, cut, scene, shift });
  live.current = { handles, chosen, cut, scene, shift };
  useLayoutEffect(() => {
    const canvas = gl.domElement;
    const lens = camera as THREE.PerspectiveCamera;
    const root = canvas.closest<HTMLElement>(".viewer") ?? canvas;
    const ray = new THREE.Raycaster();
    const aim = (e: PointerEvent) => {
      const box = canvas.getBoundingClientRect();
      const x = ((e.clientX - box.left) / box.width) * 2 - 1,
        y = 1 - ((e.clientY - box.top) / box.height) * 2;
      ray.setFromCamera(new THREE.Vector2(x, y), camera);
      return box;
    };
    const ways = () => live.current.handles?.ways ?? [];
    const reach = new THREE.Box3();
    const over = (e: PointerEvent) => {
      const { chosen, scene, shift } = live.current;
      let on = false;
      if (e.target === canvas && !e.buttons && ways().length) {
        aim(e);
        if (shift) ray.ray.origin.sub(new THREE.Vector3(...shift));
        on = scene.parts.some(
          (p) =>
            chosen.has(p.product.guid) &&
            ray.ray.intersectsBox(
              reach.copy(p.geometry.boundingBox!).applyMatrix4(p.matrix),
            ),
        );
      }
      canvas.style.cursor = on ? "move" : "";
    };
    const down = (e: PointerEvent) => {
      const modified = e.ctrlKey || e.shiftKey || e.altKey || e.metaKey;
      if (e.button !== 0 || e.target !== canvas || modified || !ways().length)
        return;
      aim(e);
      const { chosen, cut } = live.current;
      // What is in front counts, as for a click.
      const hit = ray
        .intersectObjects(world.children, false)
        .find((h) => h.object.userData.parts && h.point.z <= (cut ?? Infinity));
      const part: Part | undefined =
        hit?.object.userData.parts[hit.instanceId!];
      if (!hit || !part || !chosen.has(part.product.guid)) return;
      // Neither the orbit nor the click gets to see it.
      e.stopPropagation();
      e.preventDefault();
      // What is being typed elsewhere goes into the text first.
      (document.activeElement as HTMLElement | null)?.blur();
      const from = hit.point,
        x = e.clientX,
        y = e.clientY;
      let way: THREE.Vector3 | undefined,
        session: ReturnType<Handles["drag"]> | undefined;
      const flat = (p: THREE.Vector3) => p.clone().project(camera);
      const move = (e: PointerEvent) => {
        const mouse = new THREE.Vector2(e.clientX - x, y - e.clientY);
        if (!session) {
          if (mouse.length() < 4) return;
          // The dimension that goes most the way of the mouse, if any goes that
          // way at all. One that moves other things too has to fit better.
          let best = 0.3,
            key: string | undefined;
          for (const d of ways()) {
            const along = new THREE.Vector3(...d.along);
            const seen = flat(from.clone().add(along)).sub(flat(from));
            const on = new THREE.Vector2(seen.x * lens.aspect, seen.y);
            if (on.length() < 1e-6) continue;
            const fit =
              Math.abs(on.normalize().dot(mouse.clone().normalize())) *
              (d.others.length ? 0.6 : 1);
            if (fit <= best) continue;
            best = fit;
            way = along;
            key = d.key;
          }
          if (!key) return;
          session = live.current.handles!.drag(key);
          canvas.style.cursor = "grabbing";
        }
        // The place on the line of the drag nearest to the ray of the mouse.
        aim(e);
        const { origin, direction } = ray.ray;
        const apart = from.clone().sub(origin);
        const b = way!.dot(direction),
          d = way!.dot(apart),
          f = direction.dot(apart);
        if (1 - b * b < 1e-4) return;
        const metres = (b * f - d) / (1 - b * b);
        session.to(Math.min(1000, Math.max(-1000, metres)), e.shiftKey);
      };
      gesture(move, (cancelled) => {
        canvas.style.cursor = "";
        session?.end(cancelled);
      });
    };
    root.addEventListener("pointerdown", down, true);
    root.addEventListener("pointermove", over);
    return () => {
      root.removeEventListener("pointerdown", down, true);
      root.removeEventListener("pointermove", over);
    };
  }, [camera, gl, world]);
  useLayoutEffect(() => {
    const planes =
      cut == null ? null : [new THREE.Plane(new THREE.Vector3(0, 0, -1), cut)];
    for (const material of [...solids.values(), ...counts, depthMaterial])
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
          colours={colours}
          hidden={hidden}
          chain={chain}
          selected={chosen}
          also={also}
          shift={shift}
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
  const tags = useRef(new Map<string, HTMLButtonElement>());
  const cut = useRef<number>(undefined);
  cut.current = props.cut;
  const labels = useRef<Placed>({
    elements: new Map(),
    tracks: new Map(),
    places: new Map(),
    centres: new WeakMap(),
  });
  const gripped = useRef<Gripped>(undefined);
  const placed = useRef<(dimensions: Handles) => void>(() => {});
  // The products that change with the dimension under the mouse or in the hand.
  const [hovered, hover] = useState<string[]>();
  const { handles } = props;
  const using = (key?: string) =>
    key === undefined
      ? undefined
      : (handles?.ways.find((w) => w.key === key)?.others ??
        handles?.strings.flatMap((s) => s.parts).find((p) => p.number === key)
          ?.others);
  const others =
    using(handles?.held) ?? (handles && hovered) ?? using(handles?.lit);
  const also = useMemo(
    () => (others?.length ? new Set(others) : undefined),
    [others],
  );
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
        <View
          {...props}
          overlay={overlay}
          tags={tags}
          labels={labels}
          gripped={gripped}
          placed={placed}
          also={also}
        />
      </Canvas>
      <canvas className="guides" ref={overlay} aria-hidden="true" />
      {props.rooms?.map(({ product, name, area }) => (
        <button
          className="room-label"
          key={product.guid}
          ref={(el) => {
            if (el) tags.current.set(product.guid, el);
            else tags.current.delete(product.guid);
          }}
          title={product.name}
          aria-pressed={props.selected.includes(product.guid)}
          onClick={() => props.pick(product.guid)}
        >
          <strong>{name}</strong>
          {squareMetres(area)}
        </button>
      ))}
      {handles && (
        <Labels
          handles={handles}
          at={labels}
          hover={hover}
          placed={placed}
          gripped={gripped}
        />
      )}
    </>
  );
}
