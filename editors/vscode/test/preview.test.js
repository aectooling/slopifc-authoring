const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const { buildSync } = require("esbuild");
const { Raycaster, Vector3, Mesh, DoubleSide } = require("three");
const root = path.resolve(__dirname, "../../..");
const exe =
  process.env.SLOPIFC_WORKER ||
  path.resolve(
    root,
    "zig-out/bin/slopifc-authoring" +
      (process.platform === "win32" ? ".exe" : ""),
  );
const file = (name) => path.resolve(root, "examples", name + ".slopifc");
function load(name, extension = ".ts", globals = {}, modules = {}) {
  const code = buildSync({
    entryPoints: [path.join(__dirname, "../src/" + name + extension)],
    write: false,
    platform: "node",
    bundle: true,
    external: ["three", "react", "react/jsx-runtime", ...Object.keys(modules)],
  }).outputFiles[0].text;
  const mod = { exports: {} };
  new Function("module", "require", ...Object.keys(globals), code)(
    mod,
    (id) => modules[id] ?? require(id),
    ...Object.values(globals),
  );
  return mod.exports;
}
const { decode, madeAt, placeOf, stands } = load("scene"),
  { arrowsOf, chainOf, linkedOf, withParts } = load("flow"),
  { referencesIn, projectReferences, closestReference, visibility } =
    load("references"),
  { Refresh, run } = load("worker");
const worker = async (entry, files = [], dest) =>
  (await run(exe, entry, files, new AbortController().signal, dest)).data;
const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const close = (actual, expected) =>
  assert.ok(Math.abs(actual - expected) < 1e-5, actual + " != " + expected);

test("reference picking respects the stage, room layer and unfilled openings", () => {
  const door = { name: "wall/a", feature: "start_jamb" },
    window = { name: "wall/b", feature: "head" },
    space = { name: "room", feature: "centre" };
  const scene = {
    products: [
      { anchor: door.name, kind: "IfcOpeningElement", guid: "door" },
      { anchor: window.name, kind: "IfcMember", guid: "frame" },
      { anchor: space.name, kind: "IfcSpace", guid: "room" },
    ],
    references: [door, window, space],
  };
  assert.deepEqual(referencesIn(scene, new Set(["frame"]), false), [door]);
  assert.deepEqual(referencesIn(scene, new Set(), true), [space]);
  assert.deepEqual(referencesIn(scene, new Set(), false, [undefined, window]), [
    window,
  ]);
  assert.deepEqual(
    referencesIn(scene, new Set(), false, undefined, ["axis"]),
    [],
  );
});

test("a visible frame corner selects the opening's point on the wall baseline", () => {
  const camera = new (require("three").PerspectiveCamera)(90, 1, 0.1, 100);
  const name = "wall/W1";
  const jamb = { name, feature: "start_jamb", a: [1, 0, -4], b: [1, 1, -4] };
  const baseline = {
    name,
    feature: "start_sill",
    a: [1, 0, -6],
    b: [1, 0, -6],
  };
  const scene = {
    products: [{ anchor: name, kind: "IfcMember", guid: "frame" }],
    references: [baseline, jamb],
  };
  const refs = referencesIn(scene, new Set(), false);
  refs.push({
    name: "wall",
    feature: "centre",
    a: [1, 0.5, -4],
    b: [1, 0.5, -4],
  });
  const parts = projectReferences(refs, camera, 200, 200);
  // Only the outer rim can be seen, with the baseline hidden behind it.
  const hit = closestReference(parts, 125, 100, (at) => at.x > 120);
  assert.equal(hit.ref.feature, "start_sill");
  assert.deepEqual(hit.ref.a, baseline.a);
  close(hit.a.x, 125);
  assert.equal(
    closestReference(parts, 125, 87.5, () => true).ref.feature,
    "start_jamb",
  );
});

