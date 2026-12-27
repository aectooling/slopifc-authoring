import * as T from "three";
import { OrbitControls } from "three/examples/jsm/controls/OrbitControls.js";
import { decode } from "../src/scene";

const $ = (sel) => document.querySelector(sel);
const data = decode(
  Uint8Array.from(atob($("#data").textContent), (c) => c.charCodeAt(0)).buffer,
);
const {
  grids: [grid],
  levels,
} = data.coordinates;
const [foundation, ground, first, loft] = levels
  .slice()
  .sort((a, b) => a.elevation - b.elevation);
const main = $("main"),
  model = $("#model"),
  overlay = $("#overlay"),
  ctx = overlay.getContext("2d");
const renderer = new T.WebGLRenderer({
  canvas: model,
  antialias: true,
  alpha: true,
});
renderer.localClippingEnabled = true;
const V = T.Vector3;
const scene = new T.Scene(),
  camera = new T.OrthographicCamera(-1, 1, 1, -1, 0.1, 200);
camera.up.set(0, 0, 1);
const orbit = new OrbitControls(camera, model);
orbit.maxPolarAngle = Math.PI / 2;
orbit.minZoom = 0.45;
orbit.maxZoom = 6;
const hemi = new T.HemisphereLight(0xfffdf5, 0xd8e4ee, 1.85);
hemi.position.set(0, 0, 10);
const sun = new T.DirectionalLight(0xfff5e4, 2.2);
sun.position.set(-7, -9, 14);
const fill = new T.DirectionalLight(0xe0f2ff, 0.58);
fill.position.set(7, 0, 2);
scene.add(hemi, sun, fill);
const cut = new T.Plane(new V(0, 0, -1), 30);
const edges = new Map(),
  meshes = [];
for (const part of data.parts) {
  const {
    geometry,
    matrix,
    color,
    opacity,
    product: { kind, name },
  } = part;
  if (
    kind === "IFCGEOGRAPHICELEMENT" ||
    kind === "IFCCIVILELEMENT" ||
    name === "Boundary fence"
  )
    continue;
  const mesh = new T.Mesh(
    geometry,
    new T.MeshStandardMaterial({
      color,
      side: T.DoubleSide,
      clippingPlanes: [cut],
      transparent: opacity < 1,
      opacity,
      depthWrite: opacity >= 1,
      polygonOffset: true,
      polygonOffsetUnits: 1,
      polygonOffsetFactor: 1,
    }),
  );
  mesh.applyMatrix4(matrix);
  mesh.userData.part = part;
  scene.add(mesh);
  meshes.push(mesh);
  if (!edges.has(geometry))
    edges.set(geometry, new T.EdgesGeometry(geometry, 35));
  mesh.add(
    new T.LineSegments(
      edges.get(geometry),
      new T.LineBasicMaterial({
        color: 0x182d33,
        transparent: true,
        opacity: 0.29,
        clippingPlanes: [cut],
      }),
    ),
  );
}
const views = [...document.querySelectorAll("nav button")];
const teal = "#006761",
  rust = "#9c431f";
let w,
  h,
  dpr,
  view = 0,
  showGrids = true,
  showLevels = true,
  selected,
  playing = false,
  raf;
const x0 = grid.x[0].offset,
  x1 = grid.x.at(-1).offset,
  y0 = grid.y[0].offset,
  y1 = grid.y.at(-1).offset;
const extension = grid.extension;
const centerX = (x0 + x1) / 2,
  centerY = (y0 + y1) / 2;
