import * as THREE from "three";

// What can hide a dimension is on this layer: neither what is see-through nor
// the section that fills a cut.
export const hiding = 1;
export const depthMaterial = new THREE.MeshDepthMaterial({
  depthPacking: THREE.RGBADepthPacking,
  side: THREE.DoubleSide,
});
const coarse = 3; // pixels of the page for one here
const target = new THREE.WebGLRenderTarget(1, 1);
let bytes = new Uint8Array(4);

// Draws how far away the model is, small. The answer says whether the model is
// in front of a place, given on the page and as its projected depth.
export type Behind = (x: number, y: number, z: number) => boolean;
export function depthOf(
  gl: THREE.WebGLRenderer,
  world: THREE.Scene,
  camera: THREE.Camera,
): Behind {
  const page = gl.domElement;
  const w = Math.max(2, Math.ceil(page.clientWidth / coarse)),
    h = Math.max(2, Math.ceil(page.clientHeight / coarse));
  if (target.width !== w || target.height !== h) {
    target.setSize(w, h);
    bytes = new Uint8Array(4 * w * h);
  }
  const colour = gl.getClearColor(new THREE.Color()),
    alpha = gl.getClearAlpha();
  const layers = camera.layers.mask;
  // An object never hides its own dimensions. Its copies come last.
  const meshes = world.children.filter(
    (m): m is THREE.InstancedMesh => m.userData.others !== undefined,
  );
  const counts = meshes.map((m) => m.count);
  for (const m of meshes) m.count = m.userData.others;
  world.overrideMaterial = depthMaterial;
  camera.layers.set(hiding);
  gl.setClearColor("#ffffff", 1);
  gl.setRenderTarget(target);
  gl.render(world, camera);
  gl.readRenderTargetPixels(target, 0, 0, w, h, bytes);
  gl.setRenderTarget(null);
  gl.setClearColor(colour, alpha);
  camera.layers.mask = layers;
  world.overrideMaterial = null;
  meshes.forEach((m, i) => (m.count = counts[i]));
  const at = (i: number, j: number) => {
    const n = 4 * (j * w + i);
    return bytes[n] / 2 ** 8 + bytes[n + 1] / 2 ** 16 + bytes[n + 2] / 2 ** 24;
  };
  return (x, y, z) => {
    const u = (x / page.clientWidth) * w - 0.5,
      v = (1 - y / page.clientHeight) * h - 0.5;
    const i = Math.floor(u),
      j = Math.floor(v);
    if (i < 0 || j < 0 || i > w - 2 || j > h - 2) return false;
    // All around it. So the face that it lies on is not in front of it, however
    // flat that is seen, and neither is a thin rail.
    const far = Math.max(
      at(i, j),
      at(i + 1, j),
      at(i, j + 1),
      at(i + 1, j + 1),
    );
    return far < (z + 1) / 2;
  };
}