test("a moving dimension leaves the editing field and its lock clear, even on resize", () => {
  // Real camera and layout. Only the strokes and fixed-size HTML labels
  // need stand-ins. The left span moves exactly onto the clicked number.
  const { PerspectiveCamera } = require("three");
  const camera = new PerspectiveCamera(45, 1, 0.1, 100);
  camera.up.set(0, 0, 1);
  camera.position.set(0, -6, 0);
  camera.lookAt(0, 0, 0);
  const { drawDimensions } = load("dimensions", ".tsx", {
    getComputedStyle: () => ({ getPropertyValue: () => "#000" }),
    Path2D: class {
      moveTo() {}
      lineTo() {}
      closePath() {}
      rect() {}
    },
  });
  const context = {
    setLineDash() {},
    stroke() {},
    save() {},
    clip() {},
    restore() {},
  };
  const label = () => ({
    style: {},
    offsetWidth: 30,
    offsetHeight: 18,
    querySelector() {},
    removeAttribute() {},
    toggleAttribute() {},
    classList: { toggle() {} },
  });
  const other = label(),
    field = label();
  const placed = {
    elements: new Map([
      ["other", other],
      ["field", field],
    ]),
    tracks: new Map(),
    places: new Map(),
    centres: new WeakMap(),
  };
  const matrix = (el) => el.style.transform.slice(7, -1).split(",").map(Number);
  const draw = (width, height, marks) => {
    camera.aspect = width / height;
    camera.updateProjectionMatrix();
    const canvas = {
      clientWidth: width,
      clientHeight: height,
      getContext: () => context,
    };
    const string = {
      key: "wall",
      along: [1, 0, 0],
      lines: [[0, 0, 0]],
      row: 0,
      centre: [0, 0, 0],
      half: [2, 0, 0],
      marks: marks.map((at, id) => ({ id, at })),
      parts: [{ key: "other" }, { key: "field" }],
    };
    drawDimensions(
      canvas,
      camera,
      {
        axes: [
          [1, 0, 0],
          [0, 1, 0],
          [0, 0, 1],
        ],
        strings: [string],
      },
      placed,
      0,
      () => false,
    );
    return matrix(field).slice(4);
  };
  const [x, y] = draw(430, 425, [-1.5, -0.5, 0.5]);
  field.querySelector = (selector) =>
    selector === "input"
      ? { offsetWidth: 60, offsetHeight: 22 }
      : { offsetWidth: 24, offsetHeight: 18, offsetTop: 21 };
  for (const [w, h] of [
    [430, 425],
    [360, 390],
    [430, 425],
  ]) {
    const [cx, cy] = draw(w, h, [-0.5, 0.5, 2]);
    assert.deepEqual(matrix(field).slice(0, 4), [1, 0, 0, 1]);
    assert.ok(Math.abs(cx - (x * w) / 430) < 0.001);
    assert.ok(Math.abs(cy - (y * h) / 425) < 0.001);
    const [left, top] = matrix(other).slice(4);
    assert.ok(Math.abs(left - cx) >= 45 || Math.abs(top - cy) >= 20);
    assert.ok(Math.abs(left - cx) >= 27 || Math.abs(top - cy - 21) >= 18);
  }
  field.querySelector = () => undefined;
  assert.ok(draw(430, 425, [-0.5, 0.5, 2])[0] > x + 30);
});

test("edge picks snap in screen pixels and preserve authored names under clipping", () => {
  const camera = new (require("three").PerspectiveCamera)(90, 1, 0.1, 100);
  camera.position.set(0, -10, 0);
  camera.up.set(0, 0, 1);
  camera.lookAt(0, 0, 0);
  camera.updateMatrixWorld();
  const jamb = {
    name: "wall/W1",
    feature: "end_jamb",
    a: [0, 0, -3],
    b: [0, 0, 3],
  };
  const corner = { ...jamb, feature: "end_sill", b: jamb.a };
  const head = { ...jamb, feature: "head", a: [-3, 0, 3] };
  const behind = { ...jamb, a: [0, -12, -2], b: [0, -12, 2] };
  const axis = { ...jamb, feature: "axis", a: [-100, 0, 0], b: [100, 0, 0] };
  const parts = projectReferences(
    [jamb, corner, head, behind, axis],
    camera,
    200,
    200,
    2,
  );
  assert.deepEqual(
    parts.map((p) => p.ref),
    [jamb, corner, axis],
  );
  close(parts[0].a.y, 130);
  close(parts[0].b.y, 80);
  close(parts[2].a.x, 0);
  close(parts[2].b.x, 200);
  const pick = (x, y) => closestReference(parts, x, y, () => true)?.ref;
  assert.equal(pick(104, 84), jamb);
  assert.equal(pick(99, 128), corner);
  assert.equal(pick(160, 94), axis);
  assert.equal(pick(120, 120), undefined);
  assert.equal(pick(100, 69), undefined);
});

