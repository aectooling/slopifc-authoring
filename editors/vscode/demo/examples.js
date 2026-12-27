// The two annotations are projected onto real scene coordinates. They exist
// only in this guided tour. Dragging the model hides the drawing annotations.
const overlay = document.createElementNS("http://www.w3.org/2000/svg", "svg");
Object.assign(overlay.style, {
  position: "absolute",
  top: "46px",
  left: 0,
  width: "100%",
  height: "calc(100% - 46px)",
  pointerEvents: "none",
});
$("screen").append(overlay);
$("mast").querySelector("span").textContent = "IFC examples";
for (const evt of ["pointerdown", "wheel"])
  $("screen").addEventListener(evt, () => overlay.replaceChildren());
window.addEventListener("resize", () => overlay.replaceChildren());
function guides(key) {
  if (!window.poseControl) return;
  const { camera, gl } = window.poseControl;
  const width = gl.domElement.clientWidth,
    height = gl.domElement.clientHeight;
  const xy = (x, y, z) => {
    const v = camera.position.clone().set(x, y, z).project(camera);
    return [((1 + v.x) * width) / 2, ((1 - v.y) * height) / 2];
  };
  let svg = "";
  const rule = (a, b) =>
    (svg +=
      '<line x1="' +
      a[0] +
      '" y1="' +
      a[1] +
      '" x2="' +
      b[0] +
      '" y2="' +
      b[1] +
      '" stroke="#07645a" stroke-width="1.6" stroke-dasharray="7 4"/>');
  const tag = ([x, y], label, w = 30, bg = "#105651") => {
    svg +=
      '<rect x="' +
      (x - w / 2) +
      '" y="' +
      (y - 15) +
      '" width="' +
      w +
      '" height="30" rx="' +
      (w === 30 ? 15 : 6) +
      '" fill="' +
      bg +
      '"/><text x="' +
      x +
      '" y="' +
      (y + 5) +
      '" text-anchor="middle" font-family="Segoe UI,sans-serif" font-size="15" font-weight="600" fill="white">' +
      label +
      "</text>";
  };
  if (tape.levels[key]) {
    for (const [label, z] of Object.entries(tape.levels[key])) {
      const [x, y] = xy(0, -0.1625, z);
      rule([15, y], [width - 15, y]);
      tag([79, y], label + "   " + z.toFixed(2) + " m", 138);
    }
  } else {
    const { points, top } = tape.axes[key];
    const at = (name) => xy(...points[name].slice(0, 2), top);
    const [left, bottom] = at("A1"),
      [right, upper] = at("C2");
    for (const c of "ABC") {
      const [x] = at(c + "1");
      rule([x, upper - 36], [x, bottom + 21]);
      tag([x, upper - 36], c);
    }
    for (const j of [1, 2]) {
      const [, y] = at("A" + j);
      rule([left - 36, y], [right + 18, y]);
      tag([left - 36, y], j);
    }
    tag(
      [width / 2, bottom + 44],
      points.C1[0] - points.A1[0] + " m overall",
      124,
    );
  }
  tag([width - 78, 24], "Demo overlay", 130, "#364e5b");
  overlay.innerHTML = svg;
}
function showExamples(i, s) {
  let pose,
    guide = false;
  const sample = (key, file, nums, hit, word, dirty = false) => {
    loadFrame(key);
    code(
      file,
      nums.map((n) => [n, tape.lines[key][n - 1]]),
      hit,
      word,
      dirty,
    );
  };
  if (i === 0) {
    chapter(
      i,
      "Studio",
      "From walls to a hip roof",
      "An 8 × 6 m studio uses a wall assembly, a layered floor and a 30° roof.",
    );
    sample("original", "envelope/building.slopifc", [9, 16, 17], 2, "30deg");
    pose = [
      lerp(0.76, 0, s / 4),
      lerp(0.52, 0, s / 4),
      lerp(18, 16.8, s / 4),
      4,
      lerp(3, 0, s / 4),
      2.5,
    ];
  } else if (i === 1) {
    const after = s >= 2;
    chapter(
      i,
      "Levels",
      "Raise the eaves",
      after
        ? "The walls, posts and roof move with Eaves. The IFC stores both storey elevations."
        : "Ground stays at zero. Change the Eaves level from 3 m to 4 m.",
    );
    sample(
      after ? "high" : "original",
      "envelope/building.slopifc",
      [5, 6, 10],
      1,
      after ? "4m" : "3m",
      after,
    );
    pose = [0, 0, 16.8, 4, 0, 2.5];
    guide = true;
  } else if (i === 2) {
    const after = s >= 2;
    chapter(
      i,
      "Casements",
      "Widen one window",
      "W02 grows from 1 m to 1.6 m wide. Its centre stays at 4.5 m along the wall.",
    );
    const key = after ? "wide" : "windows";
    loadFrame(key);
    const src = tape.lines[key];
    code(
      "components/casements.slopifc",
      [
        [4, src[3]],
        [5, src[4].split(", frame_width")[0] + ","],
        ["", "  frame_width" + src[4].split(", frame_width")[1]],
      ],
      1,
      after ? "1.6m" : "1m",
      after,
    );
    pose = [lerp(-0.38, 0.32, s / 5), 0.14, 8.6, 3, 0, 1.5];
  } else if (i === 3) {
    chapter(
      i,
      "Fasteners",
      "From metres to millimetres",
      "Each joint has a bolt, washer and nut. All six parts are individually selectable.",
    );
    sample("fix", "components/fixings.slopifc", [4, 6, 8], 1, "20mm");
    const f = smooth((s - 0.65) / 4);
    pose = [
      0.25 - 0.61 * f,
      0.46 - 0.8 * f,
      0.179 - 0.082 * f,
      0.05 - 0.05 * f,
      0,
      0.016,
    ];
  } else if (i === 4) {
    chapter(
      i,
      "Steel frame",
      "Set out six posts",
      "Two rows share the same three axes. Each post starts at a named intersection.",
    );
    sample("grid", "components/axis-frame.slopifc", [19, 20, 21], 1, '"B"');
    pose = [
      lerp(0.75, 0, s / 6),
      lerp(0.31, Math.PI / 2 - 0.00001, s / 6),
      lerp(13.9, 12.1, s / 6),
      3,
      2,
      lerp(1.6, 3.3, s / 6),
    ];
  } else if (i === 5 || i === 6) {
    const after = i === 6 && s >= 1.05;
    chapter(
      i,
      "Setting out",
      i === 5 ? "Read the axes in plan" : "Stretch both bays",
      i === 5
        ? "A, B and C mark columns. Rows 1 and 2 are 4 m apart. The labels are demo guides."
        : "Increase the bay spacing from 3 m to 4 m. A stays fixed as B and C move along +X.",
    );
    sample(
      after ? "long" : "grid",
      "components/axis-frame.slopifc",
      [2, 4, 5],
      0,
      after ? "4m" : "3m",
      after,
    );
    pose = [0, Math.PI / 2 - 0.00001, 12.1, 3, 2, 3.3];
    guide = true;
  } else {
    chapter(
      i,
      "Model check",
      "Return to the frame",
      "The rails now span 8 m. The IFC contains the members. Grid lines are preview guides only.",
    );
    sample("long", "components/axis-frame.slopifc", [2, 3, 9], 0, "4m", true);
    pose = [
      lerp(0, -0.68, s / 5),
      lerp(Math.PI / 2 - 0.00001, 0.47, s / 5),
      lerp(12.1, 15.5, s / 5),
      lerp(3, 4, s / 5),
      2,
      lerp(3.3, 1.65, s / 5),
    ];
  }
  // Narrow the lens for the plan without changing its scale at the top rail.
  const f =
    i === 4
      ? smooth((s - 3) / 3)
      : i === 5 || i === 6
        ? 1
        : i === 7
          ? 1 - smooth(s / 2.5)
          : 0;
  const camera = window.poseControl.camera;
  camera.fov = 38 - 36 * f;
  camera.updateProjectionMatrix();
  pose[2] *=
    Math.tan((19 * Math.PI) / 180) / Math.tan((camera.fov * Math.PI) / 360);
  cameraView(...pose);
  if (guide) guides(current);
  else overlay.replaceChildren();
}