const format = (n) => (n > 0 ? "+" : "") + n.toFixed(3) + " m";
const planLevel = () => (view === 2 ? ground : first);
function fit(angle = 0.54, tilt = 0.48) {
  const plan = view >= 2,
    front = view === 1,
    narrow = w < 600;
  const labelWidth = showLevels && !plan ? (narrow ? 84 : 144) : 0;
  const pixelScale = Math.min(
    (w - labelWidth) / (plan ? 19.7 : front ? 18.7 : 22.6),
    h / (plan ? 13.8 : front ? 14.2 : 19.4),
  );
  camera.left = -w / 2 / pixelScale;
  camera.right = -camera.left;
  camera.top = h / 2 / pixelScale;
  camera.bottom = -camera.top;
  camera.zoom = 1;
  camera.updateProjectionMatrix();
  const axis = plan
    ? new V(0, -0.00001, 1)
    : front
      ? new V(0, -1, 0)
      : new V(
          Math.sin(angle) * Math.cos(tilt),
          -Math.cos(angle) * Math.cos(tilt),
          Math.sin(tilt),
        );
  const right = new V().crossVectors(camera.up, axis).normalize();
  orbit.target
    .set(centerX, centerY, plan ? planLevel().elevation : front ? 4.25 : 3.65)
    .addScaledVector(right, labelWidth / 2 / pixelScale);
  camera.position.copy(orbit.target).addScaledVector(axis, 55);
  orbit.update();
}
function project(x, y, z) {
  const p = new V(x, y, z).project(camera);
  return [((1 + p.x) * w) / 2, ((1 - p.y) * h) / 2];
}
function line(a, b, color, dashed = true) {
  ctx.beginPath();
  ctx.moveTo(...a);
  ctx.lineTo(...b);
  ctx.setLineDash(dashed ? [7, 4, 1.5, 4] : []);
  ctx.lineWidth = 3;
  ctx.strokeStyle = "rgba(255,255,255,.78)";
  ctx.stroke();
  ctx.lineWidth = color === rust ? 1.75 : 1.4;
  ctx.strokeStyle = color;
  ctx.stroke();
  ctx.setLineDash([]);
}
function pill(x, y, text, tint, r = 11, width = 0) {
  ctx.font = "600 " + (w < 600 ? 11 : 12) + 'px "Segoe UI",sans-serif';
  const len = width || Math.max(2 * r, ctx.measureText(text).width + 16);
  ctx.fillStyle = tint;
  ctx.beginPath();
  ctx.roundRect(x - len / 2, y - r, len, r * 2, r);
  ctx.fill();
  ctx.fillStyle = "#fff";
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
  ctx.fillText(text, x, y + 0.5);
}
function draw() {
  renderer.render(scene, camera);
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, w, h);
  const labels = [];
  const plan = view >= 2,
    front = view === 1,
    z = plan ? planLevel().elevation : grid.elevation;
  if (showGrids) {
    const axis = (a, b, tag) => {
      line(a, b, teal);
      labels.push([a, b, tag]);
    };
    for (const { tag, offset: x } of grid.x) {
      if (front) axis(project(x, 0, -1.95), project(x, 0, 10.4), tag);
      else
        axis(project(x, y0 - extension, z), project(x, y1 + extension, z), tag);
    }
    if (!front)
      for (const { tag, offset: y } of grid.y)
        axis(project(x0 - extension, y, z), project(x1 + extension, y, z), tag);
    if (plan) {
      const dimension = (a, b, text) => {
        ctx.font = "600 " + (w < 600 ? 10 : 12) + 'px "Segoe UI",sans-serif';
        ctx.textAlign = "center";
        ctx.textBaseline = "middle";
        ctx.fillStyle = teal;
        const length = Math.hypot(a[0] - b[0], a[1] - b[1]);
        if (length < ctx.measureText(text).width + 2) return;
        ctx.save();
        ctx.translate((a[0] + b[0]) / 2, (a[1] + b[1]) / 2);
        if (a[0] === b[0]) ctx.rotate(-Math.PI / 2);
        ctx.fillText(text, 0, 0);
        ctx.restore();
      };
      for (const [i, a] of grid.x.slice(1).entries())
        dimension(
          labels[i][1],
          labels[i + 1][1],
          String(Math.round((a.offset - grid.x[i].offset) * 1e4) / 10),
        );
      for (const [i, a] of grid.y.slice(1).entries())
        dimension(
          labels[grid.x.length + i][1],
          labels[grid.x.length + i + 1][1],
          String(Math.round((a.offset - grid.y[i].offset) * 1e4) / 10),
        );
    }
  }
  if (showLevels && !plan) {
    const narrow = w < 600,
      labelWidth = narrow ? 90 : 161;
    const lineY = front ? 0 : y0;
    const end = project(x1, lineY, 0);
    const labelX = Math.min(
      w - labelWidth / 2 - 9,
      Math.max(w * 0.83, end[0] + labelWidth / 2 + 22),
    );
    let last = -Infinity;
    for (const l of [loft, first, ground, foundation]) {
      const a = project(x0, lineY, l.elevation),
        b = project(x1, lineY, l.elevation);
      const y = Math.max(last + (narrow ? 23 : 28), b[1]);
      last = y;
      line(a, b, rust);
      line(b, [labelX - labelWidth / 2 + 4, y], rust, false);
      if (narrow) {
        const text =
          l.name.replace(" floor", "").replace("Foundations", "Base") +
          " " +
          l.elevation.toFixed(1);
        pill(labelX, y, text, rust, 10, labelWidth);
      } else
        pill(
          labelX,
          y,
          l.name + "   " + format(l.elevation),
          rust,
          11,
          labelWidth,
        );
    }
  }
  if (showLevels && plan) {
    const l = planLevel();
    pill(w / 2, 18, l.name + "   " + format(l.elevation), rust);
  }
  const used = [];
  for (const [a, b, tag] of labels) {
    const r = w < 600 ? 8 : 11;
    const delta = Math.hypot(b[0] - a[0], b[1] - a[1]) || 1;
    const extend = (k) => [
      a[0] + ((a[0] - b[0]) * k) / delta,
      a[1] + ((a[1] - b[1]) * k) / delta,
    ];
    for (const p of [a, extend(r), extend(2 * r), extend(4 * r), b]) {
      if (
        p[0] < r ||
        p[1] < r ||
        p[0] > w - r ||
        p[1] > h - r ||
        used.some((q) => Math.hypot(p[0] - q[0], p[1] - q[1]) < 2 * r)
      )
        continue;
      if (p !== a && p !== b) line(a, p, teal);
      pill(...p, tag, teal, r, 2 * r);
      used.push(p);
      break;
    }
  }
}
function select(mesh) {
  for (const m of meshes)
    m.material.emissive.set(
      mesh && mesh.userData.part.product.guid === m.userData.part.product.guid
        ? 0xa54c08
        : 0,
    );
  selected = mesh;
  $("#detail").textContent = mesh
    ? mesh.userData.part.product.name + " · " + mesh.userData.part.product.kind
    : view >= 2
      ? "Cut at " + format(cut.constant) + (showGrids ? " · Bays in mm" : "")
      : view === 1
        ? "Front elevation · m"
        : "Axonometric · m";
  $("#hint").textContent =
    (view === 0 ? "Drag to orbit" : "Drag to pan") +
    "   /   Scroll to zoom   /   Click to inspect";
}
function setView(i) {
  view = i;
  views.forEach((b, j) => b.setAttribute("aria-pressed", String(j === view)));
  orbit.enableRotate = view === 0;
  orbit.mouseButtons.LEFT = view === 0 ? T.MOUSE.ROTATE : T.MOUSE.PAN;
  orbit.touches.ONE = view === 0 ? T.TOUCH.ROTATE : T.TOUCH.PAN;
  cut.constant = view >= 2 ? planLevel().elevation + 1.2 : 30;
  for (const mesh of meshes) {
    const p = mesh.userData.part;
    const wall =
      view >= 2 &&
      p.product.kind === "IFCWALL" &&
      p.geometry.boundingBox.clone().applyMatrix4(p.matrix).max.z >
        cut.constant;
    mesh.material.side = wall ? T.BackSide : T.DoubleSide;
    mesh.material.polygonOffsetUnits = wall ? -24 : 1;
    mesh.material.color.copy(wall ? new T.Color(0x304b50) : p.color);
  }
  select(null);
  fit();
  draw();
}
const tour = $("#tour");
function stop() {
  cancelAnimationFrame(raf);
  playing = false;
  tour.innerHTML = "▶ &nbsp; Tour";
}
function tick(s) {
  const i = s < 5 ? 0 : s < 9 ? 1 : s < 13 ? 2 : s < 17 ? 3 : 0;
  if (view !== i) setView(i);
  if (i === 0) {
    fit(
      s < 5 ? 0.54 - 0.105 * s : 0.015 + 0.175 * (s - 17),
      s < 5 ? 0.48 - 0.045 * s : 0.255 + 0.075 * (s - 17),
    );
    draw();
  }
}
function flags() {
  $("#grids").setAttribute("aria-pressed", String(showGrids));
  $("#levels").setAttribute("aria-pressed", String(showLevels));
  select(selected);
  draw();
}
tour.onclick = () => {
  if (playing) {
    stop();
    return;
  }
  playing = true;
  showGrids = showLevels = true;
  flags();
  setView(0);
  tour.textContent = "Ⅱ   Pause";
  const start = performance.now();
  const animate = (now) => {
    const t = (now - start) / 1000;
    if (t >= 20) {
      stop();
      setView(0);
      return;
    }
    tick(t);
    raf = requestAnimationFrame(animate);
  };
  raf = requestAnimationFrame(animate);
};
views.forEach(
  (b, i) =>
    (b.onclick = () => {
      stop();
      setView(i);
    }),
);
$("#grids").onclick = () => {
  stop();
  showGrids = !showGrids;
  flags();
};
$("#levels").onclick = () => {
  stop();
  showLevels = !showLevels;
  flags();
};
$("#fit").onclick = () => {
  stop();
  setView(view);
};
orbit.addEventListener("change", draw);
orbit.addEventListener("start", stop);
let down;
model.onpointerdown = (e) => (down = [e.clientX, e.clientY]);
model.onpointerup = (e) => {
  if (!down || Math.hypot(e.clientX - down[0], e.clientY - down[1]) > 4) return;
  const ray = new T.Raycaster();
  ray.setFromCamera(
    { x: (e.offsetX / w) * 2 - 1, y: 1 - (e.offsetY / h) * 2 },
    camera,
  );
  const hit = ray
    .intersectObjects(meshes, false)
    .find((v) => v.point.z <= cut.constant);
  select(hit?.object);
  draw();
};
function resize() {
  w = main.clientWidth;
  h = main.clientHeight;
  dpr = Math.min(2, window.devicePixelRatio);
  renderer.setPixelRatio(dpr);
  renderer.setSize(w, h, false);
  overlay.width = w * dpr;
  overlay.height = h * dpr;
  setView(view);
}
resize();
new ResizeObserver(resize).observe(main);
if (location.hash === "#film") window.seek = tick;