test("an opaque product blocks references behind it but keeps its own axis pickable", () => {
  const {
    PerspectiveCamera,
    Scene,
    InstancedMesh,
    BoxGeometry,
    MeshBasicMaterial,
    Matrix4,
  } = require("three");
  const camera = new PerspectiveCamera(90, 1, 0.1, 100);
  const world = new Scene();
  const wall = new InstancedMesh(
    new BoxGeometry(2, 2, 1),
    new MeshBasicMaterial(),
    1,
  );
  wall.setMatrixAt(0, new Matrix4().makeTranslation(0, 0, -5));
  wall.userData.others = 1;
  wall.userData.parts = [{ product: { anchor: "front" } }];
  world.add(wall);
  const point = (name, z) => ({
    name,
    feature: "centre",
    a: [0, 0, z],
    b: [0, 0, z],
  });
  const back = point("back", -10),
    front = point("front", -5),
    visible = point("post", -2);
  const pick = (refs, cut) =>
    closestReference(
      projectReferences(refs, camera, 200, 200, cut),
      100,
      100,
      visibility(world, camera, 200, 200, cut),
    )?.ref;
  assert.equal(pick([back]), undefined);
  assert.equal(pick([back, front]), front);
  assert.equal(pick([back, front, visible]), visible);
  assert.equal(pick([back, front], -6), back);
  wall.material.dispose();
  wall.geometry.dispose();
});

function renderImpact(impact) {
  const { createElement } = require("react");
  const { renderToStaticMarkup } = require("react-dom/server");
  const { ImpactPanel } = load("Impact", ".tsx");
  return renderToStaticMarkup(
    createElement(ImpactPanel, { impact, products: [], pick() {} }),
  );
}

test("older compiler data keeps the panel usable without unqualified volumes", () => {
  const html = renderImpact({
    from: "Old", to: "New", evidence: { products: [] },
    schedule: [], orders: [], takeoff: [], unavailable: [0, 0],
    totals: [
      {
        label: "Concrete · IfcWall net",
        unit: "m3",
        before: 6,
        after: 3,
        partial: true,
      },
      { label: "Scheduled products", unit: "items", before: 2, after: 2 },
    ],
  });
  assert.match(html, /Update the compiler/);
  assert.match(html, /Scheduled products/);
  assert.doesNotMatch(html, /IfcWall net|Partial volumes/);
});

test("partial volumes show their basis and coverage without a misleading change", () => {
  const wall = { label: "Concrete · IfcWall net", unit: "m3", partial: true };
  const html = renderImpact({
    from: "Before",
    to: "After",
    evidence: { products: [] },
    schedule: [],
    orders: [],
    takeoff: [],
    without_net_volume: [1, 2],
    unavailable: [0, 1],
    totals: [
      { ...wall, basis: "measured", before: 6, after: 3 },
      { ...wall, basis: "declared", before: null, after: 0 },
      {
        label: "Existing doors and windows",
        unit: "units",
        before: 0,
        after: 3,
      },
      { label: "Doors and windows to order", unit: "units", before: 3, after: 3 },
    ],
  });
  assert.match(
    html,
    /measured · m³ · partial<\/span><\/th><td>6<\/td><td>3<\/td><td>—<\/td>/,
  );
  assert.match(
    html,
    /declared · m³ · partial<\/span><\/th><td>unknown<\/td><td>0<\/td><td>—<\/td>/,
  );
  assert.match(html, /Existing doors and windows .*units.*<td>\+3<\/td>/);
  assert.match(html, /Doors and windows to order .*units.*<td>0<\/td>/);
  assert.match(
    html,
    /Scheduled products with material but no recognized net volume · 1 → 2/,
  );
  assert.match(html, /Unavailable measurements · 0 → 1/);
});

test("the impact panel follows unsaved changes in an imported module", async () => {
  const entry = file("alder/house");
  const datums = file("alder/lib/datums");
  const option = path.join(path.dirname(entry), "compact.option.json");
  const compare = async (files) => {
    const { data } = await run(
      exe,
      entry,
      files,
      new AbortController().signal,
      undefined,
      option,
    );
    return renderImpact(JSON.parse(new TextDecoder().decode(data)));
  };
  const html = await compare([]);
  assert.match(html, /No garage → Current/);
  assert.match(html, /Doors and windows to order.*<td>26<\/td><td>28<\/td>/);
  assert.match(html, /10 affected/);
  const source = fs
    .readFileSync(datums, "utf8")
    .replace("garage = true", "garage = false");
  const current = await compare([{ path: datums, source }]);
  assert.match(current, /IFC products · 0 affected/);
  assert.match(current, /Doors and windows to order.*<td>26<\/td><td>26<\/td>/);
});

test("new edits supersede in-flight success and failure before the next debounce", async () => {
  const jobs = [],
    results = [];
  const refresh = new Refresh(
    (signal) =>
      new Promise((resolve, reject) => jobs.push({ resolve, reject, signal })),
    (rev, data) => results.push([rev, data]),
    () => results.push("error"),
    5,
  );
  refresh.schedule();
  refresh.schedule();
  await wait(20);
  assert.equal(jobs.length, 1);
  refresh.schedule();
  assert.equal(jobs[0].signal.aborted, true);
  jobs[0].resolve("old");
  await wait(20);
  refresh.schedule();
  jobs[1].reject(Error("stale"));
  await wait(20);
  jobs[2].resolve("current");
  await wait(1);
  assert.deepEqual(results, [[4, "current"]]);
  refresh.schedule();
  refresh.stop();
  await wait(20);
  assert.equal(jobs.length, 3);
});

test("only export returns warnings, even when UTF-8 crosses pipe chunks", async () => {
  const { EventEmitter } = require("node:events");
  const { PassThrough } = require("node:stream");
  const warning = "warning: 書房 🏠 overlaps by 3 m²";
  function spawn() {
    const child = new EventEmitter();
    child.stdin = new PassThrough();
    child.stdout = new PassThrough();
    child.stderr = new PassThrough();
    child.stderr.on("end", () => child.emit("close", 0));
    child.stdin.on("finish", () => {
      child.stdout.end(Buffer.of(0, 255));
      for (const byte of Buffer.from(warning))
        child.stderr.write(Buffer.of(byte));
      child.stderr.end();
    });
    return child;
  }
  const { run } = load(
    "worker",
    ".ts",
    {},
    { "node:child_process": { spawn } },
  );
  for (const dest of [undefined, "export"]) {
    const { data, warnings } = await run(
      exe,
      "entry",
      [],
      new AbortController().signal,
      dest,
    );
    assert.equal(warnings, dest ? warning : "");
    assert.deepEqual(Buffer.from(data), Buffer.of(0, 255));
  }
});

test("export reports one warning for many overlaps and keeps the final identity or error", async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "slopifc-export-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const entry = file("house");
  const room =
    'ground = level("Ground", 2m)\nroom = space(rect(4m, 3m), "書房 Café", from: ground, to: ground + 3m)\n';
  const rooms = Array.from({ length: 18 }, (_, i) => "r" + i + ": room");
  let source = room + "assemble(" + rooms.join(", ") + ")";
  let dest = path.join(dir, "overlaps");
  const document = {
    languageId: "slopifc",
    uri: { scheme: "file", fsPath: entry },
    getText: () => source,
  };
  const commands = {},
    messages = [],
    details = [];
  const vscode = {
    Uri: {
      joinPath: () => ({ fsPath: exe }),
      file: (fsPath) => ({ scheme: "file", fsPath }),
    },
    EventEmitter: class {},
    ProgressLocation: {},
    commands: { registerCommand: (id, action) => (commands[id] = action) },
    languages: { registerDocumentLinkProvider() {} },
    workspace: {
      textDocuments: [document],
      registerTextDocumentContentProvider() {},
    },
    window: {
      activeTextEditor: { document },
      showSaveDialog: () => vscode.Uri.file(dest),
      withProgress: (_, task) => task(),
      createOutputChannel: () => ({
        appendLine: (text) => details.push(text),
        show: () => messages.push("show"),
      }),
      showWarningMessage: async (message, action) => {
        messages.push(message, action);
        return action;
      },
      showErrorMessage: (message) => messages.push("error " + message),
      showInformationMessage: (message) => messages.push("info " + message),
    },
  };
  const { registerPreview } = load("preview", ".ts", {}, { vscode });
  registerPreview({ subscriptions: [] }, async () => ({ entry }), {});
  const exportIfc = commands["slopifc.exportIfc"];
  await exportIfc();
  const model = path.join(dest, "model.ifc");
  assert.ok(fs.existsSync(model));
  assert.deepEqual(messages, [
    "Exported with warnings · " + model,
    "Show Warnings",
    "show",
  ]);
  assert.equal(details.length, 1);
  assert.match(details[0], /omitted/);
  assert.match(
    details[0],
    /house\.slopifc:2:\d+: warning: rooms 書房 Café .*12 m²/,
  );
  assert.match(
    details[0],
    /filename stem "house".*GlobalIds.*project\(identity:/,
  );
  assert.doesNotMatch(details[0], /\uFFFD/);

  messages.length = 0;
  await exportIfc();
  assert.equal(messages.length, 1);
  assert.match(
    messages[0],
    /^error .*house\.slopifc:\d+:\d+: DestinationExists$/,
  );

  messages.length = 0;
  dest = path.join(dir, "clean");
  source = room + 'assemble(a: room) |> project(identity: "stable")';
  await exportIfc();
  assert.deepEqual(messages, ["info Exported " + path.join(dest, "model.ifc")]);
  assert.equal(details.length, 1);
});

test("Alder unsaved edit reaches real native geometry and matches explicit export", async (t) => {
  const main = file("alder/house"),
    datum = file("alder/lib/datums");
  const original = fs.readFileSync(datum, "utf8");
  const base = decode(await worker(main));
  const overlay = [
    {
      path: datum,
      source: original.replace("storey_height = 2.7m", "storey_height = 2.9m"),
    },
  ];
  const start = performance.now();
  const next = decode(await worker(main, overlay));
  t.diagnostic(
    "Alder spawn through Three.js decode " +
      (performance.now() - start).toFixed(1) +
      " ms",
  );
  close(next.bounds.max.z - base.bounds.max.z, 0.4);
  assert.equal(next.fallbacks, 0);
  assert.ok(next.parts.some((p) => p.opacity < 1));
  assert.deepEqual(
    new Set(base.products.map((p) => p.guid)),
    new Set(next.products.map((p) => p.guid)),
  );
  assert.ok(
    next.products.find((p) => p.name === "ground/outside/south/W01/fill")
      .width > 1,
  );
  for (const [name, mark] of [
    ["ground/study", "wall(a, b, d.stud"],
    ["furniture/down/armchair", "part(kind: :furniture"],
  ]) {
    const p = next.products.find((p) => p.name === name);
    assert.ok(p.exact, name);
    assert.ok(
      fs
        .readFileSync(p.source.path, "utf8")
        .split("\n")
        [p.source.line - 1].includes(mark),
      name,
    );
  }
  const dest = fs.mkdtempSync(path.join(os.tmpdir(), "slopifc-test-"));
  const exportDir = path.join(dest, "export");
  try {
    await worker(main, overlay, exportDir);
    for (const report of ["schedule.csv", "orders.csv", "takeoff.csv"])
      assert(fs.statSync(path.join(exportDir, report)).size > 0);
    const manifest = JSON.parse(
      fs.readFileSync(path.join(exportDir, "manifest.json")),
    );
    const byGuid = new Map(manifest.identities.map((p) => [p.GlobalId, p]));
    for (const p of next.products)
      assert.equal(byGuid.get(p.guid).name, p.name);
    const bytes = fs.readFileSync(path.join(exportDir, "model.ifc"));
    assert.equal(
      require("node:crypto").createHash("sha256").update(bytes).digest("hex"),
      manifest.ifc_sha256,
    );
    await assert.rejects(worker(main, [], exportDir), /DestinationExists/);
    await assert.rejects(
      worker(main, [{ path: datum, source: "@" }]),
      /datums.slopifc/,
    );
    assert.equal(fs.readFileSync(datum, "utf8"), original);
  } finally {
    for (const f of [
      "manifest.json",
      "model.ifc",
      "plan.json",
      "schedule.csv",
      "orders.csv",
      "takeoff.csv",
    ])
      fs.rmSync(path.join(exportDir, f), { force: true });
    if (fs.existsSync(exportDir)) fs.rmdirSync(exportDir);
    fs.rmdirSync(dest);
    base.dispose();
    next.dispose();
  }
});

test("sloped custom profile keeps its axes, colour, reusable mesh and pick identity", async () => {
  const main = file("components/brace");
  const scene = decode(await worker(main));
  assert.equal(scene.parts.length, 3);
  const [front, back, rail] = scene.parts;
  assert.equal(front.geometry, back.geometry);
  assert.notEqual(front.product.guid, back.product.guid);
  assert.equal(front.color.getHexString(), "ad442c");
  close(scene.bounds.min.x, -0.144);
  close(scene.bounds.max.y, 2.12);
  close(scene.bounds.max.z, 4.18);
  close(rail.matrix.elements[9], 1);
  const objects = scene.parts.map((p) => {
    const mesh = new Mesh(p.geometry);
    mesh.material.side = DoubleSide;
    mesh.matrixWorld.copy(p.matrix);
    mesh.userData = p.product;
    return mesh;
  });
  const hit = new Raycaster(
    new Vector3(1.49, -1, 2),
    new Vector3(0, 1, 0),
  ).intersectObjects(objects)[0];
  assert.equal(hit.object.userData.guid, front.product.guid);
  assert.ok(
    fs
      .readFileSync(main, "utf8")
      .split("\n")
      [front.product.source.line - 1].includes("brace = part("),
  );
  const input = fs.readFileSync(main, "utf8");
  const edited = decode(
    await worker(main, [
      { path: main, source: input.replace("height = 4m", "height = 5m") },
    ]),
  );
  assert.equal(edited.parts[0].product.guid, front.product.guid);
  assert.ok(edited.bounds.max.z > 5);
  scene.dispose();
  edited.dispose();
});

test("room-only and mixed views use the same spaces, labels and overlap endpoints", async () => {
  const path = file("house");
  const room = `ground = level("Ground", 2m)
office = space(rect(4m, 3m), "Office", from: ground, to: ground + 3m)
lab = space(rect(4m, 3m), "Lab", from: ground, to: ground + 3m) |> move(3m, 0m)
assemble(a: office, b: lab`;
  for (const extra of ["", ", c: part(kind: :column, body: box(1m, 1m, 1m))"]) {
    const scene = decode(
      await worker(path, [{ path, source: room + extra + ")" }]),
    );
    assert.equal(scene.roomsOnly, !extra);
    assert.equal(scene.roomLayer.parts.length, 2);
    assert.equal(scene.parts.length, extra ? 1 : 2);
    close(scene.bounds.max.x, extra ? 1 : 7);
    close(scene.roomLayer.bounds.min.z, 2);
    close(scene.roomLayer.bounds.max.x, 7);
    assert.equal(scene.rooms.length, 2);
    assert.equal(scene.overlaps.length, 1);
    const [{ a, b, area }] = scene.overlaps;
    assert.equal(area, 3);
    assert.equal(a.name, "Office");
    assert.equal(b.name, "Lab");
    assert.equal(a.area, 12);
    assert.equal(b.area, 12);
    assert.deepEqual(b.label, [5, 1.5, 3.5]);
    assert.equal(placeOf(a.product).line, 2);
    assert.equal(placeOf(b.product).line, 3);
    const mesh = scene.roomLayer.parts.find((p) => p.product === b.product);
    assert(
      mesh.geometry.boundingBox
        .clone()
        .applyMatrix4(mesh.matrix)
        .containsPoint(new Vector3(...b.label)),
    );
    assert(madeAt(scene.products, placeOf(b.product)).includes(b.product.guid));
    scene.dispose();
  }
});

test("room labels at the same screen position give priority to selection", () => {
  const { placeRooms, squareMetres } = load("rooms");
  const { OrthographicCamera } = require("three");
  const camera = new OrthographicCamera(-10, 10, 10, -10, 0.1, 50);
  camera.position.set(0, 0, 20);
  const canvas = { clientWidth: 400, clientHeight: 400 };
  const rooms = ["a", "b"].map((guid) => ({
    label: [1, 1, 3],
    product: { guid },
  }));
  const buttons = new Map(
    rooms.map(({ product }) => [product.guid, { style: {}, offsetWidth: 70 }]),
  );
  placeRooms(canvas, camera, buttons, rooms, "b");
  assert.equal(buttons.get("a").style.visibility, "hidden");
  assert.equal(buttons.get("b").style.visibility, "visible");
  const start = parseFloat(buttons.get("b").style.left);
  placeRooms(canvas, camera, buttons, rooms, "b", Infinity, [5, 0, 0]);
  close(parseFloat(buttons.get("b").style.left), start + 100);
  assert.equal(buttons.get("a").style.visibility, "visible");
  close(parseFloat(buttons.get("a").style.left), start);
  assert.equal(squareMetres(12), "12 m²");
  assert.equal(squareMetres(0.002), "<0.01 m²");
});

test("each construction stage shows what stands after it", async () => {
  const { products, stages, dispose } = decode(
    await worker(file("models/renovation")),
  );
  assert.deepEqual(
    stages.map((s) => [s.name, s.days]),
    [
      ["Strip out", 17],
      ["Structure", 54],
      ["Fit out", 46],
    ],
  );
  const at = (name) => {
    const p = products.find((p) => p.name.startsWith(name));
    return [0, 1, 2, 3].map((done) => stands(p, done));
  };
  assert.deepEqual(at("cornice"), [true, true, true, true]);
  assert.deepEqual(at("annex/"), [true, false, false, false]);
  assert.deepEqual(at("props/"), [false, true, true, false]);
  assert.deepEqual(at("dormer/"), [false, false, true, true]);
  dispose();
  const plain = decode(await worker(file("house")));
  assert.deepEqual(plain.stages, []);
  assert.ok(plain.products.every((p) => stands(p, 0)));
  plain.dispose();
});
test("a product leads to all that feeds it and all that it feeds", async () => {
  const scene = decode(await worker(file("pipes")));
  const { products, feeds } = scene;
  const place = (name) => products.findIndex((p) => p.name === name);
  const around = (name) => {
    const start = linkedOf(products, feeds, products[place(name)].guid);
    const { links, members } = chainOf(feeds, start);
    return { links, names: [...members].map((i) => products[i].name) };
  };
  const duct = around("air/duct/legs/0");
  for (const name of ["air/duct/tees/0", "air/duct/tees/1", "air/duct/tees/2"])
    assert.ok(duct.names.includes(name), name);
  // Nothing of the drain, and not the head on the branch it does not feed.
  assert.ok(duct.names.every((name) => name.startsWith("air/")));
  const heads = duct.names.filter(
    (n) => products[place(n)].kind === "IfcAirTerminal",
  );
  assert.equal(heads.length, 2);
  assert.equal(arrowsOf(scene, duct.links).length, duct.links.length);
  for (const { joint } of arrowsOf(scene, duct.links))
    assert.ok(scene.bounds.clone().expandByScalar(0.01).containsPoint(joint));
  assert.equal(
    linkedOf(products, feeds, products[place("floor")].guid),
    undefined,
  );
  // A part stands for the whole it belongs to, and a loop ends.
  const whole = [{ guid: "a" }, { guid: "b", parent: 0 }, { guid: "c" }];
  const loop = [
    [0, 2],
    [2, 0],
  ];
  assert.equal(linkedOf(whole, loop, "b"), 0);
  const { members } = chainOf(loop, 0);
  assert.deepEqual([...members].sort(), [0, 2]);
  assert.deepEqual(
    withParts(whole, new Set([0])).map((p) => p.guid),
    ["a", "b"],
  );
  scene.dispose();
});
test("a call to a library and the products it made lead to each other", async () => {
  const main = file("house");
  const { products, dispose } = decode(await worker(main));
  const roof = products.find((p) => p.name === "roof/south");
  const place = placeOf(roof);
  assert.equal(place.path, main);
  const line = fs.readFileSync(main, "utf8").split("\n")[place.line - 1];
  assert.match(line, /roofs\.gable\(/);
  const made = madeAt(products, place, roof.guid);
  assert.equal(made[0], roof.guid);
  assert.ok(made.length >= 3);
  assert.ok(roof.source.path.startsWith("std:"));
  assert.ok(madeAt(products, roof.source).includes(roof.guid));
  // A wall is made by the user's own line, which has no library behind it.
  const wall = products.find((p) => p.kind === "IfcWall");
  assert.equal(wall.caller, null);
  assert.deepEqual(placeOf(wall), wall.source);
  assert.deepEqual(madeAt(products, { path: main, line: 1, column: 1 }), []);
  dispose();
});

test("quarter arc reaches both caps and stays within its fixed-reference section", async () => {
  const scene = decode(await worker(file("components/bend")));
  close(scene.bounds.max.x, 1.01);
  close(scene.bounds.max.y, 1.01);
  close(scene.bounds.min.x, 0);
  close(scene.bounds.min.y, 0);
  const { geometry, matrix } = scene.parts[0];
  const attr = geometry.attributes.position;
  let interior = false;
  for (let i = 0; i < attr.count; i++) {
    const v = new Vector3().fromBufferAttribute(attr, i).applyMatrix4(matrix);
    close(Math.abs(v.z), 0.02);
    close(Math.abs(Math.hypot(v.x, v.y) - 1), 0.01);
    if (v.x > 0.4 && v.y > 0.4) interior = true;
  }
  assert.ok(interior);
  scene.dispose();
});

test("native survey alignment leaves local geometry, camera bounds and product keys unchanged", async () => {
  const path = file("components/survey");
  const src = fs.readFileSync(path, "utf8");
  const mapped = decode(await worker(path));
  const local = decode(
    await worker(path, [{ path, source: src.replace(", survey: site", "") }]),
  );
  assert.deepEqual(mapped.bounds, local.bounds);
  assert.deepEqual(
    mapped.parts.map((p) => [p.product.guid, p.matrix.elements]),
    local.parts.map((p) => [p.product.guid, p.matrix.elements]),
  );
  assert.equal(mapped.parts.length, 11);
  assert.equal(mapped.coordinates.grids[0].x[2].offset, 8);
  assert.deepEqual(
    mapped.coordinates.levels.map((l) => l.elevation),
    [0, 3],
  );
  const { toSurvey } = load("datums");
  const [e, n, h] = toSurvey([8, 4, 3], mapped.coordinates.survey);
  close(e, 1008.940935);
  close(n, 2000.244285);
  close(h, 15.5);
  assert.equal(local.coordinates.survey, null);
  close(mapped.bounds.max.z, 3.3);
  await assert.rejects(
    worker(path, [{ path, source: src.replace("25deg", "35deg") }]),
    /A2.*surveyed position/,
  );
  const edit = decode(
    await worker(path, [
      {
        path,
        source: src
          .replace("bay = 4m", "bay = 3m")
          .replace('"Head", 3m', '"Head", 4m'),
      },
    ]),
  );
  close(edit.bounds.max.x, 6.11);
  close(edit.bounds.max.z, 4.3);
  for (const s of [mapped, local, edit]) s.dispose();
});

test("storey offsets, grid-based walls and rotated plan frames resolve once", async () => {
  const path = file("components/survey");
  const source =
    'g = grid("Wing", {A: 0m, B: 4m}, {r: 0m, s: 3m}, frame: frame((10m, 20m, 0m), z: (0,0,1), x: (0,1,0)))\nlo = level("L1", 3m)\nhi = level("L2", 6m)\nassemble(w: wall(g.at("A", "r"), g.at("B", "r"), 200mm, from: lo + 100mm, to: hi - 200mm)) |> project(grid: g)';
  const scene = decode(await worker(path, [{ path, source }]));
  close(scene.bounds.min.z, 3.1);
  close(scene.bounds.max.z, 5.8);
  close(scene.bounds.min.y, 20);
  close(scene.bounds.max.y, 24);
  close(scene.bounds.min.x, 9.9);
  assert.deepEqual(
    scene.coordinates.levels.map((l) => l.elevation),
    [3, 6],
  );
  assert.deepEqual(scene.coordinates.grids[0].x_axis, [0, 1]);
  await assert.rejects(
    worker(path, [
      {
        path,
        source: source.replace("grid: g", 'grid: g, levels: [level("L1", 5m)]'),
      },
    ]),
    /each level name needs one consistent elevation/,
  );
  scene.dispose();
});

test("a level is cut at plan height, or halfway where there is less room", () => {
  const { cutHeight } = load("datums");
  const loft = { name: "Loft", elevation: 5.4 };
  const ground = { name: "Ground", elevation: 0 };
  const footing = { name: "Footing", elevation: -0.9 };
  const levels = [loft, ground, footing];
  close(cutHeight(levels, ground, 9), 1.2);
  close(cutHeight(levels, footing, 9), -0.45);
  close(cutHeight(levels, loft, 6), 5.7);
  close(cutHeight(levels, loft, 5), 5.4);
  assert.equal(cutHeight(levels, undefined, 9), undefined);
  // A neighbour's floor does not lower the cut.
  const next = { name: "Ground", elevation: 0.4, building: 1 };
  close(cutHeight([{ ...ground, building: 0 }, next], next, 9), 1.6);
  close(
    cutHeight(
      [{ ...ground, building: 0 }, next],
      { ...ground, building: 0 },
      9,
    ),
    1.2,
  );
});

test("each building has its own levels, counted from where it stands", async () => {
  const path = file("components/survey");
  const source = `ground = level("Ground", 0m)
loft = level("Loft", 3m)
hut = walls(rect(4m, 3m), 200mm, from: ground, to: loft) |> building("Hut")
assemble(low: hut, high: hut |> move(9m, 0m, 2m)) |> project(grid: grid("Site", {A: 0m, B: 4m}, {r: 0m, s: 3m}))`;
  const scene = decode(await worker(path, [{ path, source }]));
  assert.deepEqual(scene.coordinates.buildings, ["Hut", "Hut"]);
  assert.deepEqual(
    scene.coordinates.levels.map((l) => [l.building, l.name, l.elevation]),
    [
      [0, "Ground", 0],
      [0, "Loft", 3],
      [1, "Ground", 2],
      [1, "Loft", 5],
    ],
  );
  close(scene.bounds.max.z, 5);
  scene.dispose();
});
